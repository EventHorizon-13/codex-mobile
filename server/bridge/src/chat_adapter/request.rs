//! Conservative Responses -> Chat wire conversion. Never forward unknown tools,
//! provider metadata, private reasoning or arbitrary URLs by accident.
use super::Result;
use serde_json::{json, Map, Value};
use std::collections::HashSet;

fn string<'a>(value: &'a Value, key: &str) -> Result<&'a str> {
    value
        .get(key)
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .ok_or("missing_required_string")
}

fn content(value: &Value, image_allowed: bool) -> Result<Value> {
    if value.is_string() {
        return Ok(value.clone());
    }
    let parts = value.as_array().ok_or("invalid_content")?;
    let mut text = String::new();
    let mut output = vec![];
    let mut image = false;
    for part in parts {
        match string(part, "type")? {
            "input_text" | "output_text" | "text" => {
                let s = part["text"].as_str().ok_or("invalid_text")?;
                text.push_str(s);
                output.push(json!({"type":"text","text":s}));
            }
            "input_image" if image_allowed => {
                let url = string(part, "image_url")?;
                if !url.starts_with("data:image/") || !url.contains(";base64,") {
                    return Err("only_embedded_images_supported");
                }
                let mut picture = json!({"url":url});
                if let Some(detail) = part["detail"].as_str() {
                    picture["detail"] = json!(detail);
                }
                output.push(json!({"type":"image_url","image_url":picture}));
                image = true;
            }
            _ => return Err("unsupported_content_type"),
        }
    }
    Ok(if image {
        Value::Array(output)
    } else {
        Value::String(text)
    })
}

fn history(req: &Value) -> Result<Vec<Value>> {
    let mut messages = vec![];
    if let Some(s) = req["instructions"].as_str().filter(|s| !s.is_empty()) {
        messages.push(json!({"role":"system","content":s}));
    } else if !req["instructions"].is_null() && !req["instructions"].is_string() {
        return Err("invalid_instructions");
    }
    if let Some(s) = req["input"].as_str() {
        messages.push(json!({"role":"user","content":s}));
        return Ok(messages);
    }
    let mut calls = vec![];
    let mut pending = HashSet::new();
    let mut seen = HashSet::new();
    for item in req["input"].as_array().ok_or("invalid_input")? {
        if !item["encrypted_content"].is_null() || !item["encrypted_function_args"].is_null() {
            return Err("encrypted_history_not_supported");
        }
        let kind = match item.get("type") {
            None if item["role"].is_string() => "message",
            _ => string(item, "type")?,
        };
        match kind {
            "function_call" | "custom_tool_call" => {
                if !pending.is_empty() && calls.is_empty() {
                    return Err("unresolved_prior_calls");
                }
                let id = string(item, "call_id")?;
                if !seen.insert(id) {
                    return Err("duplicate_call_id");
                }
                pending.insert(id);
                let name = string(item, "name")?;
                let args = if kind == "custom_tool_call" {
                    json!({"input":item["input"].as_str().ok_or("invalid_custom_input")?})
                        .to_string()
                } else {
                    string(item, "arguments")?.to_owned()
                };
                calls.push(
                    json!({"type":"function","id":id,"function":{"name":name,"arguments":args}}),
                );
            }
            "function_call_output" | "custom_tool_call_output" => {
                let id = string(item, "call_id")?;
                if !pending.remove(id) {
                    return Err("unknown_or_duplicate_tool_output");
                }
                if !calls.is_empty() {
                    messages.push(json!({"role":"assistant","content":null,"tool_calls":std::mem::take(&mut calls)}));
                }
                messages.push(json!({"role":"tool","tool_call_id":id,"content":content(&item["output"],false)?}));
            }
            "message" => {
                if !pending.is_empty() {
                    return Err("missing_tool_output");
                }
                let role = match string(item, "role")? {
                    "developer" | "system" => "system",
                    "assistant" => "assistant",
                    "user" => "user",
                    _ => return Err("unsupported_message_role"),
                };
                messages
                    .push(json!({"role":role,"content":content(&item["content"],role=="user")?}));
            }
            _ => return Err("unsupported_history_item"),
        }
    }
    if !pending.is_empty() {
        return Err("missing_tool_output");
    }
    if messages.is_empty() {
        return Err("empty_conversation");
    }
    Ok(messages)
}

