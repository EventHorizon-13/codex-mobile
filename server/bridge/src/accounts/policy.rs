//! Fail-closed allowlist; a device cannot provide a different workspace,
//! executable, provider config, approval policy or sandbox through raw RPC.
use super::Result;
use serde_json::{json, Value};
const DENIED: &str = "forbidden";
pub(super) fn authorize(group: &str, root: &str, frame: &mut Value) -> Result<()> {
    let write = matches!(group, "developer" | "maintainer");
    let manage = group == "maintainer";
    if !write && group != "viewer" {
        return Err(DENIED);
    }
    if !frame.is_object() {
        return Err(DENIED);
    }
    let Some(method) = frame["method"].as_str().map(str::to_owned) else {
        // The native router additionally requires a matching pending approval ID.
        return if write
            && frame.get("method").is_none()
            && frame.get("id").is_some()
            && (frame.get("result").is_some() != frame.get("error").is_some())
        {
            Ok(())
        } else {
            Err(DENIED)
        };
    };
    if !frame["params"].is_object() && !frame["params"].is_null() {
        return Err(DENIED);
    }
    if frame["params"].is_null() {
        frame["params"] = json!({});
    }
    let params = &mut frame["params"];
    if !params["cwd"].is_null() && params["cwd"] != root {
        return Err(DENIED);
    }
    for key in ["threadId", "turnId", "lastTurnId", "expectedTurnId"] {
        if let Some(v) = params.get(key) {
            if !v.as_str().is_some_and(|s| {
                !s.is_empty()
                    && s.len() <= 256
                    && s.bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b"-_".contains(&b))
            }) {
                return Err(DENIED);
            }
        }
    }
    let only = |keys: &[&str]| {
        if params
            .as_object()
            .is_some_and(|p| p.keys().all(|k| keys.contains(&k.as_str())))
        {
            Ok(())
        } else {
            Err(DENIED)
        }
    };
    match method.as_str() {
        "initialized" | "initialize" | "mobile/capabilities" => Ok(()),
        "model/list" => only(&["cwd", "includeHidden", "cursor", "limit"]),
        "thread/list" => {
            only(&[
                "cwd",
                "limit",
                "cursor",
                "sortKey",
                "sortDirection",
                "archived",
                "searchTerm",
                "modelProviders",
                "sourceKinds",
            ])?;
            params["cwd"] = json!(root);
            Ok(())
        }
        "thread/read" => only(&["threadId", "includeTurns"]),
        "thread/turns/list" => only(&["threadId", "cursor", "limit", "itemsView", "sortDirection"]),
        "mobile/files/list"
        | "mobile/files/read"
        | "mobile/files/search"
        | "mobile/git/status"
        | "mobile/git/diff"
        | "mobile/git/history"
        | "mobile/git/refs" => Ok(()),
        "thread/start" | "thread/resume" | "thread/fork" if write => {
            only(&[
                "threadId",
                "cwd",
                "model",
                "excludeTurns",
                "lastTurnId",
                "ephemeral",
            ])?;
            params["cwd"] = json!(root);
            params["sandbox"] = json!("workspace-write");
            params["approvalPolicy"] = json!("untrusted");
            Ok(())
        }
        "turn/start" | "turn/steer" if write => {
            only(&[
                "threadId",
                "input",
                "expectedTurnId",
                "model",
                "effort",
                "cwd",
            ])?;
            for part in params["input"].as_array().ok_or(DENIED)? {
                match part["type"].as_str() {
                    Some("text") => {}
                    Some("image")
                        if part["url"].as_str().is_some_and(|s| {
                            s.starts_with("data:image/") && s.contains(";base64,")
                        }) => {}
                    _ => return Err(DENIED),
                }
            }
            if method == "turn/start" {
                params["cwd"] = json!(root);
                params["approvalPolicy"] = json!("untrusted");
            }
            Ok(())
        }
        "mobile/attachments/begin" if write => only(&["name", "size", "sha256"]),
        "mobile/attachments/chunk" if write => only(&["id", "offset", "data"]),
        "mobile/attachments/finish" | "mobile/attachments/cancel" if write => only(&["id"]),
        "turn/interrupt" if write => only(&["threadId", "turnId"]),
        "thread/archive" | "thread/unarchive" | "thread/compact/start" if write => {
            only(&["threadId"])
        }
        "thread/name/set" if write => only(&["threadId", "name"]),
        "thread/delete" if manage => only(&["threadId"]),
        "mcpServerStatus/list" if manage => only(&["cursor", "limit", "detail"]),
        m if manage
            && [
                "mobile/config/",
                "mobile/providers/",
                "mobile/skills/",
                "mobile/git/",
            ]
            .iter()
            .any(|prefix| m.starts_with(prefix)) =>
        {
            Ok(())
        }
        _ => Err(DENIED),
    }
}

pub(super) fn capabilities(frame: &mut Value, context: &Value, root: &str) {
    if context["group"] != "maintainer" && frame["result"]["writable"].is_boolean() {
        frame["result"]["writable"] = json!(false);
    }
    if frame["result"]["protocolVersion"] != 1 || !frame["result"]["chatAdapter"].is_boolean() {
        return;
    }
    let result = &mut frame["result"];
    result["accounts"] = json!(true);
    for key in ["role", "group", "username", "accountId"] {
        result[key] = context[key].clone();
    }
    result["workspaceRoot"] = json!(root);
    result["devices"] = json!(false);
    if !matches!(context["group"].as_str(), Some("developer" | "maintainer")) {
        result["attachments"] = json!(false);
    }
    if context["group"] != "maintainer" {
        for key in ["gitWrite", "settings", "settingsWrite", "providerModels"] {
            result[key] = json!(false);
        }
    }
}

#[cfg(test)]
mod attachment_policy_tests {
    use super::*;
    #[test]
    fn attachment_methods_require_workspace_writers_and_server_generated_destinations() {
        let mut response =
            json!({"result":{"protocolVersion":1,"chatAdapter":false,"attachments":true}});
        capabilities(&mut response, &json!({"group":"viewer"}), "/workspace");
        assert_eq!(response["result"]["attachments"], false);
        for op in ["begin", "chunk", "finish", "cancel"] {
            let mut frame = json!({"method":format!("mobile/attachments/{op}"),"params":{}});
            assert!(authorize("viewer", "/workspace", &mut frame).is_err());
            assert!(authorize("developer", "/workspace", &mut frame).is_ok());
            frame["params"]["path"] = json!("to-write");
            assert!(authorize("maintainer", "/workspace", &mut frame).is_err());
        }
    }
}
