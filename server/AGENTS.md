# Rust Bridge

Follow the root rules. Keep the service loopback-only and single trusted OS identity until stronger isolation is implemented. Never log credentials or RPC payloads. Test critical protocol and authentication behavior with mocks; no live model requests in CI. Do not automatically retry mutations.
