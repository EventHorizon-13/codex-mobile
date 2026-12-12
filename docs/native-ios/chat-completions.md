# Chat Completions adapter / Chat Completions 适配

This is an opt-in host feature, not a replacement agent. If `CODEX_MOBILE_CHAT_CONFIG` is unset, Codex runs unchanged and no model listener opens. Prefer the native Responses route wherever available.

本功能仅用于只提供 Chat Completions 的供应商。不设置 `CODEX_MOBILE_CHAT_CONFIG` 时，不启用模型监听端口，也不改变原有 Codex 的模型选择。支持 Responses 时优先使用原生路径。

## Host setup / 主机配置

Use a separate unprivileged OS account and a private, administrator-controlled directory outside the project. Create a JSON file with mode 0600 owned by that service user. Never commit this file. The default model is the first entry; other entries allow turn-by-turn selection under this same provider. The endpoint is the **full** operator-selected HTTPS URL. No URL, headers or API key are accepted from individual model requests. This does not provide per-user execution isolation; only run for one trusted identity per OS security boundary.

使用专用的非 root 服务账号。在项目外可信目录内创建该账号所有、权限 0600 的 JSON 文件；不要把它提交到仓库。首项模型作为默认值，其他项用于同一供应商内切换。端点必须是管理员选定的完整 HTTPS 地址。请求无法覆盖端点、请求头或密钥。每个独立的操作系统安全边界只服务一个可信身份。

```json
{
  "endpoint": "https://example.invalid/v1/chat/completions",
  "models": ["replace-with-your-model-id"],
  "api_key": "REPLACE_LOCALLY",
  "headers": {"X-Project": "optional"}
}
```

```sh
CODEX_MOBILE_CHAT_CONFIG=/private/path/chat.json ./target/release/codex-mobile-server /private/path/bridge.token 4501
```

Restart only when idle after changing this file. To revert, unset the variable, restart and start a fresh thread using the intended provider. Do not overwrite existing session files. Do not give untrusted projects or tools access to this OS account or credential directory. API keys are not passed to the Codex process in argv or environment. The local, ephemeral bearer passed via an environment variable can **spend model credits**. Restrict tool environments and project permissions accordingly. No redirects, proxy inheritance or automatic request retries. No access logs or upstream error bodies. Only use endpoints authorized to receive the conversation, tool descriptions and selected inputs.

修改后待任务空闲再重启。回退时移除环境变量并重启，用所需供应商新建会话，勿改写旧会话记录。不要让不可信项目或工具访问该服务账号或凭据目录。不会通过参数或环境变量将厂商 API Key 传给 Codex；本机临时令牌仍然能消耗模型额度，须限制工具环境和项目权限。无重定向、代理继承、自动重试及上游错误体回传。只选择有权接收会话、工具说明和输入内容的端点。

## Wire limits / 兼容边界

- Local-only, authenticated `POST /v1/responses`, streamed requests only, two simultaneous conversions, 2 MiB request, 512 KiB SSE event, 16 MiB wire stream and 2 MiB accumulated output. A bounded channel propagates downstream backpressure. Slow or disconnected consumers release the upstream connection.
- Converts text, embedded image inputs, function and custom tool histories and outputs, parallel tool calls, selected text/JSON formats and reasoning effort. No reasoning is fabricated. The provider must accept streamed chat requests with usage enabled; missing usage stays absent. Tool deltas are buffered until all tool IDs, names, arguments, finish reason and terminal marker are validated. No completed tool event is emitted for a truncated or filtered tool.
- The adapter disables Codex built-in web search for this provider. Codex’s optional encrypted reasoning output request is accepted without inventing replay data. Explicit rejection of unsupported built-in tools, unknown history, stored responses, external image URLs, unsupported reasoning modes and missing terminal markers. Chat cannot reproduce every Codex capability: remote compaction, web search, encrypted reasoning history and cross-provider resume are **not** implied. No provider, including OpenCode Go, has been certified against a real account by these mock checks.
- 本机鉴权接口只接收流式请求；支持文本、内嵌图片、工具历史、并行调用、部分结构化输出与推理强度。所有工具在结束标志和参数校验完成后才可执行。截断、未知工具、缺少工具结果或非法参数不会标记为成功。不臆造推理或用量。远程压缩、联网搜索、加密推理历史、跨供应商恢复等不等价；模拟测试不代表真实供应商（包括 OpenCode Go）已通过。
