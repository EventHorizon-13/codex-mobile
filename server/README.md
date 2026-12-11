# Codex Mobile Rust Bridge (development)

Single trusted owner only. Anyone holding the credential has access to all capabilities of the configured Codex execution identity. This is not a multi-user sandbox or a production authorization boundary.

Install and configure Codex under an unprivileged dedicated OS user. Verify the installed CLI version. Build using stable Rust:

```sh
cd server
cargo build --release
umask 077
openssl rand -hex 32 > bridge.token
./target/release/codex-mobile-server bridge.token 4501
```

Keep the token in a private directory. The service refuses root, checks token-file ownership and permissions, and binds exclusively to 127.0.0.1. Codex starts on the first authenticated connection using stdio. An optional third argument sets the Codex executable. No client can change it.

Terminate TLS at a trusted local reverse proxy; forward /codex and Authorization to 127.0.0.1:4501. Do not expose the cleartext listener or log credentials. In iOS use wss://your-host/codex and the bearer token.

One simultaneous connection. The upstream process persists when a phone disconnects. The Bridge caches initialization, rewrites client request IDs, rejects unmatched approval responses, and replays outstanding server requests after reconnect. Normal offline notifications require thread/read or thread/resume; mutating calls are never replayed. Limits: 1 MiB frames, 8 upstream events, 32 downstream messages and pending calls, 4 MiB outstanding server requests. Slow clients disconnect. Upstream transport failure requires an explicit service restart; no automatic process respawn.

Multi-user OS isolation, per-device revocation, rate limiting, safe idle eviction, SQLite metadata, resource budgets, Git/filesystem extensions, and model conversion are not implemented. Do not use this prototype as a multi-user service. Actual iOS recovery, Codex compatibility, and memory measurements remain unverified. No release is authorized.

Routine verification: cargo test --workspace and cargo clippy --workspace --all-targets. No live models are invoked.
