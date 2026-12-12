use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap, HashSet};

pub const FRAME_LIMIT: usize = 1024 * 1024;
const LIMIT: usize = 32;
const APPROVAL_LIMIT: usize = 4 * 1024 * 1024;

#[derive(Debug, PartialEq)]
pub enum Action {
    Up(Value),
    Down(Value),
    Local(Value),
}

struct Request {
    client: u64,
    id: Value,
    init: bool,
    starts_turn: bool,
}

#[derive(Default)]
pub struct Router {
    client: Option<u64>,
    initialized: bool,
    ready: bool,
    init_result: Option<Value>,
    capabilities: Option<Value>,
    pending: HashMap<String, Request>,
    approvals: BTreeMap<String, (usize, Value)>,
    approval_bytes: usize,
    counter: u64,
    initializing: bool,
    active_turns: HashSet<String>,
    uncertain: bool,
}

fn key(id: &Value) -> Option<String> {
    if id.is_string() || id.as_i64().is_some() {
        Some(id.to_string())
    } else {
        None
    }
}

fn error(id: Value, message: &str) -> Value {
    json!({"id":id,"error":{"code":-32000,"message":message}})
}

impl Router {
    pub fn can_evict(&self) -> bool {
        self.client.is_none()
            && self.pending.is_empty()
            && self.approvals.is_empty()
            && !self.initializing
            && !self.uncertain
            && self.active_turns.is_empty()
    }

    fn track_turn(&mut self, turn: &Value, active: bool) {
        if let Some(id) = turn["id"]
            .as_str()
            .filter(|s| !s.is_empty() && s.len() <= 256)
        {
            if !active {
                self.active_turns.remove(id);
            } else if self.active_turns.len() < 128 {
                self.active_turns.insert(id.to_owned());
            } else {
                self.uncertain = true;
            }
        } else {
            self.uncertain = true;
        }
    }

    pub fn attach(&mut self, client: u64) {
        self.client = Some(client);
        self.initialized = false;
        self.ready = false;
    }

    pub fn detach(&mut self, client: u64) {
        if self.client == Some(client) {
            self.client = None;
            self.initialized = false;
            self.ready = false;
        }
    }

    pub fn handle_client(&mut self, client: u64, frame: Value) -> Vec<Action> {
        if self.client != Some(client) || !frame.is_object() {
            return vec![];
        }
        let id = frame.get("id").cloned().filter(|id| key(id).is_some());
        let method = frame.get("method").and_then(Value::as_str);
        if method == Some("initialize") {
            let Some(id) = id else {
                return vec![];
            };
            if self.initialized || self.initializing {
                return vec![Action::Down(error(
                    id,
                    "Already initialized or initializing",
                ))];
            }
            let caps = frame
                .pointer("/params/capabilities")
                .cloned()
                .unwrap_or(Value::Null);
            if let Some(result) = &self.init_result {
                if self.capabilities.as_ref() != Some(&caps) {
                    return vec![Action::Down(error(
                        id,
                        "Capabilities changed; restart only when idle",
                    ))];
                }
                self.initialized = true;
                return vec![Action::Down(json!({"id":id,"result":result}))];
            }
            self.capabilities = Some(caps);
            self.initializing = true;
            return self.forward(client, id, frame, true);
        }
        if method == Some("initialized") {
            if !self.initialized || self.ready {
                return vec![];
            }
            self.ready = true;
            return self
                .approvals
                .values()
                .map(|(_, value)| Action::Down(value.clone()))
                .collect();
        }
        if !self.ready {
            return id
                .map(|id| vec![Action::Down(error(id, "Initialize first"))])
                .unwrap_or_default();
        }
        if method.is_some() {
            if let Some(id) = id {
                if self.pending.len() >= LIMIT
                    || self
                        .pending
                        .values()
                        .any(|p| p.client == client && p.id == id)
                {
                    return vec![Action::Down(error(id, "Request capacity or duplicate ID"))];
                }
                return self.forward(client, id, frame, false);
            }
            if frame.get("id").is_none() && !method.is_some_and(|m| m.starts_with("mobile/")) {
                return vec![Action::Up(frame)];
            }
        } else if let Some(id) = id {
            if frame.get("result").is_some() == frame.get("error").is_some() {
                return vec![];
            }
            if let Some((bytes, _)) = key(&id).and_then(|k| self.approvals.remove(&k)) {
                self.approval_bytes -= bytes;
                return vec![Action::Up(frame)];
            }
        }
        vec![]
    }

    fn forward(&mut self, client: u64, id: Value, mut frame: Value, init: bool) -> Vec<Action> {
        self.counter += 1;
        let upstream = format!("bridge-{}", self.counter);
        frame["id"] = json!(upstream);
        let starts_turn = frame["method"] == "turn/start";
        let local = frame["method"]
            .as_str()
            .is_some_and(|m| m.starts_with("mobile/"));
        self.pending.insert(
            upstream,
            Request {
                client,
                id,
                init,
                starts_turn,
            },
        );
        if local {
            vec![Action::Local(frame)]
        } else {
            vec![Action::Up(frame)]
        }
    }

