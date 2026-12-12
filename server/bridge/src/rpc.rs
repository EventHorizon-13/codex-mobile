//! Bridge-only requests are authenticated and routed after the App Server
//! handshake, but never forwarded through Codex's stdin.
use super::{router::FRAME_LIMIT, App};
use serde_json::{json, Value};
use std::{
    sync::Arc,
    time::{SystemTime, UNIX_EPOCH},
};
use tokio::sync::mpsc;

fn capabilities(app: &App, owner: bool) -> Value {
    let models = app
        .adapter
        .as_ref()
        .map(|a| a.models.as_slice())
        .unwrap_or_default();
    let workspace = std::env::var_os("CODEX_MOBILE_WORKSPACE")
        .map(std::path::PathBuf::from)
        .is_some_and(|p| {
            p.is_absolute() && p.is_dir() && p.canonicalize().is_ok_and(|x| x.parent().is_some())
        });
    let settings = owner
        && cfg!(any(target_os = "linux", target_os = "macos"))
        && enabled("CODEX_MOBILE_SETTINGS")
        && std::env::var_os("CODEX_HOME")
            .map(std::path::PathBuf::from)
            .is_some_and(|p| p.is_absolute() && p.is_dir());
    json!({
        "protocolVersion":1,
        "workspace":workspace,
        "attachments":crate::attachments::root(app.tenant_root.as_deref()).is_some(),
        "gitWrite":workspace && enabled("CODEX_MOBILE_GIT_WRITE"),
        "settings":settings,
        "providerModels":settings,
        "settingsWrite":settings && enabled("CODEX_MOBILE_SETTINGS_WRITE"),
        "devices":owner && app.devices.is_some(),
        "chatAdapter":app.adapter.is_some(),
        "chatModels":models,
        "idleSeconds":app.idle.as_secs()
    })
}

fn enabled(name: &str) -> bool {
    std::env::var_os(name).is_some_and(|s| s == "1")
}
fn call(app: &App, owner: bool, method: &str, params: &Value) -> Result<Value, &'static str> {
    match method {
        "mobile/capabilities" => Ok(capabilities(app, owner)),
        m if m.starts_with("mobile/files/") || m.starts_with("mobile/git/") => {
            crate::workspace::handle(m, params)
        }
        #[cfg(any(target_os = "linux", target_os = "macos"))]
        "mobile/providers/models" if owner => crate::models::list(params),
        #[cfg(any(target_os = "linux", target_os = "macos"))]
        m if owner && (m.starts_with("mobile/config/") || m.starts_with("mobile/skills/")) => {
            crate::settings::handle(m, params)
        }
        m if m.starts_with("mobile/devices/") && owner => app
            .devices
            .as_ref()
            .ok_or("devices_disabled")?
            .handle(m, params),
        _ => Err("unsupported_or_unauthorized_mobile_method"),
    }
}

fn error(id: &Value, message: &str) -> Value {
    json!({"id":id,"error":{"code":-32002,"message":message}})
}
pub(crate) fn dispatch(
    app: Arc<App>,
    identity: Option<String>,
    uploads: Arc<crate::attachments::Session>,
    frame: Value,
    results: &mpsc::Sender<Value>,
) {
    // Never block the actor that must keep consuming approvals and turn events.
    let id = frame["id"].clone();
    let tx = results.clone();
    let slots = app.local.clone();
    tokio::spawn(async move {
        let Ok(Ok(permit)) =
            tokio::time::timeout(std::time::Duration::from_secs(20), slots.acquire_owned()).await
        else {
            let _ = tx.send(error(&id, "mobile_request_busy")).await;
            return;
        };
        let request_id = id.clone();
        let answer = tokio::task::spawn_blocking(move || {
            let _permit = permit;
            let method = frame["method"].as_str().unwrap_or("");
            let result = if method.starts_with("mobile/attachments/") {
                uploads.call(app.tenant_root.as_deref(), method, &frame["params"])
            } else {
                call(&app, identity.is_none(), method, &frame["params"])
            };
            let action = method
                .split('/')
                .nth(1)
                .filter(|name| {
                    matches!(
                        *name,
                        "capabilities"
                            | "devices"
                            | "attachments"
                            | "files"
                            | "git"
                            | "config"
                            | "skills"
                            | "agents"
                    )
                })
                .unwrap_or("unknown");
            let epoch = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_secs();
            let device = identity.as_deref().unwrap_or("owner");
            eprintln!(
                "audit ts={epoch} uid={} device={device} action={action} success={}",
                unsafe { libc::geteuid() },
                result.is_ok()
            );
            match result {
                Ok(value) => {
                    let reply = json!({"id":request_id,"result":value});
                    if reply.to_string().len() <= FRAME_LIMIT {
                        reply
                    } else {
                        error(&request_id, "mobile_response_too_large")
                    }
                }
                Err(message) => error(&request_id, message),
            }
        })
        .await
        .unwrap_or_else(|_| error(&id, "mobile_worker_error"));
        let _ = tx.send(answer).await;
    });
}
