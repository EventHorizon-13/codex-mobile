use super::*;
use serde_json::json;

#[test]
fn converts_parallel_tool_history_with_original_ids() {
    let request = json!({
        "model": "fixture", "stream": true, "store":false,
        "instructions":"stay concise",
        "input":[
            {"type":"message", "role":"user","content":[{"type":"input_text","text":"check"}]},
            {"type":"function_call","name":"read","call_id":"call_A","arguments":"{}"},
            {"type":"function_call","name":"list","call_id":"call_B","arguments":"{}"},
            {"type":"function_call_output","call_id":"call_B","output":"b"},
            {"type":"function_call_output","call_id":"call_A","output":"a"}
        ],
        "tools":[{"type":"function","name":"read","parameters":{"type":"object"}}]
    });
    let chat = request::convert(&request).unwrap();
    assert_eq!(chat["messages"][2]["tool_calls"][1]["id"], "call_B");
    assert_eq!(chat["messages"][3]["tool_call_id"], "call_B");
    assert_eq!(chat["messages"][4]["tool_call_id"], "call_A");
    assert_eq!(chat["tools"][0]["function"]["name"], "read");
    assert_eq!(chat["messages"][0]["role"], "system");
}

#[test]
fn invalid_and_unsupported_history_fails_closed() {
    for input in [
        json!([{"type":"function_call_output","call_id":"missing","output":"broken"}]),
        json!([{"type":"function_call","call_id":"missing","name":"read","arguments":"{}"}]),
        json!([{"type":"unrecognized"}]),
    ] {
        assert!(
            request::convert(&json!({"model":"fixture", "input":input, "stream":true})).is_err()
        );
    }
    for extra in [
        json!({"previous_response_id":"r"}),
        json!({"store":true}),
        json!({"tools":[{"type":"web_search"}]}),
    ] {
        let mut req = json!({"model":"fixture", "input":"test","stream":true});
        req.as_object_mut()
            .unwrap()
            .extend(extra.as_object().unwrap().clone());
        assert!(request::convert(&req).is_err());
    }
}

fn decoder() -> stream::Decoder {
    stream::Decoder::new(
        "fixture_id".into(),
        &json!({"model":"fixture","tools":[{"name":"read", "type":"function"},{"name":"edit","type":"custom"}]}),
    )
}
fn events(chunks: &[&[u8]]) -> Vec<Value> {
    let mut stream = decoder();
    let mut bytes = vec![];
    for piece in chunks {
        bytes.extend(stream.consume(piece).unwrap());
    }
    assert!(stream.ended());
    String::from_utf8(bytes)
        .unwrap()
        .lines()
        .filter_map(|l| l.strip_prefix("data: "))
        .map(|l| serde_json::from_str(l).unwrap())
        .collect()
}

#[test]
fn split_utf8_and_usage_arriving_after_finish() {
    let input=concat!(": keepalive\r\n\r\n",
        "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\",\"content\":\"你好\"},\"finish_reason\":null}]}\r\n\r\n",
        "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n",
        "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":6,\"completion_tokens\":2,\"total_tokens\":8}}\n\n",
        "data: [DONE]\n\n").as_bytes();
    let output = events(&input.chunks(1).collect::<Vec<_>>());
    assert_eq!(output[0]["type"], "response.created");
    assert_eq!(output[3]["delta"], "你好");
    assert_eq!(
        output.last().unwrap()["response"]["usage"]["input_tokens"],
        6
    );
    assert_eq!(
        output.last().unwrap()["response"]["output"][0]["content"][0]["text"],
        "你好"
    );
    for (index, event) in output.iter().enumerate() {
        assert_eq!(event["sequence_number"], index);
    }
}

