#!/bin/bash
# Isolated GitHub-hosted macOS runner only. Do not reset user devices.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${RUNNER_TEMP:?Expected temporary CI storage}"
root=$(mktemp -d "$RUNNER_TEMP/codex-ui.XXXXXX")
output="$RUNNER_TEMP/codex-visual"
mkdir "$output"
helper=ios/UITests/Fixtures/visual-review.py
xcodebuild -version
xcrun --sdk iphonesimulator --show-sdk-version
pair=$(xcrun simctl list devices available -j | python3 "$helper" pair)
read -r phone pad <<< "$pair"
test -n "$phone" && test -n "$pad"
defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool NO
common=(-project ios/CodexMobile.xcodeproj -scheme CodexMobile -configuration Debug
        -derivedDataPath "$root/DerivedData" -parallel-testing-enabled NO)
# Both devices use the same host architecture and simulator runtime.
xcodebuild "${common[@]}" -destination "platform=iOS Simulator,id=$phone" \
  ONLY_ACTIVE_ARCH=YES build-for-testing

CODEX_VISUAL_REVIEW=1 node ios/UITests/Fixtures/web-gateway.cjs > "$root/fixture.log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; cat "$root/fixture.log"' EXIT
for _ in {1..15}; do
  if curl -fsS http://127.0.0.1:49162/healthz > /dev/null; then break; fi
  sleep 1
done
kill -0 "$pid"
curl -fsS http://127.0.0.1:49162/healthz > /dev/null


if [[ "${1:-}" == web ]]; then
  xcodebuild "${common[@]}" -destination "platform=iOS Simulator,id=$phone" \
    -only-testing:CodexMobileUITests/OnboardingTests/testWebLaunchAndPairedRelaunch \
    -resultBundlePath "$root/web-launch.xcresult" test-without-building
  xcrun xcresulttool export attachments --path "$root/web-launch.xcresult" --output-path "$root/web-launch-attachments"
  python3 "$helper" extract web "$root/web-launch-attachments" "$output"
  exit 0
fi

status=0
capture() {
  local device="$1" group="$2" method="$3"
  local bundle="$root/$group.xcresult" exported="$root/$group-attachments"
  xcodebuild "${common[@]}" -destination "platform=iOS Simulator,id=$device" \
    -only-testing:"CodexMobileUITests/VisualReviewTests/$method" \
    -resultBundlePath "$bundle" test-without-building || status=1
  if [ -d "$bundle" ]; then
    xcrun xcresulttool export attachments --path "$bundle" --output-path "$exported" || status=1
    python3 "$helper" extract "$group" "$exported" "$output" || status=1
  else
    echo "::error::Missing $group result bundle"
    status=1
  fi
}
if [[ "${1:-}" == audit ]]; then
  capture "$phone" disconnected testDisconnectedNativeScreenDoesNotRenderChatGlass
fi
capture "$phone" iphone testPhoneConversationAndComposer
capture "$pad" ipad testPadSplitConversation
exit "$status"
