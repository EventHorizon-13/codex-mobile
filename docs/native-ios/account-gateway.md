# iOS：多账户网关

入口为“服务器 → 登录 Bridge”。原有 WSS Bearer 和 HTTPS Web Gateway 入口保持独立。账户须先由主机管理员配置，不支持从手机创建系统用户、指定 UID 或扩大工作目录。

- 请输入受信的 HTTPS 地址（例如 `https://bridge.example.com` 或反代前缀 `https://example.com/team`），也可输入相应的 `wss://…/codex`。同源前缀下，认证使用 `POST /account/{login,me,devices,revoke,users,update,password}`，业务走 `WSS /codex`。客户端不接受 URL 中的用户名、密码、查询参数或非 TLS 协议。由系统验证证书，禁用 HTTP 重定向、Cookie、响应缓存和 URL 凭证存储。
- 每次登录签发独立的设备令牌。密码只用于当次 HTTPS 请求；Keychain 采用 `WhenUnlockedThisDeviceOnly`。界面不显示令牌。账户登录标识和设备 ID 是用于重新核验身份的非密钥元数据。
- 只有 `/account/me` 及 WebSocket 上的 `mobile/capabilities` 与账户、权限组、角色和根目录匹配后，才会恢复该配置的本机内容。缓存命名空间绑定端点、服务器分配的稳定账户 ID、已确认的工作目录。不同账户或新建的同名账户不迁移旧草稿。账户连接断开时清空当前界面，重新核实令牌后再载入；旧版按令牌直连的服务器不需要账户端点。
- “断开”不会撤销凭证；“移除服务器”会删除本机连接、待发队列、草稿和本机令牌，但不等同于远程撤销。需彻底退出时先在“账户与设备”中撤销本机设备，或修改自身密码使所有设备失效。远程撤销会阻止继续访问；它不是远程擦除，不能保证清除其他设备的离线副本。
- 管理员可以在“账户管理”更改普通用户的启用状态和权限组；确认后由服务器撤销目标用户的全部设备。管理员身份不隐含执行权限。Viewer 只读，Developer 可以发起会话和审批，Maintainer 另具服务器开放的受控管理能力。多用户网关的输入仅接受正文及内嵌图片，不能直接附加技能。权限必须由服务端强制执行，界面仅用于反馈与避免不适用的操作。

## 验证范围

`cd ios && swift test --filter AccountGatewayTests` 覆盖 URL 约束、登录认证头、撤销确认字段、错误脱敏、身份和工作目录一致性。使用模拟 HTTPS 响应，不使用真实账户或模型。仍需在已配置独立 UID 的 Linux 网关与 Apple 设备上核验 TLS、Keychain、跨设备撤销、密码变更及角色切换。
