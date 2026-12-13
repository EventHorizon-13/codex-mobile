# Codex Mobile Bridge · 0.1.0 development

[中文部署](README.zh-CN.md) · [Changes](CHANGELOG.md) · [Validation and limits](VALIDATION.md) · [Chat conversion](../docs/native-ios/chat-completions.md)

The Bridge is [owner-only](ACCOUNTS.md): one trusted identity, one active WebSocket. The service binds **only** to 127.0.0.1, forwards native Codex App Server JSON-RPC and handles opt-in `mobile/` extensions after initialization. The workspace root restricts these **extensions**, not arbitrary native Codex calls or the process's OS permissions. Only the original owner key and explicitly issued owner-device keys are valid. Each grants the same administrative capabilities, including enrollment and revocation of other devices. Old delegated keys cannot log in. Do not share this instance with untrusted people or repositories. Use a separate unprivileged OS identity/container, home, project mount, credentials and service for each independent user. Do not expose the unencrypted listener.

## Build and first run

Use a dedicated non-root Linux/macOS user, recent stable Rust, Git, and the official Codex CLI. Verify your provider in Codex first. For Linux, workspace file operations need procfs. The service refuses root. Its production runtime does not require Node, Python or an external database. The optional installer and test utilities use Python 3.11+.

```sh
cd server
codex --version
cargo build --workspace --locked --release
./target/release/codex-mobile-server --version
```

Prepare an owner credential outside the exposed project. This creates a random secret once and stores **only its digest** for the service. Copy the displayed value directly to the iOS secure enrollment field and a trusted password manager in a private terminal. Never put it in URLs, commands, screenshots or logs. Existing 64-hex token files remain readable for upgrades; rotate them to the digest format.

```sh
umask 077
state="$HOME/.local/state/codex-mobile"
mkdir -p "$state/devices"
python3 - "$state/owner.sha256" <<'PY'
import hashlib, secrets, sys
token = secrets.token_hex(32)
with open(sys.argv[1], 'x') as out:
    out.write("sha256:" + hashlib.sha256(token.encode()).hexdigest() + "\n")
print(token)
PY
export CODEX_MOBILE_DEVICE_DIR="$state/devices"
./target/release/codex-mobile-server "$state/owner.sha256" 4501 "$(command -v codex)"
```

The last two arguments are optional. Use a trusted executable and PATH. Each run permits up to 60 connection attempts per minute. Requests containing Origin or ambiguous Authorization headers are refused. Owner-only device issuance displays the new token once. Revoke before handing off a device: the next connection will be rejected. To rotate the owner credential, finish outstanding tasks, stop the service, prepare a different digest file and restart with that path. Remove obsolete device records while stopped if rotating the entire trust set.

## TLS and iOS

Run a trusted reverse proxy on the same host or network namespace. Use a valid TLS certificate, no public plaintext port, and no request/header logging. Example inside an existing Nginx TLS virtual host:

```nginx
location = /codex {
    access_log off;
    proxy_pass http://127.0.0.1:4501;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header Authorization $http_authorization;
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;
    proxy_buffering off;
}
```

In iOS choose native WSS and enter `wss://your-host/codex` plus the token. Never strip Origin to accommodate a browser. The separate Web gateway's pairing flow does not apply. Keep reverse-proxy and service log rotation enabled; the Bridge emits only bounded extension categories, result, UID, device ID and timestamp to stderr for extension audit, never request or upstream response bodies. This is not a complete audit of native Codex execution.

## Opt-in host controls

Call `mobile/capabilities` after initialize/initialized; protocolVersion is **1**. A missing method identifies a legacy/non-Bridge endpoint, not permission to assume features. Server-side policy still validates each request.

