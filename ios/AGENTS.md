# Native iOS

The repository rules apply here. For iOS changes, build the unsigned IPA directly so the user can review it on their device. Run protocol and simulator tests only when the user requests them. When asked to run end-to-end tests, use the official App Server protocol and a mocked endpoint. Regenerate the schema from the supported Codex CLI before updating RPC methods. Never place live bearer tokens or signing material in test fixtures.

Keep the iOS 16 deployment target and Swift 6 language mode. Gate iOS 26 glass APIs by availability. Use the Swift package for requested protocol tests and the Xcode scheme for requested iPhone/iPad and onboarding tests.

Use sections 05 and 06 of [the development prompt](https://github.com/EventHorizon-13/codex-mobile/blob/master/Codex-Mobile-Development-Prompt.md) as the iOS design baseline. Keep the top bar to the sidebar, conversation title and new conversation. Use native Liquid Glass for floating controls and system materials for earlier systems. Keep the transcript readable on a plain canvas.

Record protocol version changes, unsupported operations, and verification results in `docs/native-ios/requirements.md`.
