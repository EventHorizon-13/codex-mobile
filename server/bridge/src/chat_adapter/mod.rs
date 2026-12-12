//! Host-controlled, opt-in adapter. With no config there is neither an HTTP
//! listener nor a change to Codex's own provider selection.
mod request;
mod stream;
#[cfg(test)]
mod tests;

use axum::{
    body::{to_bytes, Body, Bytes},
    extract::{Request, State},
    http::{header, HeaderMap, HeaderName, HeaderValue, StatusCode},
    response::{IntoResponse, Response},
    routing::post,
    Router,
};
use futures_util::stream::unfold;
use reqwest::{Client, Url};
use serde_json::{json, Value};
use std::{
    collections::HashSet,
    env,
    fs::OpenOptions,
    io::{self, Read},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::Path,
    sync::Arc,
    time::Duration,
};
use subtle::ConstantTimeEq;
use tokio::{
    net::TcpListener,
    process::Command,
    sync::{mpsc, Semaphore},
    time::timeout,
};

type Result<T> = std::result::Result<T, &'static str>;
const CONFIG: &str = "CODEX_MOBILE_CHAT_CONFIG";
const LOCAL_KEY: &str = "CODEX_MOBILE_LOCAL_TOKEN";
const REQUEST_LIMIT: usize = 2 * 1024 * 1024;
const READ_TIMEOUT: Duration = Duration::from_secs(120);

pub(crate) struct Adapter {
    pub(crate) models: Vec<String>,
    port: u16,
    secret: String,
    default_model: String,
}
struct Provider {
    url: Url,
    headers: HeaderMap,
    models: HashSet<String>,
    default_model: String,
}
struct Gateway {
    provider: Provider,
    client: Client,
    bearer: String,
    slots: Arc<Semaphore>,
}

fn secret() -> Result<String> {
    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes).map_err(|_| "random token generation failed")?;
    Ok(bytes.iter().map(|b| format!("{b:02x}")).collect())
}