pub(super) fn convert(req: &Value) -> Result<Value> {
    let model = string(req, "model")?;
    if req["stream"] != true {
        return Err("stream_required");
    }
    if !req["store"].is_null() && req["store"] != false {
        return Err("storage_not_supported");
    }
    for (key, value) in req.as_object().ok_or("request_must_be_an_object")? {
        if value.is_null() {
            continue;
        }
        match key.as_str() {
            "model"
            | "stream"
            | "store"
            | "input"
            | "instructions"
            | "tools"
            | "tool_choice"
            | "parallel_tool_calls"
            | "max_output_tokens"
            | "temperature"
            | "top_p"
            | "reasoning"
            | "text"
            | "service_tier"
            | "prompt_cache_key"
            | "stream_options" => {}
            // Codex requests this optional field even on a plain text turn.
            // Chat has no encrypted replay state to emit. Reject actual replay
            // input above instead of pretending to have restored that state.
            "include"
                if value.as_array().is_some_and(|fields| {
                    fields.iter().all(|f| f == "reasoning.encrypted_content")
                }) => {}
            // Local routing and telemetry metadata never leave the bridge.
            "client_metadata" | "metadata" => {}
            _ => return Err("unsupported_responses_field"),
        }
    }
    let messages = history(req)?;
    let mut out = json!({"model":model,"messages":messages,"stream":true,"stream_options":{"include_usage":true}});
    if let Some(options) = req.get("stream_options").filter(|v| !v.is_null()) {
        let values = options.as_object().ok_or("invalid_stream_options")?;
        if values
            .iter()
            .any(|(k, v)| k != "include_usage" || !v.is_boolean())
        {
            return Err("unsupported_stream_options");
        }
    }
    for (src, dst) in [
        ("temperature", "temperature"),
        ("top_p", "top_p"),
        ("max_output_tokens", "max_completion_tokens"),
        ("service_tier", "service_tier"),
        ("prompt_cache_key", "prompt_cache_key"),
    ] {
        if !req[src].is_null() {
            out[dst] = req[src].clone();
        }
    }
    if !req["reasoning"].is_null() {
        let opts = req["reasoning"].as_object().ok_or("invalid_reasoning")?;
        if opts.iter().any(|(k, v)| k != "effort" && !v.is_null()) {
            return Err("unsupported_reasoning_options");
        }
        if let Some(e) = req["reasoning"]["effort"].as_str() {
            out["reasoning_effort"] = json!(e);
        }
    }
    if !req["text"].is_null() {
        let options = req["text"].as_object().ok_or("invalid_text_options")?;
        if options.keys().any(|k| k != "format" && k != "verbosity") {
            return Err("unsupported_text_options");
        }
        if let Some(v) = req["text"]["verbosity"].as_str() {
            out["verbosity"] = json!(v);
        }
        if let Some(format) = options.get("format").filter(|v| !v.is_null()) {
            out["response_format"] = match string(format, "type")? {
                "text" | "json_object" => format.clone(),
                "json_schema" => {
                    let mut schema = format.clone();
                    schema.as_object_mut().unwrap().remove("type");
                    json!({"type":"json_schema","json_schema":schema})
                }
                _ => return Err("unsupported_output_format"),
            };
        }
    }
    let mut tools = vec![];
    let mut names = HashSet::new();
    if !req["tools"].is_null() {
        for tool in req["tools"].as_array().ok_or("invalid_tools")? {
            let kind = string(tool, "type")?;
            if !matches!(kind, "function" | "custom") {
                return Err("unsupported_tool_type");
            }
            let name = string(tool, "name")?;
            if !names.insert(name) {
                return Err("duplicate_tool_name");
            }
            let mut function = Map::new();
            function.insert("name".into(), json!(name));
            if kind == "custom" {
                let description = tool["description"].as_str().unwrap_or("");
                let format = tool
                    .get("format")
                    .map(|v| v.to_string())
                    .unwrap_or_default();
                function.insert("description".into(),json!(format!("{description}\nSupply the raw tool input as the string field input. {format}")));
                function.insert("parameters".into(),json!({"type":"object","properties":{"input":{"type":"string"}},"required":["input"],"additionalProperties":false}));
            } else {
                for k in ["description", "parameters", "strict"] {
                    if !tool[k].is_null() {
                        function.insert(k.into(), tool[k].clone());
                    }
                }
            }
            tools.push(json!({"type":"function","function":function}));
        }
    }
    if !tools.is_empty() {
        out["tools"] = Value::Array(tools);
        if !req["parallel_tool_calls"].is_null() {
            out["parallel_tool_calls"] = req["parallel_tool_calls"].clone();
        }
        if let Some(choice) = req.get("tool_choice").filter(|v| !v.is_null()) {
            out["tool_choice"] = match choice.as_str() {
                Some("auto" | "none" | "required") => choice.clone(),
                None if matches!(choice["type"].as_str(), Some("function" | "custom"))
                    && names.contains(string(choice, "name")?) =>
                {
                    json!({"type":"function","function":{"name":choice["name"]}})
                }
                _ => return Err("unsupported_tool_choice"),
            };
        }
    } else if !req["tool_choice"].is_null()
        && !matches!(req["tool_choice"].as_str(), Some("none" | "auto"))
    {
        return Err("no_tools_for_choice");
    }
    Ok(out)
}
