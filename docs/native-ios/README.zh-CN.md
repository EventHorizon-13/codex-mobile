# Codex Mobile 原生客户端

[English](../../ios/README.md) · [需求与验收状态](requirements.md)

独立的 SwiftUI iPhone/iPad 客户端。部署目标为 iOS/iPadOS 16，iOS 26 输入框使用原生 Liquid Glass，旧系统采用系统 Material。

## 构建

用 Xcode 26 或更新版打开 `ios/CodexMobile.xcodeproj`，选择 **CodexMobile** scheme 和模拟器运行。真机安装需要有效签名。功能分支工作流提供模拟器构建、协议单测、UI 测试，以及可直接下载的未签名 IPA 和 ad hoc IPA。若 SideStore 处理未签名包失败，可用 ad hoc 版让 SideStore 重新签名。

```sh
swift test --package-path ios
xcodebuild -project ios/CodexMobile.xcodeproj -scheme CodexMobile \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## 连接

客户端使用 Codex App Server 的 WebSocket JSON-RPC。现有 Web 服务使用 Socket.IO，原生客户端需要另外提供 App Server WSS 入口或兼容网关。Codex 文档将直接 WebSocket 标为实验特性。建议仅向信任的设备开放，并由现有反向代理提供 TLS。App Server 以其所在主机的执行身份访问工作区。

以下命令演示已准备好受保护令牌文件时如何启动开发实例。代理应转发 WebSocket Upgrade 和 Authorization。

```sh
codex app-server --listen ws://127.0.0.1:4500 \
  --ws-auth capability-token --ws-token-file /absolute/path/to/token
```

在 App 的「Servers」页面输入代理提供的 `wss://` 地址和令牌。令牌保存在 Keychain，普通 WS 限设备回环地址。删除服务器只会移除设备上的连接和凭证，远程撤销由令牌签发方执行。模型供应商继续使用服务端既有 Codex 配置。 [Codex App Server 文档](https://learn.chatgpt.com/docs/app-server)

草稿和置顶记录按服务器与会话存入本机 SQLite。断线后客户端会重连并读取服务器状态，待发送文本可手动重试。导出范围为当前已经加载的会话消息。
