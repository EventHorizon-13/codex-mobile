# Bridge changelog / 服务端变更记录

## 0.1.0 · Unreleased / 未发布
- Optional Linux gateway with independent Unix workers, Argon2id, SQLite and device revocation. 可选 Linux 网关：每用户独立 Unix 实例、密码哈希、账户授权与设备撤销。

- Authenticated native socket, pending approval recovery, opt-in hashed device enrollments and idle-only upstream cleanup. 原生连接鉴权、待审批恢复、可撤销设备凭据、空闲回收。
- Negotiated protocol 1 for host-controlled file/Git, settings, Skill, MCP and provider operations. 扩展协议按主机授权开放文件、Git、设置、技能、MCP 与模型目录。
- Optional bounded Chat Completions streaming translation with guarded tool completion. 按需启用 Chat 流式转换，工具参数结束后统一校验。
- Offline installation, explicit updates, rollback snapshots and architecture-specific CI packaging. 离线安装、手动确认更新、回滚快照与分架构打包配置。

See [validation](VALIDATION.md) for actual checks and outstanding limitations. 实测边界以验证记录为准。
