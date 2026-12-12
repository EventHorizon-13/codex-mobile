#[cfg(target_os = "linux")]
mod accounts;
mod attachments;
mod auth;
mod chat_adapter;
mod devices;
#[cfg(any(target_os = "linux", target_os = "macos"))]
mod models;
mod router;
mod rpc;
#[cfg(any(target_os = "linux", target_os = "macos"))]
mod settings;
mod workspace;

use auth::Token;
use axum::{
    extract::{
        ws::{Message, WebSocket, WebSocketUpgrade},
        State,
    },
    http::{HeaderMap, StatusCode},
    response::{IntoResponse, Response},
    routing::get,
};
use futures_util::{SinkExt, StreamExt};
use router::{Action, Router, FRAME_LIMIT};
use serde_json::Value;
use std::{
    env, io,
    net::SocketAddr,
    path::PathBuf,
    process::Stdio,
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc,
    },
    time::Duration,
};
use tokio::{
    io::AsyncWriteExt,
    net::TcpListener,
    process::Command,
    sync::{mpsc, Mutex, Semaphore},
    time::timeout,
};
use tokio_util::codec::{FramedRead, LinesCodec};

const IO_TIMEOUT: Duration = Duration::from_secs(10);
enum Event {
    Attach(u64, mpsc::Sender<Value>, Option<String>),
    Detach(u64),
    Frame(u64, Value),
}

struct App {
    token: Option<Token>,
    tenant_root: Option<PathBuf>,
    adapter: Option<chat_adapter::Adapter>,
    executable: PathBuf,
    worker: Mutex<Option<mpsc::Sender<Event>>>,
    local: Arc<Semaphore>,
    devices: Option<Arc<devices::Devices>>,
    auth_budget: Mutex<(std::time::Instant, usize)>,
    idle: Duration,
    lease: Arc<Semaphore>,
    next: AtomicU64,
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    // Apply NO_NEW_PRIVS before the runtime creates any threads: on Linux it
    // is inherited by descendants of the calling thread, not its siblings.
    #[cfg(target_os = "linux")]
    if env::args_os()
        .nth(1)
        .is_some_and(|arg| arg == "--accounts" || arg == "--tenant" || arg == "--provision")
    {
        accounts::os_guard()?;
    }
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()?
        .block_on(run())
}
async fn run() -> Result<(), Box<dyn std::error::Error>> {
    if env::args_os().len() == 2 && env::args_os().nth(1).is_some_and(|arg| arg == "--version") {
        println!(
            "codex-mobile-server {} {} {} protocol=1",
            env!("CARGO_PKG_VERSION"),
            env::consts::OS,
            env::consts::ARCH
        );
        return Ok(());
    }
    if unsafe { libc::geteuid() } == 0 {
        return Err("run as an unprivileged service user".into());
    }
    // Hold a shared lock on the running executable so the offline installer
    // refuses upgrades or rollbacks even if no phone is currently attached.
    let running_binary = std::fs::File::open(env::current_exe()?)?;
    running_binary
        .try_lock_shared()
        .map_err(|_| "installation in progress or file locking unavailable")?;
    if env::args_os()
        .nth(1)
        .is_some_and(|arg| arg == "--accounts" || arg == "--tenant" || arg == "--provision")
    {
        #[cfg(target_os = "linux")]
        return accounts::run().await.map_err(Into::into);
        #[cfg(not(target_os = "linux"))]
        return Err("isolated account gateway requires Linux".into());
    }
    let mut args = env::args_os().skip(1);
    let token = args
        .next()
        .ok_or("usage: codex-mobile-server TOKEN_FILE [PORT] [CODEX_EXECUTABLE]")?;
    let port: u16 = match args.next() {
        Some(value) => value.to_str().ok_or("invalid port")?.parse()?,
        None => 4501,
    };
    let executable = args
        .next()
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("codex"));
    if args.next().is_some() || port == 0 {
        return Err("invalid arguments".into());
    }
    let idle = match env::var_os("CODEX_MOBILE_IDLE_SECONDS") {
        Some(raw) => raw.to_str().ok_or("invalid idle seconds")?.parse::<u64>()?,
        None => 900,
    };
    if !(1..=86400).contains(&idle) {
        return Err("idle seconds outside 1..=86400".into());
    }
    let devices = env::var_os("CODEX_MOBILE_DEVICE_DIR")
        .map(|p| devices::Devices::open(PathBuf::from(p)).map(Arc::new))
        .transpose()?;
    let app = Arc::new(App {
        token: Some(Token::load(&PathBuf::from(token))?),
        tenant_root: None,
        executable,
        adapter: chat_adapter::Adapter::from_env().await?,
        worker: Mutex::new(None),
        local: Arc::new(Semaphore::new(1)),
        devices,
        auth_budget: Mutex::new((std::time::Instant::now(), 0)),
        idle: Duration::from_secs(idle),
        lease: Arc::new(Semaphore::new(1)),
        next: AtomicU64::new(1),
    });
    let addr = SocketAddr::from(([127, 0, 0, 1], port));
    let listener = TcpListener::bind(addr).await?;
    eprintln!("Codex Mobile Bridge listening on {addr}; single trusted identity");
    axum::serve(
        listener,
        axum::Router::new()
            .route("/codex", get(upgrade))
            .with_state(app),
    )
    .await?;
    Ok(())
}

