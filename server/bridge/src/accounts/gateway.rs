//! Loopback-only authentication broker. The broker never starts Codex.
use super::{
    isolation,
    store::{self, Session, Store},
    Result,
};
use crate::{FRAME_LIMIT, IO_TIMEOUT};
use axum::{
    body::to_bytes,
    extract::{
        ws::{Message, WebSocket, WebSocketUpgrade},
        Path, Request, State,
    },
    http::{header, HeaderMap, StatusCode},
    response::{IntoResponse, Response},
    routing::{get, post},
    Router,
};
use futures_util::StreamExt;
use serde_json::{json, Value};
use std::{
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
use tokio::{
    net::{TcpListener, UnixStream},
    sync::{watch, Semaphore},
    time::timeout,
};

struct Gateway {
    db: Mutex<Store>,
    throttle: Mutex<Window>,
    hashes: Arc<Semaphore>,
    operations: Arc<Semaphore>,
    sockets: Arc<Semaphore>,
    changes: watch::Sender<u64>,
}
struct Window {
    since: Instant,
    requests: u32,
    passwords: u32,
}
impl Window {
    fn new() -> Self {
        Self {
            since: Instant::now(),
            requests: 0,
            passwords: 0,
        }
    }
    fn accept(&mut self, hash: bool) -> bool {
        if self.since.elapsed() >= Duration::from_secs(60) {
            *self = Self::new();
        }
        if self.requests >= 240 || hash && self.passwords >= 12 {
            return false;
        }
        self.requests += 1;
        self.passwords += u32::from(hash);
        true
    }
}
impl Gateway {
    async fn authenticated(self: &Arc<Self>, digest: String) -> Result<Session> {
        let state = self.clone();
        let lease = state
            .operations
            .clone()
            .try_acquire_owned()
            .map_err(|_| "busy")?;
        tokio::task::spawn_blocking(move || {
            let _lease = lease;
            state
                .db
                .lock()
                .map_err(|_| "unavailable")?
                .authenticate(&digest)
        })
        .await
        .map_err(|_| "unavailable")?
    }
    fn allow(&self, password: bool) -> bool {
        self.throttle.lock().is_ok_and(|mut w| w.accept(password))
    }
}
fn routes(db: Store) -> Router {
    let broker = Arc::new(Gateway {
        db: Mutex::new(db),
        throttle: Mutex::new(Window::new()),
        hashes: Arc::new(Semaphore::new(1)),
        operations: Arc::new(Semaphore::new(8)),
        sockets: Arc::new(Semaphore::new(32)),
        changes: watch::channel(0).0,
    });
    Router::new()
        .route("/account/{operation}", post(account))
        .route("/codex", get(upgrade))
        .with_state(broker)
}
pub(super) async fn serve(db: Store, port: u16) -> Result<()> {
    let listener = TcpListener::bind((std::net::Ipv4Addr::LOCALHOST, port))
        .await
        .map_err(|_| "cannot_bind_gateway")?;
    let router = routes(db);
    eprintln!("Local account gateway listening on 127.0.0.1:{port}");
    axum::serve(listener, router)
        .await
        .map_err(|_| "gateway_stopped")
}
fn token(headers: &HeaderMap) -> Result<String> {
    if headers.get_all(header::AUTHORIZATION).iter().count() != 1 {
        return Err("unauthorized");
    }
    headers
        .get(header::AUTHORIZATION)
        .and_then(|s| s.to_str().ok())
        .and_then(|s| s.strip_prefix("Bearer "))
        .filter(|s| s.len() == 64 && s.bytes().all(|b| b.is_ascii_hexdigit()))
        .map(store::digest)
        .ok_or("unauthorized")
}
fn reply(res: Result<Value>) -> Response {
    let (status, body) = match res {
        Ok(value) => (StatusCode::OK, value),
        Err(code) => {
            let status = match code {
                "unauthorized" => StatusCode::UNAUTHORIZED,
                "forbidden" => StatusCode::FORBIDDEN,
                "busy" | "device_limit" => StatusCode::TOO_MANY_REQUESTS,
                "unavailable" => StatusCode::SERVICE_UNAVAILABLE,
                _ => StatusCode::BAD_REQUEST,
            };
            (status, json!({"error":code}))
        }
    };
    (
        status,
        [
            (header::CACHE_CONTROL, "no-store"),
            (header::CONTENT_TYPE, "application/json"),
        ],
        body.to_string(),
    )
        .into_response()
}
async fn account(
    State(state): State<Arc<Gateway>>,
    Path(op): Path<String>,
    request: Request,
) -> Response {
    reply(process(state, op, request).await)
}
async fn process(state: Arc<Gateway>, op: String, request: Request) -> Result<Value> {
    let headers = request.headers();
    if !matches!(
        op.as_str(),
        "login" | "me" | "users" | "update" | "password" | "devices" | "revoke"
    ) || headers.contains_key(header::ORIGIN)
        || !headers
            .get(header::CONTENT_TYPE)
            .and_then(|h| h.to_str().ok())
            .is_some_and(|s| s.split(';').next() == Some("application/json"))
    {
        return Err("invalid_request");
    }
    let password = matches!(op.as_str(), "login" | "password");
    if !state.allow(password) {
        return Err("busy");
    }
    let digest = if op == "login" {
        None
    } else {
        Some(token(headers)?)
    };
    let permit = state
        .operations
        .clone()
        .try_acquire_owned()
        .map_err(|_| "busy")?;
    let bytes = timeout(IO_TIMEOUT, to_bytes(request.into_body(), 8192))
        .await
        .map_err(|_| "invalid_request")?
        .map_err(|_| "invalid_request")?;
    let params: Value = serde_json::from_slice(&bytes).map_err(|_| "invalid_request")?;
    if !params.is_object() {
        return Err("invalid_request");
    }
    let hasher = if password {
        Some(
            state
                .hashes
                .clone()
                .try_acquire_owned()
                .map_err(|_| "busy")?,
        )
    } else {
        None
    };
    tokio::task::spawn_blocking(move || {
        let _permits = (permit, hasher);
        let mut db = state.db.lock().map_err(|_| "unavailable")?;
        let result = db.call(&op, digest.as_deref(), &params);
        if result.is_ok() && matches!(op.as_str(), "revoke" | "update" | "password") {
            // Must happen even if the requesting client already disconnected.
            state.changes.send_modify(|rev| *rev = rev.wrapping_add(1));
        }
        eprintln!(
            "audit ts={} action=account/{op} ok={}",
            store::now().unwrap_or_default(),
            result.is_ok()
        );
        result
    })
    .await
    .map_err(|_| "unavailable")?
}

async fn upgrade(
    State(state): State<Arc<Gateway>>,
    headers: HeaderMap,
    ws: WebSocketUpgrade,
) -> Response {
    if headers.contains_key(header::ORIGIN) {
        return reply(Err("forbidden"));
    }
    if !state.allow(false) {
        return reply(Err("busy"));
    }
    let Ok(hash) = token(&headers) else {
        return reply(Err("unauthorized"));
    };
    let Ok(lease) = state.sockets.clone().try_acquire_owned() else {
        return reply(Err("busy"));
    };
    let mut changes = state.changes.subscribe();
    let Ok(session) = state.authenticated(hash.clone()).await else {
        return reply(Err("unauthorized"));
    };
    // Do not accept an upload or reveal a prompt before both peers attest.
    let Ok(Ok(pipe)) = timeout(IO_TIMEOUT, connect(&session)).await else {
        return reply(Err("unavailable"));
    };
    if changes.has_changed().unwrap_or(true) {
        return reply(Err("unauthorized"));
    }
    ws.max_message_size(FRAME_LIMIT)
        .max_frame_size(FRAME_LIMIT)
        .max_write_buffer_size(FRAME_LIMIT * 2)
        .on_upgrade(move |socket| async move {
            let _lease = lease;
            let _ = proxy(socket, pipe, state, &mut changes, session, hash).await;
        })
}
async fn connect(session: &Session) -> Result<isolation::Pipe> {
    let socket = UnixStream::connect(&session.socket)
        .await
        .map_err(|_| "unavailable")?;
    isolation::verify_peer(&socket, session.uid)?;
    let mut pipe = isolation::pipe(socket);
    isolation::send(
        &mut pipe,
        json!({"protocol":1,"username":session.username,"role":session.role,
        "group":session.group,"workspace":session.workspace,"accountId":session.account_id}),
    )
    .await?;
    let ready = isolation::receive(&mut pipe).await?;
    if ready["ready"] != true || ready["protocol"] != 1 || ready["workspace"] != session.workspace {
        return Err("unavailable");
    }
    Ok(pipe)
}
async fn proxy(
    mut socket: WebSocket,
    mut pipe: isolation::Pipe,
    state: Arc<Gateway>,
    changes: &mut watch::Receiver<u64>,
    session: Session,
    hash: String,
) -> Result<()> {
    let expiry = tokio::time::sleep(Duration::from_secs(
        session.expires.saturating_sub(store::now()?),
    ));
    tokio::pin!(expiry);
    eprintln!(
        "audit ts={} uid={} device={} action=attach",
        store::now()?,
        session.uid,
        session.device_id
    );
    loop {
        tokio::select! {
            biased;
            _=&mut expiry=>return Err("expired"),
            changed=changes.changed()=>{
                changed.map_err(|_|"unavailable")?;
                state.authenticated(hash.clone()).await?;
            },
            request=socket.next()=>{
                let msg=request.ok_or("closed")?.map_err(|_|"closed")?;
                match msg{
                    Message::Text(text)=>{
                        let value:Value=serde_json::from_str(&text).map_err(|_|"invalid_request")?;
                        if !value.is_object(){return Err("invalid_request");}
                        // Send only one canonical JSON object per private frame.
                        isolation::send(&mut pipe,value).await?;
                    }
                    Message::Ping(payload)=>timeout(IO_TIMEOUT,socket.send(Message::Pong(payload))).await.map_err(|_|"timeout")?.map_err(|_|"closed")?,
                    Message::Pong(_)=>{},
                    _=>return Ok(()),
                }
            },
            response=pipe.next()=>{
                let line=response.ok_or("closed")?.map_err(|_|"closed")?;
                timeout(IO_TIMEOUT,socket.send(Message::Text(line.into()))).await.map_err(|_|"timeout")?.map_err(|_|"closed")?;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn account_http_sign_in_scope_and_logout() {
        let mut db = Store::new(rusqlite::Connection::open_in_memory().unwrap()).unwrap();
        db.provision(
            "reader",
            24001,
            "/run/reader.sock",
            "/srv/reader",
            "user",
            "example-password",
        )
        .unwrap();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}/account", listener.local_addr().unwrap());
        let router = routes(db);
        tokio::spawn(async move {
            axum::serve(listener, router).await.unwrap();
        });
        let client = reqwest::Client::builder().no_proxy().build().unwrap();
        let op = |name: &str| client.post(format!("{base}/{name}"));
        let login =
            json!({"username":"reader","password":"example-password","deviceName":"iPhone"});
        assert_eq!(
            op("login")
                .header("origin", "null")
                .json(&login)
                .send()
                .await
                .unwrap()
                .status(),
            StatusCode::BAD_REQUEST
        );
        let response = op("login").json(&login).send().await.unwrap();
        assert_eq!(response.headers()["cache-control"], "no-store");
        let credentials = response.json::<Value>().await.unwrap();
        assert_eq!(credentials["group"], "viewer");
        let auth = |name: &str, params: Value| {
            op(name)
                .bearer_auth(credentials["token"].as_str().unwrap())
                .json(&params)
        };
        let me = auth("me", json!({}))
            .send()
            .await
            .unwrap()
            .json::<Value>()
            .await
            .unwrap();
        assert_eq!(me["accountId"], credentials["accountId"]);
        assert!(me.get("token").is_none());
        assert_eq!(
            auth("users", json!({})).send().await.unwrap().status(),
            StatusCode::FORBIDDEN
        );
        let revoke = json!({"id":credentials["deviceId"],"confirmed":true});
        assert_eq!(
            auth("revoke", revoke).send().await.unwrap().status(),
            StatusCode::OK
        );
        assert_eq!(
            auth("me", json!({})).send().await.unwrap().status(),
            StatusCode::UNAUTHORIZED
        );
    }

    #[test]
    fn throttle_password_work_separately() {
        let mut w = Window::new();
        for _ in 0..12 {
            assert!(w.accept(true));
        }
        assert!(!w.accept(true));
        assert!(w.accept(false));
    }
}
