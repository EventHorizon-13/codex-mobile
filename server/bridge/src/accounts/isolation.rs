//! This module never switches identity or starts a worker as another user.
//! Linux services must already have distinct OS identities assigned by the operator.
mod history;
use super::{policy, valid_path, Result};
use crate::{App, Event, FRAME_LIMIT, IO_TIMEOUT};
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use std::{
    env,
    fs::{self, OpenOptions},
    io::Write,
    os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt},
    path::{Path, PathBuf},
    sync::{atomic::Ordering, Arc},
};
use tokio::{
    net::{UnixListener, UnixStream},
    sync::mpsc,
    time::timeout,
};
use tokio_util::codec::{Framed, LinesCodec};
const DENY: &str = "os_isolation_unavailable";

pub(crate) fn os_guard() -> Result<()> {
    let uid = unsafe { libc::geteuid() };
    if uid == 0 || uid != unsafe { libc::getuid() } || unsafe { libc::getegid() } == 0 {
        return Err(DENY);
    }
    // No rootless remapping: peer IDs must represent distinct host users, not
    // overflow/nobody IDs, and the daemon must have no effective capabilities.
    let map = fs::read_to_string("/proc/self/uid_map").map_err(|_| DENY)?;
    if map.split_whitespace().collect::<Vec<_>>() != ["0", "0", "4294967295"] {
        return Err(DENY);
    }
    let status = fs::read_to_string("/proc/self/status").map_err(|_| DENY)?;
    for prefix in ["CapEff:", "CapPrm:", "CapAmb:"] {
        if !status
            .lines()
            .find_map(|l| l.strip_prefix(prefix))
            .is_some_and(|s| s.trim() == "0000000000000000")
        {
            return Err(DENY);
        }
    }
    if unsafe { libc::prctl(libc::PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) } != 0 {
        return Err(DENY);
    }
    Ok(())
}

pub(super) fn other(uid: u32) -> Result<()> {
    if uid == 0 || uid == 65534 || uid == u32::MAX || uid == unsafe { libc::geteuid() } {
        return Err(DENY);
    }
    Ok(())
}
pub(super) fn verify_peer(stream: &UnixStream, expected: u32) -> Result<()> {
    other(expected)?;
    if stream.peer_cred().map_err(|_| DENY)?.uid() != expected {
        return Err(DENY);
    }
    Ok(())
}

pub(super) fn private(path: &Path) -> Result<()> {
    if !path.is_absolute()
        || path.parent().is_none()
        || path.canonicalize().map_err(|_| DENY)? != path
    {
        return Err(DENY);
    }
    let meta = fs::symlink_metadata(path).map_err(|_| DENY)?;
    if !meta.is_dir() || meta.uid() != unsafe { libc::geteuid() } || meta.mode() & 0o077 != 0 {
        return Err(DENY);
    }
    Ok(())
}
fn directory(name: &str) -> Result<PathBuf> {
    let path = PathBuf::from(env::var_os(name).ok_or(DENY)?);
    private(&path)?;
    Ok(path)
}
pub(super) fn workspace() -> Result<PathBuf> {
    let home = directory("HOME")?;
    let codex = directory("CODEX_HOME")?;
    let root = directory("CODEX_MOBILE_WORKSPACE")?;
    if !codex.starts_with(&home)
        || codex == home
        || root.starts_with(&codex)
        || home.starts_with(&root)
        || codex.starts_with(&root)
        || !valid_path(root.to_str().ok_or(DENY)?)
    {
        return Err(DENY);
    }
    Ok(root)
}
fn bind_account(id: &str, root: &str) -> Result<()> {
    if id.len() != 32 || !id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(DENY);
    }
    let home = directory("CODEX_HOME")?;
    let marker = home.join(".mobile-identity");
    let binding =
        json!({"accountId":id,"workspace":root,"uid":unsafe{libc::geteuid()}}).to_string();
    if !marker.try_exists().map_err(|_| DENY)? {
        // Multi-user execution never adopts an unrelated pre-existing history.
        if fs::read_dir(&home).map_err(|_| DENY)?.next().is_some() {
            return Err(DENY);
        }
        let mut file = OpenOptions::new()
            .create_new(true)
            .write(true)
            .mode(0o600)
            .open(&marker)
            .map_err(|_| DENY)?;
        file.write_all(binding.as_bytes())
            .and_then(|_| file.sync_all())
            .map_err(|_| DENY)?;
    }
    let m = fs::symlink_metadata(&marker).map_err(|_| DENY)?;
    if !m.is_file()
        || m.nlink() != 1
        || m.mode() & 0o077 != 0
        || m.uid() != unsafe { libc::geteuid() }
        || m.len() > 8192
        || fs::read_to_string(&marker).map_err(|_| DENY)? != binding
    {
        return Err(DENY);
    }
    Ok(())
}

