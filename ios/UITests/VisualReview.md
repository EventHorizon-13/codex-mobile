# Opt-in simulator visual review

Push gating: only the **feature/native-ios** branch, and only a HEAD commit whose subject begins with **[ios-visual] ** (brackets, followed by one ASCII space, then a description). Example:

    [ios-visual] Check conversation and landscape split layout

The push must also match the existing Native iOS path filter, such as a change to ios/ or the workflow file. An empty commit alone will not trigger this workflow. The marked push skips device packaging. Ordinary pushes still build their IPA as before and never start this simulator job. No default-branch workflow dispatch, signing identity, actual account, Codex installation or API key is needed.

The GitHub-hosted macOS runner prepares a Debug build-for-testing once. It then uses test-without-building for each of two named XCTest methods, on an iPhone and an iPad from one iOS 26 runtime. Tests use the local Node fixture only, with a synthetic Chinese conversation, code block, numbered list and credential. The phone check sends one message to the local mock gateway to verify model and effort selection, then types a final draft without sending it. No user reference screenshots, personal assets or simulated evidence are checked into the source tree.

This suite boots a single memory-only profile at `http://localhost:49162`. Only a Debug simulator with both the gateway and visual-review flags and matching environment switches can use this bootstrap. It exercises normal mock enrollment, Socket.IO and list/history requests, not the server editor. Drafts and the history cache live in private in-memory SQLite connections. The separate onboarding and web gateway tests still exercise server entry.

Open the **CodexMobile-visual-review** workflow artifact (7-day retention):

- **iphone-offline.png**: check the disconnected light-mode setup screen has no chat toolbar above its server action.
- **iphone-history.png** and **iphone-history-over-conversation.png**: check the black Liquid Glass drawer, server title and search control, Recents rows, selected-row highlight, New Session capsule, gear button, and dimmed rounded conversation visible behind the drawer.
- **iphone-settings.png**: check the server status card with its dotted latency chart, the three grouped settings cards, icon colors, dividers and real bundle version footer without extra legacy blocks.
- **iphone-conversation.png** and **iphone-conversation-scrolled.png**: check the three floating top controls, date header, plain-canvas transcript, heading and numbered-list hierarchy, circular jump-to-latest glass button and floating composer capsule.
- **iphone-composer.png**: check the expanded draft, enabled circular send control and keyboard clearance with blurred transcript content behind the glass composer.
- **iphone-attachments.png**: check the native plus menu exposes camera, photos, files, model, reasoning effort, skills, prompts, permissions and hide-keyboard actions.
- **iphone-permissions.png**: check the execution policy sheet opens from the plus menu and reports the current host policy.
- **ipad-split.png**: check the persistent drawer and conversation split, selected row, readable transcript and centered composer in landscape.

The job fails if a selected test, device pair or required screenshot is missing. A partial artifact for diagnosis is not a pass. Only the named mock screenshots are copied to the upload folder. Reviewers must still inspect the pixels: geometry checks do not establish visual quality or verify real-device rendering, production authentication, native Bridge traffic or signed installation. The normal manual gateway suite excludes these opt-in methods.


## Post–Build 15 release review

App Store or SideStore compatibility is not established by typing, images, or screenshots in a desktop browser. For `[ios-audit]` CI runs, the installable artifact is disabled. Review downloaded, named iOS 26 screenshots in addition to test assertions; a green build alone does not clear the gate.

- In disconnected native mode there is no chat toolbar above the connection action. A paired Web session outranks a stale native-mode preference with no saved native profile.
- With an active native conversation, history can open by button and swipe. The leading label and all dock controls remain in the safe area. Tapping Close History returns to the unchanged conversation. Inspect the iPhone (portrait) and iPad (landscape) screenshots against the navigation and content reference before proposing a package.
- WebKit cold relaunch validates the cookie, model catalog, and App-only style rendered on the approved main document. The fixture is local; no actual browser cookies or server credentials are uploaded.
- Native smoke checks existing history, a mock model turn, the file/photo choices, visibility of dictation and the execution policy panel above the software keyboard. They are not a test of iPhone microphone permissions, an offline recognizer, the photo/file import from the user's device, or real OpenAI/OpenCode responses.
- Collect these gaps explicitly. Do not label a package ready if the current scope still depends on an unverified pathway. Physical device verification is separate and only available when a suitable device is connected.
