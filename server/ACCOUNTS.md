# One owner / 单人模式

This version retires the Linux username/password gateway. The only Bridge endpoint is the authenticated `/codex` WebSocket. `--accounts`, `--tenant` and `--provision` refuse to start. No existing gateway database or user home is read, modified, or converted by these options.

- Existing single-owner deployment: keep the original private owner key, service identity, workspace and Codex home. After upgrading the Bridge, use the owner key for the first connection. Old delegated device tokens cannot log in. Revoke retired records under Server Management → Devices, then explicitly enroll your own devices again. Device creation requires both `confirmed: true` and `ownerAccess: true`. All accepted credentials have the same owner access; they can manage other devices. There is only one active connection. A credential cannot revoke itself.
- Former multi-user deployment: stop the old gateway and workers before switching. Back up their data privately. Start a new [single-owner Bridge](README.md) with a fresh owner credential and a private device directory. Never copy a member's token, account database, workspace or home into the owner's namespace. No automatic migration is performed.
- Application ownership does not change the OS identity, execute as root, disable Codex approvals, enable disabled writes, or bypass website pairing. Updating the iPhone app alone cannot change a remote server's permissions.

新版仅支持一位所有者。原单人用户保留原主令牌、工作目录和 Codex 主目录。升级 Bridge 后旧委托设备令牌不再可用，需通过主令牌登录，在「服务器管理 → 设备」撤销旧凭证，明确授权自己的设备。新版设备均有所有者管理权限，请勿分享。原多用户部署应先备份并停用旧网关和工作进程，再按[中文部署文档](README.zh-CN.md)以新的私有令牌和设备目录启动；原账户、设备和数据不自动导入或提权。网站配对、主机开关、审批和系统沙箱不变。
