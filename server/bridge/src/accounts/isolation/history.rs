//! Extra scoping for an account's private Codex history. The Unix identity,
//! dedicated CODEX_HOME and single project binding remain mandatory. Only the
//! worker's app-server can attest to a thread's original cwd. Never use a
//! phone-supplied path, list membership cache, or a resume override as proof.
use serde_json::{json, Value};
use std::collections::HashMap;

pub(super) enum Route {
    Worker(Value),
    Phone(Value),
    Disconnect,
}

enum Check {
    Pass,
    List,
    Thread(Option<String>),
    Probe { request: Value, bytes: usize },
}

#[derive(Default)]
pub(super) struct History {
    pending: HashMap<String, Check>,
    queued_bytes: usize,
}

fn forbidden(id: &Value) -> Route {
    Route::Phone(json!({"id":id,"error":{"code":-32003,"message":"forbidden"}}))
}

fn matches(thread: &Value, root: &str, expected: Option<&str>) -> bool {
    thread["cwd"] == root
        && thread["id"]
            .as_str()
            .is_some_and(|id| !id.is_empty() && expected.is_none_or(|item| item == id))
}

impl History {
    // Called after policy::authorize. Keep client request IDs reserved until
    // the actual reply (not just the probe) arrives. This also prevents a
    // different in-flight request colliding with an internal metadata check.
    pub(super) fn request(&mut self, frame: Value) -> Route {
        let Some(method) = frame["method"].as_str() else {
            return Route::Worker(frame); // Router checks pending approval IDs
        };
        if method == "initialized" && frame.get("id").is_none() {
            return Route::Worker(frame);
        }
        let id = &frame["id"];
        if !(id.as_i64().is_some() || id.as_str().is_some_and(|s| s.len() <= 256)) {
            // A notification must never execute a request without correlation.
            return Route::Disconnect;
        }
        let key = id.to_string();
        if self.pending.len() >= 32 || self.pending.contains_key(&key) || method == "initialized" {
            return forbidden(id);
        }
        let thread_id = frame["params"]["threadId"].as_str();
        let check = match method {
            "thread/list" => Check::List,
            "thread/start" if thread_id.is_some() => return forbidden(id),
            "thread/start" => Check::Thread(None),
            "thread/read" if frame["params"]["includeTurns"] != true => {
                let Some(thread_id) = thread_id else {
                    return forbidden(id);
                };
                Check::Thread(Some(thread_id.to_owned()))
            }
            m if m.starts_with("thread/") || m.starts_with("turn/") => {
                let Some(thread_id) = thread_id else {
                    return forbidden(id);
                };
                let bytes = frame.to_string().len();
                if self.queued_bytes + bytes > 4 * crate::FRAME_LIMIT {
                    return forbidden(id);
                }
                let probe = json!({"id":id,"method":"thread/read",
                            "params":{"threadId":thread_id,"includeTurns":false}});
                self.queued_bytes += bytes;
                self.pending.insert(
                    key,
                    Check::Probe {
                        request: frame,
                        bytes,
                    },
                );
                return Route::Worker(probe);
            }
            _ => Check::Pass,
        };
        self.pending.insert(key, check);
        Route::Worker(frame)
    }

