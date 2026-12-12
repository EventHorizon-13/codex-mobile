# Opt-in simulator visual review

Push gating: only the **feature/native-ios** branch, and only a HEAD commit whose subject begins with **[ios-visual] ** (brackets, followed by one ASCII space, then a description). Example:

    [ios-visual] Check conversation and landscape split layout

The push must also match the existing Native iOS path filter, such as a change to ios/ or the workflow file. An empty commit alone will not trigger this workflow. The marked push skips device packaging. Ordinary pushes still build their IPA as before and never start this simulator job. No default-branch workflow dispatch, signing identity, actual account, Codex installation or API key is needed.

The GitHub-hosted macOS runner prepares a Debug build-for-testing once. It then uses test-without-building for each of two named XCTest methods, on an iPhone and an iPad from one iOS 26 runtime. Tests use the local Node fixture only, with a fixed Chinese conversation, code block and synthetic credential. The message is typed but **not sent**. No simulated evidence is checked into the source tree.

This suite boots a single memory-only profile at `http://localhost:49162`. Only a Debug simulator with both the gateway and visual-review flags and matching environment switches can use this bootstrap. It exercises normal mock enrollment, Socket.IO and list/history requests, not the server editor. Drafts and the history cache live in private in-memory SQLite connections. The separate onboarding and web gateway tests still exercise server entry.

Open the **CodexMobile-visual-review** workflow artifact (7-day retention):

- **iphone-history.png**: check the opened history drawer and its tappable mock thread.
- **iphone-conversation.png**: check title truncation, code readability, copy/wrap controls and the final line above the composer.
- **iphone-composer.png**: check that the editable draft, model controls and Send remain above the software keyboard.
- **ipad-split.png**: check the selected thread on the left and readable content on the right, in landscape, without overlap.

The job fails if a selected test, device pair or required screenshot is missing. A partial artifact for diagnosis is not a pass. Only the named mock screenshots are copied to the upload folder. Reviewers must still inspect the pixels: geometry checks do not establish visual quality or verify real-device rendering, production authentication, native Bridge traffic or signed installation. The normal manual gateway suite excludes these opt-in methods.