pub(super) async fn serve(app: Arc<App>, socket: PathBuf, gateway: u32) -> Result<()> {
    other(gateway)?;
    let parent = socket.parent().ok_or(DENY)?;
    let meta = fs::symlink_metadata(parent).map_err(|_| DENY)?;
    if !valid_path(socket.to_str().ok_or(DENY)?)
        || parent.canonicalize().map_err(|_| DENY)? != parent
        || !meta.is_dir()
        || meta.uid() != unsafe { libc::geteuid() }
        || meta.mode() & 0o027 != 0
    {
        return Err(DENY);
    }
    // Socket parent is worker-owned, group traversable only by the gateway.
    let listener = UnixListener::bind(&socket).map_err(|_| "cannot_bind_private_socket")?;
    fs::set_permissions(&socket, fs::Permissions::from_mode(0o660)).map_err(|_| DENY)?;
    eprintln!("Bound private account worker socket");
    loop {
        let (socket, _) = listener.accept().await.map_err(|_| DENY)?;
        if verify_peer(&socket, gateway).is_err() {
            continue;
        }
        let Ok(lease) = app.lease.clone().try_acquire_owned() else {
            continue;
        };
        let app = app.clone();
        tokio::spawn(async move {
            let _lease = lease;
            let _ = session(app, socket).await;
        });
    }
}

pub(super) type Pipe = Framed<UnixStream, LinesCodec>;
pub(super) fn pipe(socket: UnixStream) -> Pipe {
    Framed::new(socket, LinesCodec::new_with_max_length(FRAME_LIMIT))
}
pub(super) async fn send(pipe: &mut Pipe, v: Value) -> Result<()> {
    let line = v.to_string();
    if line.len() > FRAME_LIMIT {
        return Err(DENY);
    }
    timeout(IO_TIMEOUT, pipe.send(line))
        .await
        .map_err(|_| DENY)?
        .map_err(|_| DENY)
}
pub(super) async fn receive(pipe: &mut Pipe) -> Result<Value> {
    let line = timeout(IO_TIMEOUT, pipe.next())
        .await
        .map_err(|_| DENY)?
        .ok_or(DENY)?
        .map_err(|_| DENY)?;
    serde_json::from_str(&line).map_err(|_| DENY)
}
async fn session(app: Arc<App>, socket: UnixStream) -> Result<()> {
    let mut pipe = pipe(socket);
    let context = receive(&mut pipe).await?;
    let root = workspace()?;
    let root = root.to_str().ok_or(DENY)?;
    let group = context["group"].as_str().ok_or(DENY)?;
    if context["protocol"] != 1
        || context["workspace"] != root
        || !matches!(group, "viewer" | "developer" | "maintainer")
    {
        return Err(DENY);
    }
    bind_account(context["accountId"].as_str().ok_or(DENY)?, root)?;
    let worker = app.get_worker().await.map_err(|_| DENY)?;
    let id = app.next.fetch_add(1, Ordering::Relaxed);
    let (down, mut incoming) = mpsc::channel(32);
    let identity = if group == "maintainer" {
        None
    } else {
        Some("account".into())
    };
    worker
        .send(Event::Attach(id, down, identity))
        .await
        .map_err(|_| DENY)?;
    use history::{History, Route};
    let mut history = History::default();
    let connected = async {
        send(&mut pipe, json!({"ready":true,"protocol":1,"workspace":root})).await?;
        loop {
            let route = tokio::select! {
                message = pipe.next() => {
                    let line = message.ok_or(DENY)?.map_err(|_| DENY)?;
                    let mut frame: Value = serde_json::from_str(&line).map_err(|_| DENY)?;
                    if policy::authorize(group, root, &mut frame).is_err() {
                        if let Some(id) = frame.get("id").filter(|v| v.is_string() || v.is_number()) {
                            send(&mut pipe, json!({"id":id,"error":{"code":-32003,"message":"forbidden"}})).await?;
                        }
                        continue;
                    }
                    history.request(frame)
                },
                response = incoming.recv() => history.response(response.ok_or(DENY)?, root)
            };
            match route {
                Route::Disconnect => return Err(DENY),
                Route::Worker(frame) => timeout(IO_TIMEOUT,worker.send(Event::Frame(id,frame)))
                    .await.map_err(|_| DENY)?.map_err(|_| DENY)?,
                Route::Phone(mut frame) => {
                    policy::capabilities(&mut frame, &context, root);
                    send(&mut pipe, frame).await?;
                }
            }
        }
    }.await;
    let _ = timeout(IO_TIMEOUT, worker.send(Event::Detach(id))).await;
    connected
}
