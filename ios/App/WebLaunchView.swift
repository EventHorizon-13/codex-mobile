import CodexProtocol
import SwiftUI
import WebKit

/// WebKit loads the user's confirmed site with an isolated data store. A
/// local style is applied only to a compatible Codex shell; no message bridge
/// or separate provider configuration is injected.
struct WebLaunchView: View {
    @ObservedObject var model: WorkspaceModel
    @Binding var suggestion: WebSetupLink?
    @AppStorage("useNativeWorkspace") private var native = false
    @AppStorage("lastCodexServer") private var lastNativeServer = ""
    @State private var askedForNativeInThisLaunch = false
    @State private var preferHostedSetup = false
    @State private var pairing: NativePairingRequest?
    @State private var pairingAfterDismiss: NativePairingRequest?
    @StateObject private var web = WebLaunchSession()
    @State private var menu = false
    @State private var address = false
    @State private var forget = false
    @State private var replacement: URL?
    @State private var afterDismiss: URL?
    @State private var blocked = false
    @State private var external: URL?

    var body: some View {
        Group {
            if web.clearing {
                ProgressView("Clearing website data…")
            } else if showingNative {
                WorkspaceView(model: model, returnToWeb: selectWeb)
            } else if let site = web.site {
                website(site)
            } else {
                WebAddressView(current: nil, preferNative: !preferHostedSetup, open: open, native: beginNativeConnection)
            }
        }
        .sheet(isPresented: $address, onDismiss: confirmChange) {
            NavigationStack {
                WebAddressView(current: web.site?.origin, open: open, native: { endpoint in
                    pairingAfterDismiss = NativePairingRequest(endpoint: endpoint)
                    address = false
                })
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { address = false } }
                }
            }
        }
        .sheet(item: $suggestion, onDismiss: confirmChange) { link in
            NavigationStack {
                WebAddressView(current: link.origin, open: open, native: { endpoint in
                    pairingAfterDismiss = NativePairingRequest(endpoint: endpoint)
                    suggestion = nil
                })
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { suggestion = nil } }
                }
            }
        }
        .sheet(item: $pairing) { request in
            ServerEditor(editing: nil, initialAddress: request.endpoint?.absoluteString ?? "") { name, endpoint, token in
                // The owner submits a native enrollment credential for a
                // specific endpoint. Do not export browser cookies or secrets.
                let profile = try model.saveServer(name: name, address: endpoint, token: token, editing: nil)
                showNative(profile)
            }
        }
        .onChange(of: model.state) { state in
            if state == .ready, showingNative, !VisualFixture.enabled, let id = model.server?.id {
                lastNativeServer = id.uuidString
            }
        }
        .alert("Switch websites?", isPresented: Binding(
            get: { replacement != nil }, set: { if !$0 { replacement = nil } }
        ), presenting: replacement) { next in
            Button("Switch and Clear", role: .destructive) {
                selectWeb()
                web.clear(then: next)
            }
            Button("Cancel", role: .cancel) {}
        } message: { next in
            Text("On iOS 16 this removes this app’s local sign-in and drafts for the previous website before opening \(next.absoluteString).")
        }
    }

    private var showingNative: Bool {
        if VisualFixture.enabled || askedForNativeInThisLaunch { return true }
        guard native else { return false }
        // Build 15 persisted a preference even when native onboarding was
        // abandoned. A saved web session takes priority over that dead end.
        return web.site == nil || model.server != nil || model.servers.contains {
            !$0.isRetiredAccount && $0.id.uuidString == lastNativeServer
        }
    }

    private struct NativePairingRequest: Identifiable {
        let id = UUID()
        let endpoint: URL?
    }

    private func beginNativeConnection(_ endpoint: URL?) {
        let matches = model.servers.filter { profile in
            guard !profile.isRetiredAccount else { return false }
            if let endpoint {
                return WebLaunchOrigin.parse(profile.address) == endpoint
            }
            return profile.id.uuidString == lastNativeServer
        }
        let remembered = matches.first { $0.id.uuidString == lastNativeServer }
        if let existing = remembered ?? (matches.count == 1 ? matches.first : nil) {
            showNative(existing)
        } else {
            pairing = NativePairingRequest(endpoint: endpoint)
        }
    }

    private func showNative(_ profile: ServerProfile) {
        askedForNativeInThisLaunch = true
        native = true
        if model.server?.id != profile.id || model.state == .offline { model.switchServer(profile) }
    }

    private func selectWeb() {
        preferHostedSetup = true
        askedForNativeInThisLaunch = false
        native = false
        // Only an explicit switch to Web disconnects the native transport.
        // Preference reconciliation while the setup sheet closes must not
        // cancel a connection already requested by the owner.
        model.switchServer(nil)
    }

    private func confirmChange() {
        if let next = pairingAfterDismiss {
            pairingAfterDismiss = nil
            beginNativeConnection(next.endpoint)
        } else {
            replacement = afterDismiss
            afterDismiss = nil
        }
    }

    private func open(_ url: URL) {
        guard let origin = WebLaunchOrigin.parse(url.absoluteString), !web.clearing else { return }
        address = false
        suggestion = nil
        if #unavailable(iOS 17), let previous = web.site?.origin, previous != origin {
            afterDismiss = origin
            return
        }
        selectWeb()
        web.open(origin)
    }

    private func website(_ site: WebSite) -> some View {
        ZStack {
            if web.failed {
                VStack(spacing: 18) {
                    Image(systemName: "globe").font(.largeTitle)
                    Text("Couldn’t open the website").font(.headline)
                    Text(verbatim: site.origin.absoluteString)
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Retry") { web.open(site.origin) }.buttonStyle(.borderedProminent)
                    Button("Website Options") { menu = true }.foregroundStyle(.primary)
                }
                .padding()
            } else {
                HostedChat(site: site, options: { menu = true }, blocked: { blocked = true },
                           external: { external = $0 }, load: { web.update(site, $0) })
                    .id(site.id)
                    .ignoresSafeArea(.container)
                    .accessibilityAction(named: Text("Website Options")) { menu = true }
                if web.loading {
                    ProgressView().allowsHitTesting(false)
                }
            }
        }
        .confirmationDialog(site.origin.absoluteString, isPresented: $menu, titleVisibility: .visible) {
            Button("Reload Website") { web.open(site.origin) }
            Button("Change Website") { address = true }
            Button("Use Native Mode") { beginNativeConnection(site.origin) }
            Button("Forget Website", role: .destructive) { forget = true }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Forget this website?", isPresented: $forget) {
            Button("Forget Website", role: .destructive) { web.clear(then: nil) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only this app’s local Web sign-in, drafts, and site data for \(site.origin.absoluteString) will be removed. This does not revoke the device on the host.")
        }
        .alert("Open external website?", isPresented: Binding(
            get: { external != nil }, set: { if !$0 { external = nil } }
        ), presenting: external) { target in
            Button("Open in Browser") { UIApplication.shared.open(target, options: [:], completionHandler: nil) }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text(verbatim: (target.host ?? "") + (target.port.map { ":\($0)" } ?? ""))
        }
        .alert("Navigation blocked", isPresented: $blocked) {
            Button("Change Website") { address = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Use the final HTTPS address of your own Web app. Automatic redirects to another site cannot sign you in here.")
        }
    }
}

struct WebSetupLink: Identifiable {
    let id = UUID()
    let origin: URL

    init?(_ url: URL) {
        guard let value = WebLaunchOrigin.link(url) else { return nil }
        origin = value
    }
}

private struct WebSite: Identifiable {
    let id = UUID()
    let origin: URL
    let dataStore: WKWebsiteDataStore
}

@MainActor
private final class WebLaunchSession: ObservableObject {
    enum Load { case loading, ready, failed }
    @Published private(set) var site: WebSite?
    @Published private(set) var clearing = false
    @Published private(set) var loading = true
    @Published private(set) var failed = false

    // Testing uses the same persistent app domain as production, never an
    // unentitled app-group suite. A unique key prefix isolates each fresh run.
    private let defaults = UserDefaults.standard
    private let selected: String
    private let profiles: String
    private let erasing: String

    init() {
        var prefix = "hostedWeb."
        #if DEBUG && targetEnvironment(simulator)
        let process = ProcessInfo.processInfo
        if process.arguments.contains("--codex-web-shell-test"),
           process.environment["CODEX_UI_TEST_GATEWAY"] == "1",
           let raw = process.environment["CODEX_WEB_TEST_SUITE"], let run = UUID(uuidString: raw) {
            prefix += "test." + run.uuidString + "."
        }
        #endif
        selected = prefix + "selected"
        profiles = prefix + "stores"
        erasing = prefix + "erasing"
        guard let value = defaults.string(forKey: selected),
              let origin = WebLaunchOrigin.parse(value), origin.absoluteString == value else { return }
        if defaults.bool(forKey: erasing) {
            wipe(WebSite(origin: origin, dataStore: store(for: origin)), then: nil)
        } else {
            open(origin)
        }
    }

    private func store(for origin: URL) -> WKWebsiteDataStore {
        if #available(iOS 17, *) {
            var stores = defaults.dictionary(forKey: profiles) as? [String: String] ?? [:]
            let key = origin.absoluteString
            if let raw = stores[key], let id = UUID(uuidString: raw) {
                return WKWebsiteDataStore(forIdentifier: id)
            }
            let id = UUID()
            stores[key] = id.uuidString
            defaults.set(stores, forKey: profiles)
            return WKWebsiteDataStore(forIdentifier: id)
        }
        // The only persistent WebKit surface in the app on iOS 16.
        // HTML/LaTeX/Mermaid previews use a separate nonpersistent store.
        return .default()
    }

    func open(_ origin: URL) {
        guard !clearing else { return }
        loading = true
        failed = false
        site = WebSite(origin: origin, dataStore: store(for: origin))
        defaults.set(origin.absoluteString, forKey: selected)
    }

    func update(_ source: WebSite, _ status: Load) {
        guard source.id == site?.id else { return }
        loading = status == .loading
        failed = status == .failed
    }

    func clear(then next: URL?) {
        guard let site, !clearing else { return }
        wipe(site, then: next)
    }

    private func wipe(_ old: WebSite, then next: URL?) {
        defaults.set(true, forKey: erasing)
        clearing = true
        site = nil
        Task {
            await Task.yield()
            let types = WKWebsiteDataStore.allWebsiteDataTypes()
            if #available(iOS 17, *) {
                await old.dataStore.removeData(ofTypes: types, modifiedSince: .distantPast)
                var stores = defaults.dictionary(forKey: profiles) as? [String: String] ?? [:]
                stores[old.origin.absoluteString] = nil
                defaults.set(stores, forKey: profiles)
            } else {
                let records = await old.dataStore.dataRecords(ofTypes: types)
                await old.dataStore.removeData(ofTypes: types, for: records.filter {
                    WebLaunchOrigin.owns(record: $0.displayName, origin: old.origin)
                })
            }
            defaults.removeObject(forKey: selected)
            defaults.removeObject(forKey: erasing)
            clearing = false
            if let next { open(next) }
        }
    }
}