async fn upgrade(
    State(app): State<Arc<App>>,
    headers: HeaderMap,
    ws: WebSocketUpgrade,
) -> Response {
    {
        let mut budget = app.auth_budget.lock().await;
        if budget.0.elapsed() >= Duration::from_secs(60) {
            *budget = (std::time::Instant::now(), 0);
        }
        if budget.1 >= 60 {
            return StatusCode::TOO_MANY_REQUESTS.into_response();
        }
        budget.1 += 1;
    }
    if headers.contains_key("origin") || headers.get_all("authorization").iter().count() != 1 {
        return StatusCode::UNAUTHORIZED.into_response();
    }
    let header = headers.get("authorization").and_then(|v| v.to_str().ok());
    let identity = if app.token.as_ref().is_some_and(|t| t.accepts(header)) {
        None
    } else if let (Some(devices), Some(bearer)) = (&app.devices, header.filter(|h| h.len() == 71)) {
        let devices = devices.clone();
        let bearer = bearer.to_owned();
        match tokio::task::spawn_blocking(move || devices.authenticate(&bearer)).await {
            Ok(Some(id)) => Some(id),
            _ => return StatusCode::UNAUTHORIZED.into_response(),
        }
    } else {
        return StatusCode::UNAUTHORIZED.into_response();
    };
    let Ok(lease) = app.lease.clone().try_acquire_owned() else {
        return StatusCode::CONFLICT.into_response();
    };
    ws.max_message_size(FRAME_LIMIT)
        .max_frame_size(FRAME_LIMIT)
        .max_write_buffer_size(FRAME_LIMIT * 2)
        .on_upgrade(move |mut socket| async move {
            let _lease = lease;
            let id = app.next.fetch_add(1, Ordering::Relaxed);
            match app.get_worker().await {
                Ok(worker) => serve_socket(socket, worker, id, identity).await,
                Err(_) => {
                    eprintln!("Unable to launch Codex executable");
                    let _ = socket.send(Message::Close(None)).await;
                }
            }
        })
}

impl App {
    async fn get_worker(self: &Arc<Self>) -> io::Result<mpsc::Sender<Event>> {
        let mut slot = self.worker.lock().await;
        if let Some(sender) = slot.as_ref() {
            if sender.is_closed() {
                return Err(io::Error::other(
                    "transport stopped; explicit restart required",
                ));
            }
            return Ok(sender.clone());
        }
        let sender = start_worker(self.clone()).await?;
        *slot = Some(sender.clone());
        Ok(sender)
    }
}