impl Provider {
    fn load(path: &Path) -> Result<Self> {
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(path)
            .map_err(|_| "cannot open private chat config")?;
        let info = file
            .metadata()
            .map_err(|_| "cannot inspect private chat config")?;
        if !info.is_file() || info.mode() & 0o077 != 0 || info.uid() != unsafe { libc::geteuid() } {
            return Err("chat config must be private and owned by service user");
        }
        let mut bytes = vec![];
        file.take(65537)
            .read_to_end(&mut bytes)
            .map_err(|_| "cannot read chat config")?;
        if bytes.len() > 65536 {
            return Err("chat config exceeds 64 KiB");
        }
        Self::parse(serde_json::from_slice(&bytes).map_err(|_| "invalid chat config JSON")?)
    }
    fn parse(config: Value) -> Result<Self> {
        if config
            .as_object()
            .ok_or("invalid chat config")?
            .keys()
            .any(|k| !matches!(k.as_str(), "endpoint" | "models" | "api_key" | "headers"))
        {
            return Err("unknown chat config field");
        }
        let url = Url::parse(config["endpoint"].as_str().ok_or("missing endpoint")?)
            .map_err(|_| "invalid endpoint")?;
        if url.scheme() != "https"
            || url.host().is_none()
            || url.password().is_some()
            || !url.username().is_empty()
            || url.query().is_some()
            || url.fragment().is_some()
        {
            return Err("expected fixed HTTPS endpoint without credentials, query or fragment");
        }
        let mut models = HashSet::new();
        let list = config["models"]
            .as_array()
            .filter(|l| !l.is_empty() && l.len() <= 256)
            .ok_or("invalid models")?;
        for model in list {
            let id = model
                .as_str()
                .filter(|s| {
                    !s.is_empty()
                        && s.len() <= 256
                        && s.bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b"-._/:@+".contains(&b))
                })
                .ok_or("invalid model ID")?;
            if !models.insert(id.to_owned()) {
                return Err("duplicate model ID");
            }
        }
        let default_model = list[0].as_str().unwrap().to_owned();
        let key = config["api_key"]
            .as_str()
            .filter(|s| !s.is_empty() && s.len() <= 8192 && s.bytes().all(|b| b.is_ascii_graphic()))
            .ok_or("invalid api key")?;
        let mut authorization =
            HeaderValue::from_str(&format!("Bearer {key}")).map_err(|_| "invalid api key")?;
        authorization.set_sensitive(true);
        let mut headers = HeaderMap::new();
        headers.insert(header::AUTHORIZATION, authorization);
        headers.insert(
            header::ACCEPT,
            HeaderValue::from_static("text/event-stream"),
        );
        if let Some(extra) = config.get("headers") {
            for (k, v) in extra
                .as_object()
                .filter(|o| o.len() <= 16)
                .ok_or("invalid headers")?
            {
                let name = HeaderName::from_bytes(k.as_bytes()).map_err(|_| "invalid header")?;
                if !matches!(
                    name.as_str(),
                    "http-referer" | "openai-organization" | "openai-project"
                ) && !name.as_str().starts_with("x-")
                    || name.as_str().starts_with("x-forwarded-")
                    || headers.contains_key(&name)
                {
                    return Err("prohibited header");
                }
                let mut value = HeaderValue::from_str(v.as_str().ok_or("invalid header")?)
                    .map_err(|_| "invalid header")?;
                value.set_sensitive(true);
                headers.insert(name, value);
            }
        }
        Ok(Self {
            url,
            headers,
            models,
            default_model,
        })
    }
}
impl Adapter {
    pub(crate) async fn from_env() -> Result<Option<Self>> {
        let Some(path) = env::var_os(CONFIG) else {
            return Ok(None);
        };
        Self::start(Provider::load(Path::new(&path))?)
            .await
            .map(Some)
    }
    async fn start(provider: Provider) -> Result<Self> {
        let secret = secret()?;
        let client = Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .no_proxy()
            .retry(reqwest::retry::never())
            .connect_timeout(Duration::from_secs(10))
            .read_timeout(READ_TIMEOUT)
            .timeout(Duration::from_secs(1800))
            .pool_max_idle_per_host(1)
            .build()
            .map_err(|_| "failed creating chat client")?;
        let listener = TcpListener::bind("127.0.0.1:0")
            .await
            .map_err(|_| "failed to bind chat adapter")?;
        let port = listener
            .local_addr()
            .map_err(|_| "failed to inspect chat listener")?
            .port();
        let default_model = provider.default_model.clone();
        let mut models: Vec<_> = provider.models.iter().cloned().collect();
        models.sort();
        if let Some(pos) = models.iter().position(|s| s == &default_model) {
            models.swap(0, pos);
        }
        let state = Arc::new(Gateway {
            client,
            provider,
            bearer: format!("Bearer {secret}"),
            slots: Arc::new(Semaphore::new(2)),
        });
        let service = Router::new()
            .route("/v1/responses", post(responses))
            .with_state(state);
        tokio::spawn(async move {
            if axum::serve(listener, service).await.is_err() {
                eprintln!("Local chat adapter stopped");
            }
        });
        Ok(Self {
            models,
            port,
            secret,
            default_model,
        })
    }
    pub(crate) fn configure(&self, cmd: &mut Command) {
        cmd.env_remove(CONFIG).env(LOCAL_KEY,&self.secret)
            .arg("-c").arg("web_search=\"disabled\"")
            .arg("-c").arg("model_provider=\"mobile_chat\"")
            .arg("-c").arg(format!("model=\"{}\"",self.default_model))
            .arg("-c").arg(format!("model_providers.mobile_chat={{name=\"Mobile Chat\",base_url=\"http://127.0.0.1:{}/v1\",env_key=\"{LOCAL_KEY}\",wire_api=\"responses\",request_max_retries=0,stream_max_retries=0,supports_websockets=false}}",self.port));
    }
}

fn error(status: StatusCode, code: &str) -> Response {
    let body =
        json!({"error":{"type":"bridge_adapter_error","code":code,"message":code}}).to_string();
    (status, [(header::CONTENT_TYPE, "application/json")], body).into_response()
}

