//! Incremental Chat Completions SSE -> Responses events. A tool is actionable
//! only after all parallel calls and the terminal marker have been validated.
use super::Result;
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap, HashSet};

const MAX_EVENT: usize = 512 * 1024;
const MAX_STREAM: usize = 16 * 1024 * 1024;
const MAX_OUTPUT: usize = 2 * 1024 * 1024;

#[derive(Default)]
struct Call {
    id: String,
    name: String,
    args: String,
}
pub(super) struct Decoder {
    identifier: String,
    model: String,
    sequence: u64,
    line: Vec<u8>,
    data: Vec<u8>,
    bytes: usize,
    text: String,
    output_bytes: usize,
    tools: HashMap<String, bool>,
    calls: BTreeMap<usize, Call>,
    used_ids: HashSet<String>,
    parallel: bool,
    required: bool,
    finish: Option<String>,
    usage: Value,
    ended: bool,
}
impl Decoder {
    pub fn new(identifier: String, req: &Value) -> Self {
        let choice = &req["tool_choice"];
        let tools = req["tools"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|tool| {
                let name = tool["name"].as_str()?;
                if choice == "none" || choice.is_object() && choice["name"] != name {
                    return None;
                }
                Some((name.to_owned(), tool["type"] == "custom"))
            })
            .collect();
        Self {
            identifier,
            model: req["model"].as_str().unwrap_or_default().to_owned(),
            tools,
            calls: BTreeMap::new(),
            used_ids: req["input"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|v| v["call_id"].as_str().map(str::to_owned))
                .collect(),
            parallel: req["parallel_tool_calls"] != false,
            required: choice == "required" || choice.is_object(),
            sequence: 0,
            line: vec![],
            data: vec![],
            bytes: 0,
            text: String::new(),
            output_bytes: 0,
            finish: None,
            usage: Value::Null,
            ended: false,
        }
    }
    pub fn ended(&self) -> bool {
        self.ended
    }
    fn event(&mut self, buf: &mut Vec<u8>, name: &str, mut fields: Value) {
        fields["type"] = json!(name);
        fields["sequence_number"] = json!(self.sequence);
        self.sequence += 1;
        buf.extend_from_slice(format!("event: {name}\ndata: {fields}\n\n").as_bytes());
    }
    fn response(&self, status: &str) -> Value {
        json!({"object":"response","id":self.identifier,"model":self.model,
               "status":status,"output":[],"error":null,"incomplete_details":null,"usage":null})
    }
    pub fn start(&mut self) -> Vec<u8> {
        let mut output = vec![];
        if self.sequence == 0 {
            self.event(
                &mut output,
                "response.created",
                json!({"response":self.response("in_progress")}),
            );
        }
        output
    }
    pub fn fail(&mut self, code: &str) -> Vec<u8> {
        let mut out = vec![];
        self.ended = true;
        let mut response = self.response("failed");
        response["error"] = json!({"type":"server_error","code":code,"message":code});
        self.event(&mut out, "response.failed", json!({"response":response}));
        out
    }
    pub fn consume(&mut self, bytes: &[u8]) -> Result<Vec<u8>> {
        let mut out = self.start();
        self.bytes += bytes.len();
        if self.bytes > MAX_STREAM {
            return Err("upstream_stream_too_large");
        }
        for b in bytes {
            if self.ended {
                break;
            }
            if *b != b'\n' {
                if self.line.len() + self.data.len() >= MAX_EVENT {
                    return Err("upstream_event_too_large");
                }
                self.line.push(*b);
                continue;
            }
            if self.line.last() == Some(&b'\r') {
                self.line.pop();
            }
            if self.line.is_empty() && !self.data.is_empty() {
                let data = std::mem::take(&mut self.data);
                if data == b"[DONE]" {
                    self.complete(&mut out)?;
                    self.ended = true;
                } else {
                    let chunk = serde_json::from_slice::<Value>(&data)
                        .map_err(|_| "invalid_upstream_json")?;
                    self.chunk(chunk, &mut out)?;
                }
            } else if let Some(data) = self.line.strip_prefix(b"data:") {
                if !self.data.is_empty() {
                    self.data.push(b'\n');
                }
                self.data
                    .extend_from_slice(data.strip_prefix(b" ").unwrap_or(data));
            }
            self.line.clear();
        }
        Ok(out)
    }

