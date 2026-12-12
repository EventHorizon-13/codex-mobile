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

## Linux account mode / Linux 账户网关增量验证

The gateway is a separate opt-in execution mode, not an upgrade of legacy bearer sessions. [Protocol, host requirements and limits](ACCOUNTS.md). The legacy RSS table above is not an account mode measurement.

- In-memory SQLite: distinct accounts, immutable account IDs, same UID refusal, per-account device visibility/revocation, non-admin denial, role restrictions, transactional invalidation on suspension, permission change or password rotation.
- Local HTTP: real login, metadata, forbidden administration, device logout and invalidated credential rejection through loopback using only synthetic accounts. Separate password-work throttle.
- Kernel boundary: real Unix socket pair rejects same UID and wrong UID. The release executable refuses to start the account broker, provisioner and tenant when run in this single-UID namespace. No weaker shared executor is used as fallback.
- **Not verified**: positive two-worker OS execution, UID-separated Codex app servers or simultaneous real users. The current namespace maps only one Linux UID and cannot host the required broker and two distinct worker UIDs. No account or service was created on a real host. Rerun the deployment acceptance checks in ACCOUNTS.md on a dedicated Linux host before any multi-user rollout.

以上验证不替代 Linux 网关与两个独立 Unix 服务用户的真实联调。当前环境单一 UID 映射，生产入口按设计拒绝启用此模式；未通过绕过鉴权或降级权限边界模拟成功。
