# Native iOS

The repository rules apply here. Use the official App Server protocol and a mocked endpoint for routine end-to-end tests. Regenerate the schema from the supported Codex CLI before updating RPC methods. Never place live bearer tokens or signing material in test fixtures.

Keep the iOS 16 deployment target and Swift 6 language mode. Gate iOS 26 glass APIs by availability. Test protocol changes with the Swift package and use the Xcode scheme for the iPhone/iPad app and onboarding UI tests.

Record protocol version changes, unsupported operations, and verification results in `docs/native-ios/requirements.md`.
