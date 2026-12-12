# Linux account gateway · 账户网关

Separate, opt-in operating mode. This is **not** a flag that lets unrelated users share an existing Codex process. The ordinary token listener stays single-identity. Do not run that listener as a fallback for account users.

本模式要求真正独立的 Linux 系统身份，不是在共享 Codex 进程上增加用户字段。普通单令牌监听器仍然只适用于一个可信身份。多用户认证失败时，严禁退回共享监听器。

## Security boundary / 安全边界

- Use a dedicated non-root **broker** user for the SQLite account directory, **plus one different non-root Linux user per account**. The broker does not launch Codex, and each worker has one private Codex home, one workspace, its own tool/credential environment, and one active phone at a time. Workers accept only a Unix-domain socket, not a public TCP port. Linux SO_PEERCRED is checked at both ends; the broker checks the account's bound UID before sending the account context. The worker checks the broker UID before accepting it. The protocol sends no phone password, key or bearer to Codex.
- Gateway access, thread ownership and approval routing are separate. The database fixes each account's UID, socket and nonoverlapping workspace at provisioning. Each worker pins account ID, UID and workspace in a **new empty** CODEX_HOME. The marker is a reuse guard, not the security boundary. UID separation and restrictive filesystem permissions are mandatory. All sessions created in that home are scoped to that account. Native path/history overrides, arbitrary RPC calls, inline config, unapproved sandbox changes, direct command execution and non-inline image inputs are denied. New/resumed/forked threads pin the workspace, workspace-write sandbox and untrusted-command approval policy; the router only accepts responses to known pending server requests.
- Host administrator must create and independently secure the accounts. No root process, capability-bearing process, same-UID broker/worker, remapped user namespace, unsupported platform or missing peer identity is accepted. No permission to create Unix users is delegated to the phone. Use trusted, non-writable parents, private device and credential locations, separate process environments and a per-UID network policy. Do not reuse any real person's desktop UID, sockets, histories, inherited secrets or privileged groups. Do not permit workers to modify another user's service, connect to Docker sockets or access operator secrets. A malicious tenant must have no other path to a privileged management API.
- The operator must not point two accounts at aliases of the same storage, public bind mounts, symlinked roots or a shared Codex daemon. Do not reuse UIDs or identity markers. This backend intentionally does **not** import an unrelated existing CLI history. For already-owned single-user CLI history, use the ordinary, isolated single-user deployment.
- Roles and groups are independent. Admins can list accounts, change ordinary user groups and suspend/re-enable them. Admins cannot enter another user's worker, read another user's devices or reset their password from the phone. New ordinary accounts start as viewers. Viewer: catalog, own conversation history and authorized read-only file/Git operations. Developer: adds conversation work, controlled approvals, renaming and archiving. Maintainer: additionally allows own thread deletion, controlled Git mutations, settings, model discovery and Skills, still subject to the worker's host flags and explicit confirmation. Unknown methods fail closed. There is no unscoped workspace picker in this mode.
- Credential rotation and admin policy changes revoke sessions transactionally. Device revocation is scoped to the current account. Active gateway sessions subscribe to invalidations; they check the stored hash again and close if invalidated. An already accepted turn is not forcibly interrupted. Only a newly authenticated, permitted user may continue it; revocation does not replay or approve an action.

## Host preparation / 部署步骤

Example mapping: broker UID 31000, first worker UID 31001, second worker UID 31002. Replace these with actual, distinct service identities. Paths below are examples; no account is created by this document. Supported mode requires native Linux uid_map, procfs, no Linux capabilities, and NO_NEW_PRIVS. A remapped or single-UID container deliberately cannot provide this mode. Use a separate, least-privilege service manager unit per worker with a private runtime directory. Set a private umask. The broker must have group traversal of that runtime directory and group access to its socket; keep that group exclusive to the broker and that worker. Runtime parent is worker-owned 0710, socket 0660. The worker refuses to replace an existing socket. Use a service-managed private runtime directory whose stale socket is cleaned up **only after confirming the old worker stopped**.

1. **Broker user**: create an absolute private directory such as /srv/cm-broker/accounts (0700, owned by broker). Provision entries using a private pipe from your password manager or protected secret file outside every project. Passwords are not accepted as CLI arguments. Never record passwords in shell history. Each worker must have its own preprovisioned account. The last argument is admin or user.

```sh
codex-mobile-server --provision /srv/cm-broker/accounts alice 31001 /run/cm-alice/worker.sock /srv/cm-alice/project admin < /private/input-alice
codex-mobile-server --provision /srv/cm-broker/accounts bob 31002 /run/cm-bob/worker.sock /srv/cm-bob/project user < /private/input-bob
codex-mobile-server --accounts /srv/cm-broker/accounts 4501
```

