mod auth;
mod router;

use auth::Token;
use router::{Action, Router, FRAME_LIMIT};
use axum::{extract::{State, ws::{Message, WebSocket, WebSocketUpgrade}}, http::{HeaderMap, StatusCode}, response::{IntoResponse, Response}, routing::get};
use futures_util::{SinkExt, StreamExt};
use serde_json::Value;
use std::{env, io, net::SocketAddr, path::PathBuf, process::Stdio, sync::{Arc, atomic::{AtomicU64, Ordering}}, time::Duration};
use tokio::{io::AsyncWriteExt, net::TcpListener, process::Command, sync::{mpsc, OnceCell, Semaphore}, time::timeout};
use tokio_util::codec::{FramedRead, LinesCodec};

const IO_TIMEOUT: Duration = Duration::from_secs(10);
enum Event { Attach(u64, mpsc::Sender<Value>), Detach(u64), Frame(u64, Value) }

struct App {
    token: Token,
    executable: PathBuf,
    worker: OnceCell<mpsc::Sender<Event>>,
    lease: Arc<Semaphore>,
    next: AtomicU64,
}

#[tokio::main(flavor = "multi_thread", worker_threads = 2)]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    if unsafe { libc::geteuid() } == 0 {
        return Err("run as an unprivileged service user".into());
    }
    let mut args = env::args_os().skip(1);
    let token = args.next().ok_or("usage: codex-mobile-server TOKEN_FILE [PORT] [CODEX_EXECUTABLE]")?;
    let port: u16 = match args.next() {
        Some(value) => value.to_str().ok_or("invalid port")?.parse()?,
        None => 4501,
    };
    let executable = args.next().map(PathBuf::from).unwrap_or_else(|| PathBuf::from("codex"));
    if args.next().is_some() || port == 0 { return Err("invalid arguments".into()); }
    let app = Arc::new(App {
        token: Token::load(&PathBuf::from(token))?, executable,
        worker: OnceCell::new(), lease: Arc::new(Semaphore::new(1)), next: AtomicU64::new(1),
    });
    let addr = SocketAddr::from(([127, 0, 0, 1], port));
    let listener = TcpListener::bind(addr).await?;
    eprintln!("Codex Mobile Bridge listening on {addr}; single trusted identity");
    axum::serve(listener, axum::Router::new().route("/codex", get(upgrade)).with_state(app)).await?;
    Ok(())
}

async fn upgrade(State(app): State<Arc<App>>, headers: HeaderMap, ws: WebSocketUpgrade) -> Response {
    if headers.contains_key("origin") || !app.token.accepts(headers.get("authorization").and_then(|v| v.to_str().ok())) {
        return StatusCode::UNAUTHORIZED.into_response();
    }
    let Ok(lease) = app.lease.clone().try_acquire_owned() else { return StatusCode::CONFLICT.into_response(); };
    ws.max_message_size(FRAME_LIMIT).max_frame_size(FRAME_LIMIT).max_write_buffer_size(FRAME_LIMIT * 2)
        .on_upgrade(move |mut socket| async move {
            let _lease = lease;
            let id = app.next.fetch_add(1, Ordering::Relaxed);
            match app.worker.get_or_try_init(|| start_worker(app.executable.clone())).await {
                Ok(worker) => serve_socket(socket, worker.clone(), id).await,
                Err(_) => {
                    eprintln!("Unable to launch Codex executable");
                    let _ = socket.send(Message::Close(None)).await;
                }
            }
        })
}

async fn start_worker(executable: PathBuf) -> io::Result<mpsc::Sender<Event>> {
    let mut child = Command::new(executable).arg("app-server")
        .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null())
        .kill_on_drop(true).spawn()?;
    let mut stdin = child.stdin.take().ok_or_else(|| io::Error::other("missing stdin"))?;
    let stdout = child.stdout.take().ok_or_else(|| io::Error::other("missing stdout"))?;
    let mut lines = FramedRead::new(stdout, LinesCodec::new_with_max_length(FRAME_LIMIT));
    let (tx, mut rx) = mpsc::channel(8);
    tokio::spawn(async move {
        let mut router = Router::default();
        let mut client: Option<(u64, mpsc::Sender<Value>)> = None;
        loop {
            let actions = tokio::select! {
                event = rx.recv() => match event {
                    Some(Event::Attach(id, sender)) => {
                        router.attach(id); client = Some((id, sender)); vec![]
                    }
                    Some(Event::Detach(id)) => {
                        router.detach(id);
                        if client.as_ref().is_some_and(|(current, _)| *current == id) { client = None; }
                        vec![]
                    }
                    Some(Event::Frame(id, frame)) => router.from_client(id, frame),
                    None => break,
                },
                line = lines.next() => match line {
                    Some(Ok(line)) => match serde_json::from_str(&line) {
                        Ok(frame) => router.from_server(frame),
                        Err(_) => { eprintln!("Invalid upstream frame"); break; }
                    },
                    _ => { eprintln!("Codex stdout closed or exceeded limit"); break; }
                }
            };
            let mut failed = false;
            for action in actions {
                match action {
                    Action::Up(frame) => {
                        let mut line = frame.to_string();
                        line.push('\n');
                        if !matches!(timeout(IO_TIMEOUT, stdin.write_all(line.as_bytes())).await, Ok(Ok(()))) {
                            failed = true; break;
                        }
                    }
                    Action::Down(frame) => {
                        if let Some((id, sender)) = &client {
                            if sender.try_send(frame).is_err() {
                                router.detach(*id); client = None;
                            }
                        }
                    }
                }
            }
            if failed { break; }
        }
        drop(client);
        let _ = child.kill().await;
        let _ = child.wait().await;
        eprintln!("Codex transport stopped; inspect and restart explicitly; no automatic mutation replay");
    });
    Ok(tx)
}

async fn serve_socket(socket: WebSocket, worker: mpsc::Sender<Event>, id: u64) {
    let (down, mut incoming) = mpsc::channel(32);
    let (mut sink, mut stream) = socket.split();
    if !matches!(timeout(IO_TIMEOUT, worker.send(Event::Attach(id, down))).await, Ok(Ok(()))) { return; }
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
