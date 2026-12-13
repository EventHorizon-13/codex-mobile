# Codex Mobile Bridge · 中文部署

[English](README.md) · [验证记录](VALIDATION.md) · [Chat 协议适配](../docs/native-ios/chat-completions.md)

仅支持[单人所有者模式](ACCOUNTS.md)，按**一个可信操作系统身份、一个同时在线的客户端**运行。所有者主令牌和新版明确签发的设备令牌拥有相同的应用管理权限，包括管理其他设备；旧版委托令牌无法登录。工作目录只约束 Bridge 扩展，不能替代 Codex 自身审批或操作系统沙箱。不同使用者必须分别配置操作系统账号或容器、工作目录、Codex 主目录、凭证和服务。不要给不可信的人或项目授权。

## 首次启动

1. 使用独立的非 root 账号，先确认官方 Codex CLI 和 Git 可用。Linux 工作区文件浏览需要 procfs。服务本身不需要额外的 Node、Python 或数据库常驻进程，安装和验证脚本使用 Python 3.11 及以上版本。
2. 在仓库中执行：

```sh
cd server
codex --version
cargo build --locked --workspace --release
./target/release/codex-mobile-server --version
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

请在私有终端运行。随机主令牌仅显示一次，复制到手机和可信密码管理器；服务端文件只保存摘要。不要将令牌写进 URL、日志、命令参数或仓库。文件已存在时脚本不会覆盖。旧版 64 位十六进制明文文件仍能读取，建议空闲停机后换用摘要文件。服务每分钟最多接受 60 次连接尝试。

3. 服务仅监听 127.0.0.1。在同机反向代理配置 TLS 证书，开启 WebSocket 升级和 Authorization 转发，关闭请求与头部日志、禁用缓冲、读写超时建议 3600 秒。参考[英文页中的 Nginx 配置](README.md#tls-and-ios)。不要开放明文端口、清除浏览器 Origin 或把令牌放进查询字符串。iOS 选择原生 WSS，填写 `wss://你的域名/codex` 和令牌，不使用 Web 网关配对流程。
4. 断线不等于任务结束。重连会恢复等待中的审批，普通遗漏消息通过官方历史接口补读，不自动重放修改。上游异常退出时先核对任务和磁盘状态，再显式重启。服务输出扩展操作时间、UID、设备标识、类别与结果，请由系统日志管理器限制容量及留存；该记录不覆盖所有官方原生操作。

## 按需启用

在启动进程之前设置环境变量。完成 initialize/initialized 后，`mobile/capabilities` 返回扩展协议版本 1 及可用项。旧端点不支持时不可假定拥有写权限。

- `CODEX_MOBILE_IDLE_SECONDS`：默认 900 秒，范围 1–86400。仅在断开且无活跃轮次、待审批、待返回请求和不确定状态时回收进程。
- `CODEX_MOBILE_DEVICE_DIR`：专用绝对路径，目录权限 0700。主令牌可以签发、查看和撤销最多 32 台设备的凭证，撤销后下次连接被拒绝。
- `CODEX_MOBILE_WORKSPACE`：可信绝对根目录。文件、搜索、Git 参数的 cwd 必须位于其下，文件使用相对路径。不要把凭据目录放入根目录。仅接受真实仓库根目录及可信 .git 元数据，不递归查找父仓库、不使用外链工作树。
- `CODEX_MOBILE_GIT_WRITE=1`：显式允许经确认的 Git 修改。使用仓库本地 user.name 和 user.email；禁用全局配置和 Git 钩子。远端还需 `CODEX_MOBILE_GIT_HOSTS=github.com,gitlab.com` 等实际批准的主机列表，仅 HTTPS，不能内嵌账号密码。
- `CODEX_HOME`：受信任、不可被组和其他用户写入的绝对目录。配合 `CODEX_MOBILE_SETTINGS=1` 开启主令牌的配置与技能操作。以能力协商结果为准。
- `CODEX_MOBILE_SETTINGS_WRITE=1`：允许受限的 config.toml 参数和 AGENTS.md 编辑、版本冲突保护、备份与恢复、既有 MCP 开关，以及单文件 SKILL.md 安装与卸载。新配置按官方机制热加载或空闲重启后生效。
- `CODEX_MOBILE_PROVIDER_TARGETS`：管理员批准的 HTTPS API 基址与密钥环境变量**名称**的 JSON 对应关系，例如 `{"https://example.invalid/v1":["VENDOR_KEY"]}`。密钥只在主机配置。用户确认后才可向已批准的 /models 请求目录；目录可读不等于工具、推理、跨供应商恢复都兼容。
- `CODEX_MOBILE_CHAT_CONFIG`：只支持 Chat Completions 的模型使用[单独配置](../docs/native-ios/chat-completions.md)，不设置时保留原生 Responses 路径。

## 离线安装、更新与回滚

从可信渠道独立核对 SHA-256。安装前设置正确的 CODEX_HOME，保证 PATH 中是预期 Codex。升级前先完成任务和审批，再停机；安装器拒绝替换仍持有运行锁的二进制。

```sh
python3 install.py install /path/to/codex-mobile-server 已验证的SHA256
python3 install.py status
python3 install.py install /path/to/new-binary 新文件的SHA256 --confirm
python3 install.py rollback snapshot-YYYYMMDDhhmmssffffff --confirm
```

默认位置为 `~/.local/lib/codex-mobile`。升级前保留旧程序、校验值、全局 config.toml 和 AGENTS.md 快照。发布前检查系统、架构、协议及 Codex 版本，校验失败不替换旧程序。回滚只换程序，不自动覆盖后续配置或会话，需要时请人工核对快照。请另行备份完整 Codex 主目录及设备记录。无后台自动更新。卸载时停用服务、备份快照后仅移除确认过的安装目录，不删除项目和 Codex 数据。

容器使用 UID/GID 10001。CI 配置构建 amd64/arm64 OCI 归档，不推送镜像。需另行挂载匹配架构的 Linux Codex 可执行文件到 /usr/local/bin/codex、权限 0600 的 /run/bridge/owner.sha256，以及独立的 /home/bridge/.codex 与项目目录。TLS 代理与服务共享独立网络命名空间；单纯映射端口不能访问容器回环地址。切勿挂载 Docker 套接字、以特权模式运行或开放无关目录。实际部署前核实 Codex 依赖及沙箱能力。

### 原生对话附件

仅在可信主机上配置 CODEX_MOBILE_WORKSPACE，并显式设置 CODEX_MOBILE_ATTACHMENTS=1（默认关闭）。多账户模式只允许开发者和维护者上传，请在对应用户的工作进程启用。相机和照片通过图片输入发送，照片只读取选中项目，不申请整库权限。未开放上传时，原生端可发送照片及不超过 64,000 字节的 UTF-8 纯文本文件（按文本发送）。Web 网关沿用原有附件接口。

每条消息限一个文件，最多 10 MiB。点击发送或已授权的队列开始发送时才会分块上传；每块最多 256 KiB，按顺序校验偏移、总长度和 SHA-256。取消、断开连接或超时三分钟会释放未完成的缓存。校验完成后，文件写入工作区内 Git 忽略的 .codex-mobile-attachments 目录（目录 0700，文件 0600），并在对话输入中引用实际路径。每个工作区最多 64 MiB、128 个文件。请将上传内容视为不可信数据；后续对话发送失败不会自动删除已上传的文件。确认不再需要后，由主机管理员清理旧附件，保留目录及其 .gitignore。