2. **Each dedicated worker user**, under the service manager, not the broker. Use absolute nonsymlink paths, owned exclusively by the worker with mode 0700. HOME, its dedicated child CODEX_HOME and project must be separate directories. CODEX_HOME must be empty before the first verified connection; configure approved provider credentials via the dedicated worker's own protected service environment. The worker pins the account when that first connection arrives. Then configure the worker using host-approved settings and normal idle restart procedures. Existing server flags in [the deployment guide](README.md) are additional restrictions; enable only what the account needs. Repeat with distinct values for bob.

```sh
export HOME=/srv/cm-alice
export CODEX_HOME=/srv/cm-alice/codex
export CODEX_MOBILE_WORKSPACE=/srv/cm-alice/project
codex-mobile-server --tenant /run/cm-alice/worker.sock 31000 /usr/local/bin/codex
```

3. **TLS reverse proxy**: retain the existing WSS /codex location from [README](README.md) and route POST /account/* to the same loopback broker. Do not strip Origin, log authorization or bodies, permit cross-origin web requests, add redirects or expose a public plaintext login path. Enforce upstream TLS and request-rate policy. Example inside the same private TLS virtual host:

```nginx
location ^~ /account/ {
    access_log off;
    client_max_body_size 8k;
    proxy_set_header Authorization $http_authorization;
    proxy_pass http://127.0.0.1:4501;
}
```

4. **Phone**: use the WSS endpoint and an account login on the same HTTPS origin. Only the issued device token is saved in Keychain. Settings for a regular user may be unavailable by policy. If a worker is not listening or its UID is wrong, execution is unavailable; do not try a different identity. Ensure backups protect the broker database, private account marker, distinct homes and projects. Stop the broker before taking a consistent file backup of SQLite. Restoring an old account database can restore old sessions; invalidate credentials before reconnecting a restored instance.

## Client contract / 客户端约定

All HTTP operations use POST, application/json and Cache-Control: no-store. Except login, send Authorization: Bearer with a valid 64-hex token. Broker routes are siblings of /codex, under the same reverse proxy prefix. The router rejects browser Origin requests. Passwords are 12–256 UTF-8 bytes; account names are 1–48 ASCII letters/digits, underscore or hyphen, case-sensitive. Device labels are trimmed, 1–96 bytes, no control characters. Hashing uses Argon2id v1.3, 19 MiB, two iterations, one lane and a random 16-byte salt. One password hash at a time, eight account operations, 12 password attempts and 240 account/upgrade requests per minute per broker. Up to 32 devices per account, 30-day lifetime. Tokens are independently random, stored only as SHA-256 digests. No database password, session credential or tool payload is written to audit output.

| Path | Input / result |
|---|---|
| /account/login | username, password, deviceName → token, accountId, username, role, group, workspace, deviceId, expiresAt (Unix seconds) |
| /account/me | empty object → same identity without token |
| /account/devices | empty object → devices: [{id, name, createdAt, expiresAt, current}] |
| /account/revoke | id, confirmed:true → ok:true. Self-revocation allowed. |
| /account/password | password, newPassword, confirmed:true → ok:true; signs out every device of the caller |
| /account/users | admin only, empty object → users: [{username, role, group, enabled, workspace}] |
| /account/update | admin only: ordinary username, group, enabled, confirmed:true → ok:true; signs out all devices of the target |

Errors contain a fixed error code. WSS /codex uses the same bearer. mobile/capabilities includes accounts, accountId, username, role, group and workspaceRoot. Legacy device management is disabled in this mode. Keep client storage scoped by normalized endpoint and accountId, not mutable device labels.

### History scope / 历史会话范围

The account worker enforces an **exact** project root, not a prefix or a parent-directory match. It pins the server-side cwd on `thread/list` (including archived listings), filters every returned row against that root and validates `thread/read` by both ID and cwd. To hydrate turns, resume, fork, archive, unarchive, rename, delete, or send a turn, the worker first makes an internal metadata-only `thread/read` by ID. An unknown, mismatched or missing cwd or ID fails closed. A caller-provided resume cwd is **not** evidence of the source thread's project. No path or replayed history is accepted. The preflight is not an atomic lock against another process rewriting storage: the trusted dedicated app-server must be the only writer. Never point account workers at shared or desktop histories.

For an existing **single-user** CLI history, run the ordinary native Bridge as the same trusted host user, using that user's intended Codex installation, HOME and CODEX_HOME. Its app-server supplies history directly; the file-tool workspace is not a history ACL. For example, request `thread/list` with `modelProviders: []`, `sourceKinds: ["cli","vscode","appServer"]` and no cwd, paginate archived and current threads separately, then use `thread/read`, `thread/turns/list` and `thread/resume` by ID. No import or shared home is necessary. Never give an untrusted person this single-user credential.

账户模式仅允许独立用户自己的精确项目根目录。列表（含归档）逐行校验，按 ID 读取时核对服务端返回的目录和 ID；读取完整轮次、继续对话、分叉、归档和恢复等会先查原会话元数据，不能靠传新目录冒充原项目。要看原主机 CLI 历史，使用单用户模式和原主机用户的 Codex 环境，不要向多用户模式导入或共享历史目录。

## 中文操作与验收边界

网关使用独立非 root 账号，只管理 SQLite 和认证，不启动 Codex。每个用户另有一个专用 Linux UID、独立 HOME、独立空白 CODEX_HOME、独立工作目录和自己的服务环境。每个目录权限 0700，Unix 套接字由该用户创建，父目录 0710、套接字 0660，网关通过专用组访问。双方由 Linux 内核校验对端 UID；不能在同一 UID 上伪装多个用户。管理员先在主机按上面命令登记用户、系统 UID、套接字和授权根目录，再分别启动网关和各用户实例。密码仅从受保护管道读取，不放入命令参数。身份绑定后不能直接切换到其他人的历史目录。

普通用户默认只读；开发组增加对话、审批和归档；维护组还可在主机权限允许时操作 Git、配置、模型目录和技能。管理员只能管理普通用户的权限与启停，不自动拥有其他用户的会话访问权。改密、调组和停用会撤销对应的全部登录凭证；撤销并不强制中断已经提交的任务。登录要走 HTTPS，对话走 WSS，不可把密码存入手机普通设置或代理日志。

真实部署还要用至少三个独立 UID 做正向核验：分别登录两个测试用户；检查各自模拟子进程的 UID、工作目录和 HOME；交叉读取对方会话 ID、文件、审批 ID 均应失败；交换套接字后拒绝建立连接；停用其中一人后其在用连接失效，另一人不受影响。当前仅验证本地账号逻辑、真实回环 HTTP 与禁止同 UID/错误 UID/错误目录，**未验证真实双用户执行链路**。不能提供上述 Linux 隔离时，应停止部署该模式。

## Dedicated three-UID acceptance job / 三个独立 UID 的验收任务

`account-isolation` in the native Bridge workflow is a single, non-matrix job for a fresh GitHub-hosted Ubuntu 24.04 VM. It reuses the verified x86_64 artifact. Dependency preparation happens before the isolated test. The fixture creates exactly three previously absent, non-login Unix users and removes only those created accounts on exit. The actual broker, two workers, client and fake Codex run unprivileged with a clean environment. A separate network namespace contains only loopback; a private PID namespace and temporary in-memory filesystem bound the lifetime of all children and synthetic data. The fixture has a 75-second timeout and an outer job deadline.

The check requires each phone to log in, open a live socket, match its assigned account ID and OS UID, list and read its own synthetic history and file, and receive a real kernel permission error for the other history. It rejects an out-of-scope workspace, a viewer mutation and cross-device revocation. It then revokes Alice, checks both live disconnect and reconnect refusal, and reads Bob's conversation over his still-open connection.

This is not a local installation script. Do not run it on a developer workstation, a self-hosted runner, a shared host or a real account database. Its presence and syntax checks do not constitute a successful multi-UID run. Check the dedicated job result on the exact commit.

该项只面向新的 GitHub 托管 Ubuntu 24.04 临时虚拟机，不在四架构矩阵里重复运行。真实用户和真实模型均不参与。检查两个测试用户各自登录、查看自己的合成记录和项目文件、内核拒绝跨用户读取、一方撤销后原连接断开且另一方仍可读取。当前仅静态检查脚本与工作流，必须以对应提交的 CI 实际结果为准。不要在日常电脑、共享服务器或正式用户库上执行。

### Conversation attachments
Set `CODEX_MOBILE_ATTACHMENTS=1` **only in the appropriate trusted worker's environment** to enable file uploads. A developer or maintainer may send one file (up to 10 MiB) from the system Files picker. Viewers cannot upload; the broker strips the capability and rejects upload RPCs. Each authenticated connection has an independent, short-lived buffer. Incomplete data is discarded on cancellation, disconnect or expiry. Finalized files are retained inside that worker's workspace, never in a broker-wide directory. See README.md for retention and quotas.