#[test]
fn buffers_interleaved_tool_calls_until_valid_terminal() {
    let data = concat!(
        r#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"abc","function":{"name":"re","arguments":"{\"file\":"}},{"index":1,"id":"def","function":{"name":"edit","arguments":"{\"input\":"}}]}}]}"#,
        "\n\n",
        r#"data: {"choices":[{"delta":{"tool_calls":[{"index":1,"function":{"arguments":"\"arg\"}"}},{"index":0,"function":{"name":"ad","arguments":"\"a\"}"}}]},"finish_reason":"tool_calls"}]}"#,
        "\n\n"
    );
    let mut stream = decoder();
    let interim = stream.consume(data.as_bytes()).unwrap();
    assert!(!String::from_utf8(interim)
        .unwrap()
        .contains("output_item.done"));
    assert!(!stream.ended());
    let output = events(&[data.as_bytes(), b"data: [DONE]\n\n"]);
    let result = &output.last().unwrap()["response"]["output"];
    assert_eq!(result[0]["name"], "read");
    assert_eq!(result[0]["call_id"], "abc");
    assert_eq!(result[0]["arguments"], r#"{"file":"a"}"#);
    assert_eq!(result[1]["type"], "custom_tool_call");
    assert_eq!(result[1]["input"], "arg");
}

#[test]
fn never_execute_incomplete_or_invalid_calls() {
    for chunk in [
        r#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"abc","function":{"name":"read","arguments":"{"}}]},"finish_reason":"tool_calls"}]}"#,
        r#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"abc","function":{"name":"unknown","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"#,
        r#"{"choices":[{"delta":{"content":"cut short"}}]}"#,
        r#"{"error":{"message":"sensitive"}}"#,
        r#"invalid-json"#,
    ] {
        let mut stream = decoder();
        assert!(stream
            .consume(format!("data: {chunk}\n\ndata: [DONE]\n\n").as_bytes())
            .is_err());
    }
    let mut stream = decoder();
    let failure = String::from_utf8(stream.fail("unexpected_eof")).unwrap();
    assert!(failure.contains("response.failed"));
    assert!(!failure.contains("response.completed"));
}

fn config() -> Value {
    json!({"endpoint":"https://example.invalid/v1/chat/completions","models":["fixture"],"api_key":"dummy-provider-token","headers":{"X-Project":"a"}})
}
#[test]
fn rejects_insecure_or_ambiguous_configs() {
    for field in [
        json!({"endpoint":"http://localhost/"}),
        json!({"endpoint":"https://user:pass@example.invalid/"}),
        json!({"endpoint":"https://example.invalid/?key=test"}),
        json!({"models":["ok","ok"]}),
        json!({"models":["bad\""]}),
        json!({"headers":{"authorization":"bad"}}),
        json!({"headers":{"host":"bad"}}),
        json!({"headers":{"X-Project":"a\r\ntest: wrong"}}),
    ] {
        let mut c = config();
        c.as_object_mut()
            .unwrap()
            .extend(field.as_object().unwrap().clone());
        assert!(Provider::parse(c).is_err());
    }
}
#[tokio::test]
async fn endpoint_only_sends_authorized_conversions_and_sanitizes_failures() {
    async fn mock(req: Request) -> Response {
        assert_eq!(
            req.headers()["authorization"],
            "Bearer dummy-provider-token"
        );
        assert_eq!(req.headers()["x-project"], "a");
        let bytes = to_bytes(req.into_body(), 8192).await.unwrap();
        let chat: Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(chat["model"], "fixture");
        assert!(chat["client_metadata"].is_null());
        let text = match chat["messages"][0]["content"].as_str().unwrap() {
            "ok" => concat!(
                r#"data: {"choices":[{"delta":{"content":"text"},"finish_reason":"stop"}]}"#,
                "\n\ndata: [DONE]\n\n"
            ),
            "eof" => concat!(
                r#"data: {"choices":[{"delta":{"content":"unfinished"}}]}"#,
                "\n\n"
            ),
            "bad" => concat!(r#"data: {"error":{"message":"sensitive"}}"#, "\n\n"),
            _ => return (StatusCode::UNAUTHORIZED, "sensitive").into_response(),
        };
        (
            [(header::CONTENT_TYPE, "text/event-stream; charset=utf-8")],
            text,
        )
            .into_response()
    }
    let upstream = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let mut provider = Provider::parse(config()).unwrap();
    provider.url = Url::parse(&format!("http://{}/mock", upstream.local_addr().unwrap())).unwrap();
    tokio::spawn(async move {
        axum::serve(upstream, Router::new().route("/mock", post(mock)))
            .await
            .unwrap();
    });
    let adapter = Adapter::start(provider).await.unwrap();
    let client = Client::builder().no_proxy().build().unwrap();
    let local = format!("http://127.0.0.1:{}/v1/responses", adapter.port);
    let post = |model: &str, text: &str| {
        client.post(&local).json(&json!({"stream":true,"input":text,"model":model,"client_metadata":{"private":"secret"}}))
    };
    assert_eq!(
        post("fixture", "ok").send().await.unwrap().status(),
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        post("fixture", "ok")
            .bearer_auth(&adapter.secret)
            .header("origin", "null")
            .send()
            .await
            .unwrap()
            .status(),
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        post("other", "ok")
            .bearer_auth(&adapter.secret)
            .send()
            .await
            .unwrap()
            .status(),
        StatusCode::BAD_REQUEST
    );
    for (input, expect) in [
        ("ok", "response.completed"),
        ("eof", "unexpected_eof"),
        ("bad", "upstream_stream_error"),
        ("auth", "upstream_rejected_request"),
    ] {
        let text = post("fixture", input)
            .bearer_auth(&adapter.secret)
            .send()
            .await
            .unwrap()
            .text()
            .await
            .unwrap();
        assert!(text.contains(expect), "{text}");
        assert!(!text.contains("sensitive"));
        assert!(!text.contains("dummy-provider-token"));
        assert_eq!(text.contains("response.completed"), input == "ok");
    }
}

#[test]
fn codex_optional_encrypted_include_does_not_request_or_forward_private_reasoning() {
    let mut request = json!({"stream":true,"store":false,"model":"fixture","tool_choice":"auto","tools":[],"reasoning":{},"parallel_tool_calls":false,"input":[{"type":"message","role":"developer","content":[{"type":"input_text","text":"system"}]},{"type":"message","role":"user","content":[{"type":"input_text","text":"hello"}]}],"include":["reasoning.encrypted_content"]});
    let chat = request::convert(&request).unwrap();
    assert_eq!(chat["messages"][0]["role"], "system");
    assert!(chat.get("include").is_none());
    request["include"] = json!(["web_search_call.action.sources"]);
    assert!(request::convert(&request).is_err());
    request["include"] = json!([]);
    request["input"][0]["encrypted_content"] = json!("example");
    assert!(request::convert(&request).is_err());
}
