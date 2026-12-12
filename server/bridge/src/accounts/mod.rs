//! Linux account gateway. Legacy single-user mode remains separate. The broker
//! has no executable settings and cannot launch Codex. Workers never open TCP
//! application listeners and are bound one per dedicated Unix user.
mod gateway;
mod isolation;
pub(super) use isolation::os_guard;
mod policy;
mod store;
#[cfg(test)]
mod tests;
use super::{App, Arc, AtomicU64, Duration, Mutex, Semaphore};
#[cfg(test)]
use serde_json::Value;
use std::{
    env,
    fs::OpenOptions,
    io::{self, IsTerminal, Read},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::Path,
};
type Result<T> = std::result::Result<T, &'static str>;
fn valid_path(path: &str) -> bool {
    let p = Path::new(path);
    p.is_absolute()
        && p.parent().is_some()
        && !path.chars().any(char::is_control)
        && path.len() <= 4096
        && path
            .split('/')
            .skip(1)
            .all(|s| !matches!(s, "" | "." | ".."))
}
fn database(dir: &str, provision: bool) -> Result<store::Store> {
    use rusqlite::{Connection, OpenFlags};
    isolation::private(Path::new(dir))?;
    let path = Path::new(dir).join("accounts.sqlite3");
    let file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(provision)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(&path)
        .map_err(|_| "cannot_open_account_store")?;
    let meta = file.metadata().map_err(|_| "cannot_check_account_store")?;
    if !meta.is_file()
        || meta.mode() & 0o077 != 0
        || meta.nlink() != 1
        || meta.uid() != unsafe { libc::geteuid() }
    {
        return Err("insecure_account_store");
    }
    let flags = OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NOFOLLOW;
    store::Store::new(
        Connection::open_with_flags(path, flags).map_err(|_| "cannot_open_account_store")?,
    )
}
pub(super) async fn run() -> Result<()> {
    let args = env::args_os()
        .skip(1)
        .map(|s| s.into_string().map_err(|_| "invalid_arguments"))
        .collect::<Result<Vec<_>>>()?;
    match args.first().map(String::as_str){
        Some("--accounts") if args.len()==3=>{
            let port=args[2].parse::<u16>().ok().filter(|p|*p!=0).ok_or("invalid_port")?;
            let db=database(&args[1],false)?;
            let lock=std::fs::File::open(&args[1]).map_err(|_|"cannot_lock_store")?;
            lock.try_lock().map_err(|_|"gateway_already_running")?;
            gateway::serve(db,port).await
        }
        Some("--provision") if args.len()==7=>{
            let uid=args[3].parse::<u32>().map_err(|_|"invalid_user_id")?;
            isolation::other(uid)?;
            if io::stdin().is_terminal(){return Err("password_required_from_private_pipe_not_tty");}
            let mut password=String::new();
            io::stdin().take(260).read_to_string(&mut password).map_err(|_|"invalid_password")?;
            let password=password.trim_end_matches(['\n','\r']);
            if password.contains(['\n','\r']){return Err("invalid_password");}
            database(&args[1],true)?.provision(&args[2],uid,&args[4],&args[5],&args[6],password)?;
            eprintln!("Provisioned account; worker peer identity must still be verified at connection");
            Ok(())
        }
        Some("--tenant") if args.len()==4=>{
            let gateway=args[2].parse::<u32>().map_err(|_|"invalid_gateway_uid")?;
            isolation::other(gateway)?;
            let root=isolation::workspace()?;
            let executable=Path::new(&args[3]);
            if !executable.is_absolute()||!executable.is_file(){return Err("invalid_codex_executable");}
            let idle=env::var("CODEX_MOBILE_IDLE_SECONDS").unwrap_or_else(|_|"900".into()).parse::<u64>().ok()
                .filter(|s|(1..=86400).contains(s)).ok_or("invalid_idle_seconds")?;
            let app=Arc::new(App{
                token:None,executable:executable.to_owned(),tenant_root:Some(root),
                adapter:super::chat_adapter::Adapter::from_env().await?,
                worker:Mutex::new(None),local:Arc::new(Semaphore::new(1)),devices:None,
                auth_budget:Mutex::new((std::time::Instant::now(),0)),idle:Duration::from_secs(idle),
                lease:Arc::new(Semaphore::new(1)),next:AtomicU64::new(1),
            });
            isolation::serve(app,args[1].clone().into(),gateway).await
        }
        _=>Err("usage: --accounts STORE PORT | --provision STORE NAME UID SOCKET WORKSPACE ROLE | --tenant SOCKET GATEWAY_UID ABSOLUTE_CODEX_PATH")
    }
}