async fn responses(State(gateway): State<Arc<Gateway>>, request: Request) -> Response {
    let headers = request.headers();
    if headers.contains_key(header::ORIGIN)
        || headers.get_all(header::AUTHORIZATION).iter().count() != 1
        || !headers
            .get(header::AUTHORIZATION)
            .is_some_and(|value| bool::from(value.as_bytes().ct_eq(gateway.bearer.as_bytes())))
    {
        return error(StatusCode::UNAUTHORIZED, "unauthorized");
    }
    let Ok(permit) = gateway.slots.clone().try_acquire_owned() else {
        return error(StatusCode::TOO_MANY_REQUESTS, "busy");
    };
    let body = match timeout(
        Duration::from_secs(15),
        to_bytes(request.into_body(), REQUEST_LIMIT),
    )
    .await
    {
        Ok(Ok(bytes)) => bytes,
        Ok(Err(_)) => return error(StatusCode::PAYLOAD_TOO_LARGE, "request_too_large"),
        Err(_) => return error(StatusCode::REQUEST_TIMEOUT, "request_timeout"),
    };
    let Ok(input) = serde_json::from_slice::<Value>(&body) else {
        return error(StatusCode::BAD_REQUEST, "invalid_json");
    };
    drop(body);
    if !input["model"]
        .as_str()
        .is_some_and(|model| gateway.provider.models.contains(model))
    {
        return error(StatusCode::BAD_REQUEST, "model_not_allowed");
    }
    let payload = match request::convert(&input) {
        Ok(value) => value,
        Err(code) => return error(StatusCode::BAD_REQUEST, code),
    };
    let Ok(id) = secret() else {
        return error(StatusCode::INTERNAL_SERVER_ERROR, "rng_error");
    };
    let mut decoder = stream::Decoder::new(format!("resp_{id}"), &input);
    drop(input);
    let request = gateway
        .client
        .post(gateway.provider.url.clone())
        .headers(gateway.provider.headers.clone())
        .json(&payload);
    drop(payload);
    let upstream = match request.send().await {
        Ok(response)
            if response.status() == StatusCode::OK
                && response
                    .headers()
                    .get(header::CONTENT_TYPE)
                    .and_then(|v| v.to_str().ok())
                    .and_then(|s| s.split(';').next())
                    .is_some_and(|s| s.trim().eq_ignore_ascii_case("text/event-stream")) =>
        {
            response
        }
        Ok(response) if response.status().is_client_error() => {
            return error(response.status(), "upstream_rejected_request")
        }
        _ => return error(StatusCode::BAD_GATEWAY, "upstream_unavailable_or_not_sse"),
    };
    let (tx, rx) = mpsc::channel::<Bytes>(2);
    tokio::spawn(async move {
        let _permit = permit;
        if tx.send(decoder.start().into()).await.is_err() {
            return;
        }
        if let Err(code) = relay(&tx, &mut decoder, upstream).await {
            let _ = timeout(Duration::from_secs(5), tx.send(decoder.fail(code).into())).await;
        }
    });
    let stream = unfold(rx, |mut rx| async move {
        rx.recv().await.map(|bytes| (Ok::<_, io::Error>(bytes), rx))
    });
    (
        [
            (header::CONTENT_TYPE, "text/event-stream"),
            (header::CACHE_CONTROL, "no-store"),
        ],
        Body::from_stream(stream),
    )
        .into_response()
}
async fn relay(
    tx: &mpsc::Sender<Bytes>,
    decoder: &mut stream::Decoder,
    mut upstream: reqwest::Response,
) -> Result<()> {
    loop {
        let chunk = tokio::select! {
            _=tx.closed()=>return Ok(()),
            body=upstream.chunk()=>body.map_err(|_|"upstream_read_error")?.ok_or("unexpected_eof")?,
        };
        for part in chunk.chunks(8192) {
            let bytes = decoder.consume(part)?;
            if !bytes.is_empty()
                && !matches!(
                    timeout(Duration::from_secs(30), tx.send(bytes.into())).await,
                    Ok(Ok(()))
                )
            {
                return Ok(());
            }
            if decoder.ended() {
                return Ok(());
            }
        }
    }
}