async fn start_worker(app: Arc<App>) -> io::Result<mpsc::Sender<Event>> {
    let mut cmd = Command::new(&app.executable);
    let adapter = app.adapter.as_ref();
    cmd.arg("app-server");
    if let Some(root) = &app.tenant_root {
        cmd.current_dir(root)
            .arg("-c")
            .arg(r#"approval_policy="untrusted""#)
            .arg("-c")
            .arg(r#"sandbox_mode="workspace-write""#);
    }
    for key in [
        "CODEX_MOBILE_DEVICE_DIR",
        "CODEX_MOBILE_WORKSPACE",
        "CODEX_MOBILE_SETTINGS",
        "CODEX_MOBILE_SETTINGS_WRITE",
        "CODEX_MOBILE_GIT_WRITE",
        "CODEX_MOBILE_GIT_HOSTS",
        "CODEX_MOBILE_PROVIDER_TARGETS",
    ] {
        cmd.env_remove(key);
    }
    if let Some(adapter) = adapter {
        adapter.configure(&mut cmd);
    }
    let mut child = cmd
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .kill_on_drop(true)
        .spawn()?;
    let mut stdin = child
        .stdin
        .take()
        .ok_or_else(|| io::Error::other("missing stdin"))?;
    let stdout = child
        .stdout
        .take()
        .ok_or_else(|| io::Error::other("missing stdout"))?;
    let mut lines = FramedRead::new(stdout, LinesCodec::new_with_max_length(FRAME_LIMIT));
    let (tx, mut rx) = mpsc::channel(8);
    tokio::spawn(async move {
        let mut router = Router::default();
        let (responses, mut local) = mpsc::channel(8);
        let mut identity = None;
        let mut uploads = Arc::new(attachments::Session::default());
        let mut client: Option<(u64, mpsc::Sender<Value>)> = None;
        loop {
            let actions = tokio::select! {
                biased;
                Some(reply)=local.recv()=>router.handle_server(reply),
                event = rx.recv() => match event {
                    Some(Event::Attach(id, sender,device)) => {
                        identity=device;
                        uploads=Arc::new(attachments::Session::default());
                        router.attach(id); client = Some((id, sender)); vec![]
                    }
                    Some(Event::Detach(id)) => {
                        router.detach(id);
                        if client.as_ref().is_some_and(|(current, _)| *current == id) { client = None; uploads=Arc::new(attachments::Session::default()); }
                        vec![]
                    }
                    Some(Event::Frame(id, frame)) => router.handle_client(id, frame),
                    None => break,
                },
                line = lines.next() => match line {
                    Some(Ok(line)) => match serde_json::from_str(&line) {
                        Ok(frame) => router.handle_server(frame),
                        Err(_) => { eprintln!("Invalid upstream frame"); break; }
                    },
                    _ => { eprintln!("Codex stdout closed or exceeded limit"); break; }
                },
                _=tokio::time::sleep(app.idle),if router.can_evict()=>{
                    // The socket lease excludes a new attachment during shutdown.
                    let Ok(_idle_lease)=app.lease.clone().try_acquire_owned() else{continue;};
                    if !rx.is_empty(){continue;}
                    drop(stdin);
                    // Drain final output while Codex persists its session. No kill
                    // deadline: a slow flush must not be mistaken for idle state.
                    while lines.next().await.is_some(){}
                    let _=child.wait().await;
                    *app.worker.lock().await=None;
                    eprintln!("Idle Codex process exited");
                    return;
                },
            };
            let mut failed = false;
            for action in actions {
                match action {
                    Action::Local(frame) => rpc::dispatch(
                        app.clone(),
                        identity.clone(),
                        uploads.clone(),
                        frame,
                        &responses,
                    ),
                    Action::Up(frame) => {
                        let mut line = frame.to_string();
                        line.push('\n');
                        if !matches!(
                            timeout(IO_TIMEOUT, stdin.write_all(line.as_bytes())).await,
                            Ok(Ok(()))
                        ) {
                            failed = true;
                            break;
                        }
                    }
                    Action::Down(frame) => {
                        if let Some((id, sender)) = &client {
                            if sender.try_send(frame).is_err() {
                                router.detach(*id);
                                client = None;
                            }
                        }
                    }
                }
            }
            if failed {
                break;
            }
        }
        drop(client);
        let _ = child.kill().await;
        let _ = child.wait().await;
        eprintln!(
            "Codex transport stopped; inspect and restart explicitly; no automatic mutation replay"
        );
    });
    Ok(tx)
}

async fn serve_socket(
    socket: WebSocket,
    worker: mpsc::Sender<Event>,
    id: u64,
    identity: Option<String>,
) {
    let (down, mut incoming) = mpsc::channel(32);
    let (mut sink, mut stream) = socket.split();
    if !matches!(
        timeout(IO_TIMEOUT, worker.send(Event::Attach(id, down, identity))).await,
        Ok(Ok(()))
    ) {
        return;
    }
    loop {
        tokio::select! {
            frame = stream.next() => match frame {
                Some(Ok(Message::Text(text))) => {
                    let Ok(value) = serde_json::from_str::<Value>(text.as_str()) else { break; };
                    if !value.is_object() || !matches!(timeout(IO_TIMEOUT, worker.send(Event::Frame(id, value))).await, Ok(Ok(()))) { break; }
                }
                Some(Ok(Message::Ping(payload))) => {
                    if !matches!(timeout(IO_TIMEOUT, sink.send(Message::Pong(payload))).await, Ok(Ok(()))) { break; }
                }
                Some(Ok(Message::Pong(_))) => {}
                _ => break,
            },
            event = incoming.recv() => {
                let Some(frame) = event else { break; };
                if !matches!(timeout(IO_TIMEOUT, sink.send(Message::Text(frame.to_string().into()))).await, Ok(Ok(()))) { break; }
            }
        }
    }
    let _ = timeout(IO_TIMEOUT, worker.send(Event::Detach(id))).await;
    let _ = timeout(IO_TIMEOUT, sink.send(Message::Close(None))).await;
}
