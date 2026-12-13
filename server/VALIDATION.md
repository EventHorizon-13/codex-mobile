# Bridge validation / 服务端验证记录

2026-12-12 · Linux x86_64 · Rust 1.100.1 · Bridge 0.1.0 · mobile protocol 1 · server source `f00622d`.

## Reproduction / 复现

From server/ with stable Rust, Git, Python 3.11+ and websockets 16.0. The two scripts create disposable local test data and use a fake Codex executable. They require no real credentials, external model calls, repository uploads or user projects.

```sh
cargo test --locked --workspace
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo build --locked --release --workspace
python3 bridge/tests/installer_smoke.py target/release/codex-mobile-server
CM_MEASURE=1 python3 bridge/tests/bridge_smoke.py target/release/codex-mobile-server
```

| Check | Actual evidence / 实际结果 |
|---|---|
| Rust | 23 tests passed; clippy with warnings denied passed; optimized binary built on Linux x86_64. No line/branch coverage percentage measured. |
| Native entry point | Real loopback WebSocket + actual Bridge + synthetic stdio child: handshake gate; issue/list restrictions/revoke; reject revoked reconnect; preserve a waiting approval across disconnect; reject it after reconnect; recycle only after completion. |
| File/Git | Disposable project: file listing, denied out-of-scope read, actual git status and denied mutation over WebSocket. Separate Rust tests cover bounded reads, search, revision checks, stage/unstage/discard by hunk. No live remote updates. |
| Settings | Temporary home: write two model settings, restore earlier version, install/remove a fixture Skill over WebSocket. Tests cover symlink refusal, stale revision, secret retention without disclosure on MCP toggle and provider allowlist. |
| Models | Local HTTP fixture: fragmented UTF-8, usage after finish, interleaved tool arguments, truncated/invalid responses, fixed model list, no redirects and sanitized upstream errors. The local CLI reported 0.172.0-alpha.2 and accepted provider options via isolated --print-startup-config; this is not a real App Server session. No paid model, real credential or OpenCode Go integration was exercised. |
| Installation | Disposable prefix: incorrect digest rejected, explicit confirmation required, live release binary lock enforced, config snapshot made and binary rollback leaves modified configuration untouched. Same binary reused as both artifacts, not a version migration. |

## Memory samples / 内存采样

Linux /proc/<pid>/status VmRSS, KiB. Optimized Bridge, one synthetic device at a time, Chat adapter enabled but no concurrent conversion, idle timeout shortened to one second. One fake turn, waiting for one approval, no queued tasks. Child is a Python fixture. Snapshot sums can double-count shared pages.

| Stage | Bridge | Bridge plus mock child |
|---|---:|---:|
| Startup | 4,284 | 4,284 |
| Detached, waiting for approval | 5,084 | 21,084 |
| After idle exit | 5,252 | 5,252 |

These are spot samples, **not** peaks or proof of the required real-workload budgets. Linux ARM64, macOS, OCI builds, iOS/WSS on device, actual provider calls, shared-host isolation, sustained CPU/peak memory, five-session load and 24-hour soak were not validated. CI definitions are not CI results. No production authorization, signed release, image push or deployment is implied.

以上仅为模拟任务的离散采样，不是峰值、真实模型压力测试或五会话验收。没有在 ARM64、macOS、容器、iOS 真机、真实供应商上验证，不代表正式交付。当前只允许一个可信身份，未开放多用户共享执行。缺少真实的长时间负载和覆盖率数据。

## Owner-only / 单人所有者验证

The product build no longer contains the multi-user broker or workers. `bridge_smoke.py` exercises the WebSocket entry point using a temporary owner credential and a mock Codex child. It verifies wrong/legacy/revoked keys fail, newly confirmed owner-device access matches the owner key, active device self-revocation is refused, and disabled writes remain disabled. The owner-only CI job verifies the three retired launch options fail closed.