private struct HostedChat: UIViewRepresentable {
    let site: WebSite
    let options: () -> Void
    let blocked: () -> Void
    let external: (URL) -> Void
    let load: (WebLaunchSession.Load) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private static func appearanceScript(for origin: URL) -> WKUserScript? {
        let names = ["hosted-chat", "conversation"]
        let sheets = names.compactMap { name -> String? in
            guard let file = Bundle.main.url(forResource: name, withExtension: "css", subdirectory: "HostedAppearance") else { return nil }
            return try? String(contentsOf: file, encoding: .utf8)
        }
        guard sheets.count == names.count,
              let data = try? JSONEncoder().encode([origin.absoluteString, sheets.joined(separator: "\n")]),
              let arguments = String(data: data, encoding: .utf8) else { return nil }
        // Use only structural shell selectors. Do not read chat content, move
        // elements or replace the site's click, swipe or authentication logic.
        let source = """
        (() => {
          const [approved, rules] = \(arguments);
          if (location.origin !== new URL(approved).origin ||
              !document.querySelector('#drawer #drawer-projects') ||
              !document.querySelector('#drawer-overlay') ||
              !document.querySelector('#header #menu-btn') ||
              !document.querySelector('#messages') ||
              !document.querySelector('#msg-input-container')) return;
          const style = document.createElement('style');
          style.textContent = rules;
          document.head.appendChild(style);
          document.documentElement.dataset.codexMobileAppearance = 'v1';
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentEnd,
                            forMainFrameOnly: true, in: .defaultClient)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = site.dataStore
        config.allowsInlineMediaPlayback = true
        if let appearance = Self.appearanceScript(for: site.origin) {
            config.userContentController.addUserScript(appearance)
        }
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.allowsLinkPreview = false
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.options(_:)))
        hold.numberOfTouchesRequired = 2
        hold.minimumPressDuration = 0.65
        hold.delegate = context.coordinator
        view.addGestureRecognizer(hold)
        view.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: NSLocalizedString("Website Options", comment: ""),
                                        target: context.coordinator, selector: #selector(Coordinator.accessibleOptions))
        ]
        view.load(URLRequest(url: site.origin, timeoutInterval: 35))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        // Theme, focus, keyboard and rotation updates must never reload chat.
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.close()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, UIGestureRecognizerDelegate {
        private let page: HostedChat
        private var active = true
        private var loaded = false
        private var panel: UIAlertController?
        private var answer: CheckedContinuation<String?, Never>?

        init(_ page: HostedChat) { self.page = page }

        func close() {
            active = false
            panel?.dismiss(animated: false)
            finish(nil)
        }

        @objc func options(_ recognizer: UILongPressGestureRecognizer) {
            if active, recognizer.state == .began {
                recognizer.view?.endEditing(true)
                page.options()
            }
        }

        @objc func accessibleOptions() -> Bool {
            guard active else { return false }
            page.options()
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard active else { return .cancel }
            let main = action.targetFrame?.isMainFrame ?? true
            let tap = main && action.sourceFrame.isMainFrame && action.navigationType == .linkActivated
                && action.request.httpMethod == "GET"
            let url = action.request.url
            if !main, url?.absoluteString == "about:blank" || url?.absoluteString == "about:srcdoc" { return .allow }
            switch WebLaunchOrigin.route(url, origin: page.site.origin, userTap: tap) {
            case .inside:
                return .allow
            case .external:
                if let url { page.external(url) }
            case .blocked:
                if main { deny() }
            }
            return .cancel
        }

        func webView(_ view: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard active, WebLaunchOrigin.route(response.response.url, origin: page.site.origin, userTap: false) == .inside else {
                if active && response.isForMainFrame { deny() }
                return .cancel
            }
            if response.isForMainFrame && (!response.canShowMIMEType || ((response.response as? HTTPURLResponse)?.statusCode ?? 200) >= 400) {
                page.load(.failed)
                return .cancel
            }
            return .allow
        }

        private func deny() {
            if !loaded { page.load(.failed) }
            page.blocked()
        }

        func webView(_ view: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            // Same-origin target="_blank" stays inside this profile, in place.
            if active, action.targetFrame == nil, action.sourceFrame.isMainFrame,
               action.request.httpMethod == "GET",
               WebLaunchOrigin.route(action.request.url, origin: page.site.origin, userTap: false) == .inside {
                view.load(action.request)
            }
            return nil
        }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            guard active else { return }
            loaded = true
            page.load(.ready)
        }

        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            errorDuringNavigation(error)
        }

        func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            errorDuringNavigation(error)
        }

        private func errorDuringNavigation(_ error: Error) {
            guard active, (error as? URLError)?.code != .cancelled else { return }
            page.load(.failed)
        }

        func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
            if active { page.load(.failed) }
        }

        // Preserve the site's own user prompts; never inject JS, return stored
        // credentials, or grant camera/microphone permissions on its behalf.
        func webView(_ view: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo) async {
            _ = await dialog(view, frame: frame, message: message, cancel: false)
        }

        func webView(_ view: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo) async -> Bool {
            await dialog(view, frame: frame, message: message, cancel: true) != nil
        }

        func webView(_ view: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                     defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
            await dialog(view, frame: frame, message: prompt, cancel: true, initial: defaultText ?? "")
        }

        private func dialog(_ view: WKWebView, frame: WKFrameInfo, message: String, cancel: Bool,
                            initial: String? = nil) async -> String? {
            guard active, answer == nil, frame.isMainFrame,
                  WebLaunchOrigin.route(frame.request.url, origin: page.site.origin, userTap: false) == .inside,
                  let presenter = view.window?.rootViewController, presenter.presentedViewController == nil else { return nil }
            let alert = UIAlertController(title: page.site.origin.absoluteString, message: message, preferredStyle: .alert)
            if let initial { alert.addTextField { $0.text = initial } }
            if cancel {
                alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel) { [weak self] _ in
                    self?.finish(nil)
                })
            }
            alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default) { [weak self] _ in
                self?.finish(self?.panel?.textFields?.first?.text ?? "")
            })
            panel = alert
            return await withCheckedContinuation { continuation in
                answer = continuation
                presenter.present(alert, animated: true)
            }
        }

        private func finish(_ value: String?) {
            panel = nil
            answer?.resume(returning: value)
            answer = nil
        }
    }
}