    pub fn handle_server(&mut self, mut frame: Value) -> Vec<Action> {
        if !frame.is_object() {
            return vec![];
        }
        let id = frame.get("id").cloned().filter(|id| key(id).is_some());
        if let Some(method) = frame.get("method").and_then(Value::as_str) {
            match method {
                "turn/started" => self.track_turn(&frame["params"]["turn"], true),
                "turn/completed" => self.track_turn(&frame["params"]["turn"], false),
                _ => {}
            }
            if let Some(id) = id {
                let k = key(&id).expect("validated");
                let bytes = frame.to_string().len();
                if self.approvals.contains_key(&k) {
                    return vec![];
                }
                if self.approvals.len() >= LIMIT || self.approval_bytes + bytes > APPROVAL_LIMIT {
                    return vec![Action::Up(error(
                        id,
                        "Pending server request capacity exceeded; not approved",
                    ))];
                }
                self.approval_bytes += bytes;
                self.approvals.insert(k, (bytes, frame.clone()));
            } else if method == "serverRequest/resolved" {
                if let Some(k) = frame.pointer("/params/requestId").and_then(key) {
                    if let Some((bytes, _)) = self.approvals.remove(&k) {
                        self.approval_bytes -= bytes;
                    }
                }
            }
            if self.ready && self.client.is_some() {
                return vec![Action::Down(frame)];
            }
            return vec![];
        }
        let Some(id) = id.and_then(|v| v.as_str().map(str::to_owned)) else {
            return vec![];
        };
        let Some(request) = self.pending.remove(&id) else {
            return vec![];
        };
        let mut actions = vec![];
        if request.starts_turn && frame.get("error").is_none() {
            let turn = &frame["result"]["turn"];
            if turn["status"] == "inProgress" {
                self.track_turn(turn, true);
            } else if !matches!(
                turn["status"].as_str(),
                Some("completed" | "failed" | "interrupted")
            ) {
                self.uncertain = true;
            }
        }
        if request.init {
            self.initializing = false;
            if let Some(result) = frame.get("result").filter(|_| frame.get("error").is_none()) {
                self.init_result = Some(result.clone());
                if self.client == Some(request.client) {
                    self.initialized = true;
                }
                actions.push(Action::Up(json!({"method":"initialized","params":{}})));
            }
        }
        frame["id"] = request.id;
        if self.client == Some(request.client) {
            actions.push(Action::Down(frame));
        }
        actions
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reconnect_restores_approval_not_mutation_and_rejects_stale_response() {
        let mut r = Router::default();
        r.attach(1);
        assert!(
            matches!(&r.handle_client(1,json!({"id":1,"method":"turn/start"}))[0], Action::Down(v) if v["error"].is_object())
        );
        let first = r.handle_client(1, json!({"id":1,"method":"initialize"}));
        let Action::Up(init) = &first[0] else {
            panic!("initialize")
        };
        let result = r.handle_server(json!({"id":init["id"],"result":{"userAgent":"mock"}}));
        assert_eq!(
            result[1],
            Action::Down(json!({"id":1,"result":{"userAgent":"mock"}}))
        );
        r.handle_client(1, json!({"method":"initialized"}));
        let approval = json!({"id":7,"method":"item/commandExecution/requestApproval"});
        r.handle_server(approval.clone());
        let call = r.handle_client(1, json!({"id":"call","method":"turn/start"}));
        let Action::Up(call) = &call[0] else {
            panic!("call")
        };
        r.detach(1);
        r.attach(2);
        assert_eq!(
            r.handle_client(2, json!({"id":2,"method":"initialize"})),
            vec![Action::Down(json!({"id":2,"result":{"userAgent":"mock"}}))]
        );
        assert_eq!(
            r.handle_client(2, json!({"method":"initialized"})),
            vec![Action::Down(approval)]
        );
        assert!(r
            .handle_server(json!({"id":call["id"],"result":{}}))
            .is_empty());
        let reply = json!({"id":7,"result":{"decision":"decline"}});
        assert!(r.handle_client(1, reply.clone()).is_empty());
        assert_eq!(
            r.handle_client(2, reply.clone()),
            vec![Action::Up(reply.clone())]
        );
        assert!(r.handle_client(2, reply).is_empty());
    }

    #[test]
    fn safe_idle_requires_complete_turn_and_resolution() {
        let mut r = Router::default();
        assert!(r.can_evict());
        r.attach(1);
        assert!(!r.can_evict());
        r.handle_server(
            json!({"method":"turn/started","params":{"threadId":"a","turn":{"id":"turn1"}}}),
        );
        r.detach(1);
        assert!(!r.can_evict());
        r.handle_server(json!({"id":"approve","method":"item/commandExecution/requestApproval"}));
        r.handle_server(
            json!({"method":"turn/completed","params":{"threadId":"a","turn":{"id":"turn1"}}}),
        );
        assert!(!r.can_evict());
        r.handle_server(
            json!({"method":"serverRequest/resolved","params":{"requestId":"approve"}}),
        );
        assert!(r.can_evict());
    }

    #[test]
    fn local_rpc_never_reaches_child_or_bypasses_handshake() {
        let mut r = Router::default();
        r.attach(1);
        let frame = json!({"method":"mobile/capabilities","id":4});
        assert!(
            matches!(&r.handle_client(1,frame.clone())[0],Action::Down(v) if v["error"].is_object())
        );
        r.initialized = true;
        r.handle_client(1, json!({"method":"initialized"}));
        let actions = r.handle_client(1, frame);
        let Action::Local(local) = &actions[0] else {
            panic!("leaked local extension to app-server");
        };
        r.detach(1);
        assert!(!r.can_evict());
        assert!(r
            .handle_server(json!({"id":local["id"],"result":{}}))
            .is_empty());
        assert!(r.can_evict());
    }
}