    pub(super) fn response(&mut self, mut frame: Value, root: &str) -> Route {
        if frame.get("method").is_some() {
            // Notifications and approvals use the server's own ID namespace.
            if let Some(thread) = frame.pointer("/params/thread") {
                if !matches(thread, root, None) {
                    return Route::Disconnect;
                }
            }
            return Route::Phone(frame);
        }
        let id = frame["id"].clone();
        let key = id.to_string();
        let Some(check) = self.pending.remove(&key) else {
            return Route::Disconnect;
        };
        match check {
            Check::Probe { request, bytes } => {
                self.queued_bytes -= bytes;
                let expected = request["params"]["threadId"].as_str();
                if frame.get("error").is_some()
                    || !matches(&frame["result"]["thread"], root, expected)
                {
                    return forbidden(&id);
                }
                let after = match request["method"].as_str() {
                    Some("thread/resume" | "thread/unarchive" | "thread/read") => {
                        Check::Thread(expected.map(String::from))
                    }
                    Some("thread/fork") => Check::Thread(None),
                    _ => Check::Pass,
                };
                self.pending.insert(key, after);
                // Only forward once. No automatic retries, no metadata cache
                // crossing a reconnect, archive change, or a different account.
                return Route::Worker(request);
            }
            Check::Thread(_) | Check::List if frame.get("error").is_some() => {
                // Errors can embed private paths; preserve the protocol code,
                // not the upstream text, supplemental data or a stray result.
                let code = frame["error"]["code"].as_i64().unwrap_or(-32003);
                return Route::Phone(
                    json!({"id":id,"error":{"code":code,"message":"history_unavailable"}}),
                );
            }
            Check::List => {
                let Some(rows) = frame["result"]["data"].as_array_mut() else {
                    return forbidden(&id);
                };
                rows.retain(|thread| matches(thread, root, None));
            }
            Check::Thread(expected) => {
                let result = &frame["result"];
                if !matches(&result["thread"], root, expected.as_deref())
                    || result.get("cwd").is_some_and(|cwd| cwd != root)
                {
                    return forbidden(&id);
                }
            }
            Check::Pass => {}
        }
        Route::Phone(frame)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use crate::accounts::policy;

    const ROOT: &str = "/srv/alice/project";
    fn call(method: &str) -> Value {
        let mut frame = json!({"method":method,"id":5,"params":{"threadId":"hello"}});
        policy::authorize("maintainer", ROOT, &mut frame).unwrap();
        frame
    }
    fn metadata(cwd: &str) -> Value {
        json!({"id":5,"result":{"thread":{"id":"hello","cwd":cwd,"preview":"private"}}})
    }
    fn rejected(route: Route) {
        assert!(matches!(route, Route::Phone(reply)
            if reply["id"] == 5 && reply["error"]["message"] == "forbidden" && reply.get("result").is_none()));
    }

    #[test]
    fn archived_listing_and_reads_hide_off_root_or_unknown_threads() {
        let mut gate = History::default();
        let mut list =
            json!({"id":5,"method":"thread/list","params":{"archived":true,"modelProviders":[]}});
        policy::authorize("viewer", ROOT, &mut list).unwrap();
        assert!(
            matches!(gate.request(list), Route::Worker(frame) if frame["params"]["cwd"] == ROOT)
        );
        let mixed = json!({"id":5,"result":{"data":[{"id":"good","cwd":ROOT},
            {"id":"unknown"},{"id":"private","cwd":"/srv/alice/project/other"}],"nextCursor":"more"}});
        assert!(matches!(gate.response(mixed, ROOT), Route::Phone(reply)
            if reply["result"] == json!({"data":[{"id":"good","cwd":ROOT}],"nextCursor":"more"})));
        for response in [
            metadata("/other"),
            json!({"id":5,"result":{"thread":{"id":"hello"}}}),
            json!({"id":5,"result":{"thread":{"id":"another","cwd":ROOT}}}),
        ] {
            assert!(matches!(
                gate.request(call("thread/read")),
                Route::Worker(_)
            ));
            rejected(gate.response(response, ROOT));
        }
        assert!(matches!(
            gate.request(call("thread/read")),
            Route::Worker(_)
        ));
        assert!(
            matches!(gate.response(metadata(ROOT),ROOT),Route::Phone(frame) if frame == metadata(ROOT))
        );
    }

    #[test]
    fn metadata_is_never_released_or_confused_with_concurrent_replies() {
        let mut gate = History::default();
        let mut full = call("thread/read");
        full["params"]["includeTurns"] = json!(true);
        assert!(matches!(gate.request(full.clone()), Route::Worker(probe)
            if probe["params"]["includeTurns"] == false));
        let mut other = call("thread/read");
        other["id"] = json!("5");
        assert!(matches!(gate.request(other), Route::Worker(_)));
        let failed = json!({"id":"5","error":{"code":-1,"message":"private","data":"private"}});
        assert!(matches!(gate.response(failed,ROOT),Route::Phone(frame)
            if frame["error"]["code"] == -1 && !frame.to_string().contains("private")));
        let approval = json!({"id":5,"method":"item/commandExecution/requestApproval","params":{"threadId":"hello"}});
        assert!(
            matches!(gate.response(approval.clone(),ROOT),Route::Phone(frame) if frame==approval)
        );
        assert!(matches!(gate.response(metadata(ROOT),ROOT),Route::Worker(frame) if frame==full));
        assert_eq!(gate.queued_bytes, 0);
        rejected(gate.response(metadata("/other"), ROOT));
        assert!(matches!(
            gate.response(metadata(ROOT), ROOT),
            Route::Disconnect
        ));
    }

    #[test]
    fn reopen_turns_and_archive_require_a_matching_metadata_probe_each_time() {
        for method in [
            "thread/resume",
            "thread/fork",
            "thread/turns/list",
            "thread/archive",
            "thread/unarchive",
            "thread/name/set",
            "thread/delete",
            "thread/compact/start",
            "turn/interrupt",
        ] {
            let mut gate = History::default();
            let request = call(method);
            assert!(matches!(gate.request(request.clone()),Route::Worker(query)
                if query == json!({"id":5,"method":"thread/read","params":{"threadId":"hello","includeTurns":false}})));
            rejected(gate.request(call("thread/read")));
            rejected(gate.response(metadata("/other"), ROOT));
            assert!(matches!(gate.request(request.clone()), Route::Worker(_)));
            rejected(gate.response(json!({"id":5,"error":{"message":"not found"}}), ROOT));
            assert!(matches!(gate.request(request.clone()), Route::Worker(_)));
            assert!(
                matches!(gate.response(metadata(ROOT),ROOT),Route::Worker(frame) if frame == request)
            );
            if method == "thread/resume" {
                rejected(gate.response(metadata("/other"), ROOT));
            }
        }
        let mut gate = History::default();
        rejected(gate.request(json!({"id":5,"method":"thread/resume","params":{"threadId":null}})));
        rejected(gate.request(json!({"id":5,"method":"thread/resume","params":{}})));
    }
}