    fn chunk(&mut self, chunk: Value, out: &mut Vec<u8>) -> Result<()> {
        if !chunk["error"].is_null() {
            return Err("upstream_stream_error");
        }
        if !chunk["usage"].is_null() {
            self.usage = usage(&chunk["usage"])?;
        }
        let choices = chunk["choices"].as_array().ok_or("missing_choices")?;
        if choices.is_empty() {
            return Ok(());
        }
        if choices.len() != 1
            || (!choices[0]["index"].is_null() && choices[0]["index"] != 0)
            || self.finish.is_some()
        {
            return Err("unexpected_choice");
        }
        let choice = &choices[0];
        let delta = &choice["delta"];
        if !delta.is_object()
            || !delta["function_call"].is_null()
            || !delta["refusal"].is_null()
            || !delta["role"].is_null() && delta["role"] != "assistant"
        {
            return Err("unexpected_delta");
        }
        if !delta["content"].is_null() {
            let text = delta["content"].as_str().ok_or("invalid_content_delta")?;
            if !text.is_empty() {
                self.reserve(text.len())?;
                let id = format!("msg_{}", self.identifier);
                if self.text.is_empty() {
                    self.event(out,"response.output_item.added",json!({"output_index":0,"item":{"id":id,"type":"message","status":"in_progress","role":"assistant","content":[]}}));
                    self.event(out,"response.content_part.added",json!({"output_index":0,"item_id":id,"content_index":0,"part":{"type":"output_text","text":"","annotations":[]}}));
                }
                self.text.push_str(text);
                self.event(
                    out,
                    "response.output_text.delta",
                    json!({"output_index":0,"content_index":0,"item_id":id,"delta":text}),
                );
            }
        }
        if !delta["tool_calls"].is_null() {
            for part in delta["tool_calls"].as_array().ok_or("invalid_tool_delta")? {
                let idx = part["index"]
                    .as_u64()
                    .filter(|n| *n < 32)
                    .ok_or("invalid_tool_index")? as usize;
                if idx > 0 && !self.parallel
                    || !part["type"].is_null() && part["type"] != "function"
                {
                    return Err("invalid_tool_type");
                }
                for (piece, field) in [
                    (&part["id"], 0),
                    (&part["function"]["name"], 1),
                    (&part["function"]["arguments"], 2),
                ] {
                    if piece.is_null() {
                        continue;
                    }
                    let s = piece.as_str().ok_or("invalid_tool_delta")?;
                    self.reserve(s.len())?;
                    let call = self.calls.entry(idx).or_default();
                    match field {
                        0 => &mut call.id,
                        1 => &mut call.name,
                        _ => &mut call.args,
                    }
                    .push_str(s);
                }
            }
        }
        if !choice["finish_reason"].is_null() {
            let reason = choice["finish_reason"].as_str().ok_or("invalid_finish")?;
            if !matches!(reason, "stop" | "tool_calls" | "length" | "content_filter") {
                return Err("unsupported_finish_reason");
            }
            self.finish = Some(reason.to_owned());
        }
        Ok(())
    }
    fn reserve(&mut self, n: usize) -> Result<()> {
        self.output_bytes += n;
        if self.output_bytes > MAX_OUTPUT {
            return Err("response_too_large");
        }
        Ok(())
    }
    fn validate_calls(&mut self) -> Result<Vec<Value>> {
        let mut items = vec![];
        for (idx, call) in &self.calls {
            if *idx != items.len()
                || call.id.is_empty()
                || call.id.len() > 256
                || call.id.chars().any(char::is_control)
                || !self.used_ids.insert(call.id.clone())
            {
                return Err("invalid_tool_id");
            }
            let custom = self.tools.get(&call.name).ok_or("unknown_tool")?;
            let args: Value =
                serde_json::from_str(&call.args).map_err(|_| "invalid_tool_arguments")?;
            let object = args.as_object().ok_or("invalid_tool_arguments")?;
            let id = format!("fc_{}_{idx}", self.identifier);
            let item = if *custom {
                let s = object
                    .get("input")
                    .and_then(Value::as_str)
                    .filter(|_| object.len() == 1)
                    .ok_or("invalid_custom_input")?;
                json!({"type":"custom_tool_call","id":id,"call_id":call.id,"name":call.name,"input":s,"status":"completed"})
            } else {
                json!({"type":"function_call","id":id,"call_id":call.id,"name":call.name,"arguments":call.args,"status":"completed"})
            };
            items.push(item);
        }
        Ok(items)
    }
    fn complete(&mut self, out: &mut Vec<u8>) -> Result<()> {
        let incomplete = match self.finish.as_deref() {
            Some("stop") if self.calls.is_empty() && !self.required && !self.text.is_empty() => {
                None
            }
            Some("tool_calls") if !self.calls.is_empty() => None,
            Some("length") => Some("max_output_tokens"),
            Some("content_filter") => Some("content_filter"),
            _ => return Err("missing_or_mismatched_finish"),
        };
        let calls = if incomplete.is_some() {
            vec![]
        } else {
            self.validate_calls()?
        };
        let status = if incomplete.is_some() {
            "incomplete"
        } else {
            "completed"
        };
        let mut output = vec![];
        if !self.text.is_empty() {
            let id = format!("msg_{}", self.identifier);
            let part = json!({"type":"output_text","text":self.text,"annotations":[]});
            let item = json!({"type":"message","id":id,"role":"assistant","status":status,"content":[part]});
            self.event(
                out,
                "response.output_text.done",
                json!({"item_id":id,"output_index":0,"content_index":0,"text":self.text}),
            );
            self.event(
                out,
                "response.content_part.done",
                json!({"item_id":id,"output_index":0,"content_index":0,"part":part}),
            );
            self.event(
                out,
                "response.output_item.done",
                json!({"output_index":0,"item":item}),
            );
            output.push(item);
        }
        for item in calls {
            let index = output.len();
            let mut added = item.clone();
            added["status"] = json!("in_progress");
            let (field, name) = if item["type"] == "function_call" {
                ("arguments", "response.function_call_arguments")
            } else {
                ("input", "response.custom_tool_call_input")
            };
            added[field] = json!("");
            self.event(
                out,
                "response.output_item.added",
                json!({"output_index":index,"item":added}),
            );
            self.event(
                out,
                &format!("{name}.delta"),
                json!({"output_index":index,"item_id":item["id"],"delta":item[field]}),
            );
            self.event(
                out,
                &format!("{name}.done"),
                json!({"output_index":index,"item_id":item["id"],(field):item[field]}),
            );
            self.event(
                out,
                "response.output_item.done",
                json!({"output_index":index,"item":item}),
            );
            output.push(item);
        }
        let mut response = self.response(status);
        response["output"] = Value::Array(output);
        response["usage"] = self.usage.take();
        if let Some(reason) = incomplete {
            response["incomplete_details"] = json!({"reason":reason});
        }
        self.event(
            out,
            &format!("response.{status}"),
            json!({"response":response}),
        );
        Ok(())
    }
}

fn usage(usage: &Value) -> Result<Value> {
    let mut translated = json!({});
    for (from, to) in [
        ("prompt_tokens", "input_tokens"),
        ("completion_tokens", "output_tokens"),
        ("total_tokens", "total_tokens"),
    ] {
        let count = usage[from]
            .as_i64()
            .filter(|n| *n >= 0)
            .ok_or("invalid_usage")?;
        translated[to] = json!(count);
    }
    for (from, to, field) in [
        (
            "prompt_tokens_details",
            "input_tokens_details",
            "cached_tokens",
        ),
        (
            "completion_tokens_details",
            "output_tokens_details",
            "reasoning_tokens",
        ),
    ] {
        if let Some(count) = usage[from][field].as_i64().filter(|n| *n >= 0) {
            translated[to] = json!({(field):count});
        }
    }
    Ok(translated)
}
