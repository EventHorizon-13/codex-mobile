<img src="Assets.xcassets/TerminalMark.imageset/TerminalMark@3x.png" width="96" alt="Prism, the Codex Mobile terminal mark" />

# Codex Mobile for iPhone and iPad

[中文使用说明](../docs/native-ios/README.zh-CN.md) · [Requirements and verification](../docs/native-ios/requirements.md)

This independent native SwiftUI client can connect to an existing Codex-Mobile-Web server, or to a trusted Codex App Server endpoint using native WebSocket JSON-RPC. The target is iOS and iPadOS 16. On iOS 26 the system navigation and the message composer use native Liquid Glass.

## Build on macOS

Use Xcode 26 or later. Before opening the project, run `bash ios/prepare-previews.sh` from the repository root (requires Node.js/npm for asset preparation only). The IPA embeds the pinned renderer assets; no network or Node runtime is required on iOS. Open `CodexMobile.xcodeproj`, choose the **CodexMobile** scheme, and run it on an iPhone or iPad simulator. Set a development team for a signed device build. The feature-branch GitHub workflow builds two directly downloadable device IPAs. Use the unsigned IPA with a signer that accepts unsigned input. The ad hoc IPA has a local signature that a sideloading tool can replace with your device provisioning signature.

```sh
swift test --package-path ios
xcodebuild -project ios/CodexMobile.xcodeproj -scheme CodexMobile \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## Open existing Codex-Mobile-Web conversations

On first launch, confirm the HTTPS root URL of your Web deployment and complete its normal sign-in or device pairing. Later launches open that same Web chat and preserve its session in this app. On compatible compact Web layouts the app adds a local style for the floating conversation drawer, progressive background blur, and neutral glass controls. It does not alter the deployed site, login, history, or host model configuration. Wide Web layouts keep the site's existing sidebar; other sites keep their own styles. The native workspace uses system Liquid Glass on iOS 26; styling inside the Web workspace uses WebKit backdrop effects, not the native Liquid Glass renderer. The design follows the [Apple material guidelines](https://developer.apple.com/design/human-interface-guidelines/materials): material belongs to the control layer, not the transcript.

For the optional native workspace, use **Website Options → Use Native Mode**, and add the host in **Servers**. Native mode uses the existing Web Socket.IO gateway and its workspace, histories, and model catalog. Approve the new device on the host if necessary. Existing root CLI history is read-only when the gateway provides it.

## Connect to a standalone App Server

Use a Codex App Server instance that belongs to the intended OS user. The server runs with that user's capabilities. Configure TLS at an existing proxy and expose the endpoint only to trusted devices. Use WSS for a standalone App Server. Use HTTPS when connecting to Codex-Mobile-Web.

App Server 0.172.0 can listen behind a TLS reverse proxy with bearer authentication. If you already have a protected token file for this deployment, start the development instance on a free loopback port:

```sh
codex app-server --listen ws://127.0.0.1:4500 \
  --ws-auth capability-token --ws-token-file /absolute/path/to/token
```

Configure the proxy to forward the WebSocket upgrade and the Authorization header to that listener. In the app, add the public-facing `wss://` URL and the corresponding bearer token. The token is saved to Keychain. Plain WebSocket addresses are accepted only for device loopback. WebSocket transport is experimental upstream. [OpenAI App Server documentation](https://learn.chatgpt.com/docs/app-server)

The app reads the server's configured model list. Model provider credentials and settings remain on the server. Device removal in this app deletes its local credential. For server-side invalidation, revoke or rotate the credential at the issuing server.

## Implementation

- `App` contains SwiftUI screens, the workspace state machine, Keychain storage and the SQLite drafts and pins store.
- `Protocol` contains the standalone JSON-RPC adapter and transcript reducer.
- `Tests` contains executable Swift package tests. `UITests` tests the server setup flow on a simulator.
- [Prism](Brand/README.md) (B) is the selected identity. The iOS asset catalog supplies the app icon, launch mark, and in-app symbol. The layered sources are included; native Icon Composer and device verification remain pending.

The existing MIT-licensed repository contains the native sources on a development branch. Any later relicensing or full-project release is a separate decision.