| Environment | Effect |
|---|---|
| `CODEX_MOBILE_IDLE_SECONDS` | Default 900 (1–86400). Only reclaim after disconnect with no active turn, approval, pending response or uncertain turn state. Stdin closes first so Codex can persist. |
| `CODEX_MOBILE_DEVICE_DIR` | Absolute, empty initially, service-owned mode 0700 directory for up to 32 hashed credentials. Owner manages `mobile/devices/list,create,revoke`. |
| `CODEX_MOBILE_WORKSPACE` | Absolute canonical trusted root for `mobile/files/list,read,search` and `mobile/git/*`. Keep secrets outside it. Request cwd must be the root or a descendant. File paths relative to cwd, no symlinks or .git traversal. |
| `CODEX_MOBILE_GIT_WRITE=1` | Enables reviewed mutations. Disabled by default. Git requires an actual repository root under the workspace, trusted .git metadata, no linked worktrees. Use repository-local user.name and user.email; global Git settings and hooks are disabled. |
| `CODEX_MOBILE_GIT_HOSTS` | Comma-separated authorized HTTPS hosts for Git remotes, e.g. github.com,gitlab.com. Embedded credentials are forbidden. No remote operation was exercised against a real repository. |
| `CODEX_HOME` + `CODEX_MOBILE_SETTINGS=1` | Owner-only configuration, provider and Skills management. Explicit absolute Codex home, safe ownership and no group/world write access required. Directory-relative operations on Linux/macOS; check negotiated availability. |
| `CODEX_MOBILE_SETTINGS_WRITE=1` | Additional opt-in for revision-guarded atomic safe-subset config.toml/AGENTS.md editing, backup/restore, existing MCP enablement, managed single-file Skills install/uninstall. No general file writer. Confirm changes; apply config using official reload or restart while idle. |
| `CODEX_MOBILE_PROVIDER_TARGETS` | JSON binding approved base URLs to service environment variable **names**, e.g. `{"https://example.invalid/v1":["VENDOR_KEY"]}`. Admin supplies secrets locally. Owner-confirmed model discovery requests only that provider's /models; no redirects or arbitrary URLs. |
| `CODEX_MOBILE_CHAT_CONFIG` | Optional private fixed-endpoint Chat adapter; see [wire compatibility](../docs/native-ios/chat-completions.md). Leave unset for native Responses and ordinary Codex selection. |

Do not kill the service just because a phone disconnected. Upstream exit or malformed transport requires inspection and an explicit restart, not replay of mutations. Reload missed history via thread/read or thread/resume. Limits include 1 MiB frames, 32 in-flight calls and approvals, 4 MiB pending approval bodies and bounded queues.

## Install, update, rollback

Use a trusted local binary and an independently verified SHA-256; this offline installer never downloads or auto-updates. Check the target's architecture, Codex version, model availability and configuration. Finish tasks and pending approvals before stopping a live installation. The updater refuses to replace a running lock-aware binary. Keep an independent backup of your Codex home and device records. Ensure the same CODEX_HOME is set at install and service start.

```sh
python3 install.py install /path/to/codex-mobile-server VERIFIED_SHA256
python3 install.py status
python3 install.py install /path/to/new-binary VERIFIED_NEW_SHA256 --confirm
python3 install.py rollback snapshot-YYYYMMDDhhmmssffffff --confirm
```

Default prefix: `~/.local/lib/codex-mobile`. The installer checks the OS, binary version and protocol 1; failure before atomic replacement preserves the original installation. It saves the previous binary, checksum, global config.toml and AGENTS.md in a private snapshot. Rollback swaps the binary, **not live configuration or sessions**. Review and restore any required configuration manually from the snapshot. No Bridge database migration is involved. To uninstall, stop the idle service, disable your service manager unit, and remove only the verified installation prefix after backing up private snapshots; credentials and Codex home are separate. There is no background updater.

## Container

The workflow builds a Linux amd64/arm64 OCI archive without pushing it. Build context contains Dockerfile and checked binaries at `amd64/codex-mobile-server` and `arm64/codex-mobile-server`. Supply a compatible Linux Codex executable at /usr/local/bin/codex, a mode-0600 owner digest at /run/bridge/owner.sha256 and separate writable /home/bridge/.codex and project mounts. Use UID/GID 10001. For TLS place the proxy in the same isolated network namespace; publishing a container port alone does not expose loopback. Do not mount the Docker socket, run privileged or expose unrelated host directories. Validate CLI dependencies and sandbox support before allowing real tool execution. The image is not a bundled Codex distribution.

### Native file attachments
Set `CODEX_MOBILE_ATTACHMENTS=1` together with `CODEX_MOBILE_WORKSPACE` only for a trusted workspace. Off by default. The iOS app checks the negotiated `attachments` permission. Photos are re-encoded for vision input; no general photo library access is required. Without upload support, only photos and UTF-8 text up to 64,000 bytes (sent as text) are available on native servers. The existing Web gateway uses its own attachment API.

One file per message, 10 MiB maximum. An authenticated client opens `mobile/attachments/begin` with a display name, size and SHA-256, streams ordered `chunk` requests of up to 256 KiB, then `finish` (or `cancel`). The buffer lasts up to three minutes or until disconnect. Only verified bytes are written. Paths are generated under the private, Git-ignored `.codex-mobile-attachments/` folder (0700; files 0600). Physical storage is capped at 64 MiB and 128 uploads per workspace. Treat uploads as untrusted data. The client adds the saved path to the actual turn, not a base64 blob or an unrecognized input type. Completed files remain on the host even if the following turn fails. Review and clear old files manually when no longer referenced, keeping the directory and its .gitignore intact.
