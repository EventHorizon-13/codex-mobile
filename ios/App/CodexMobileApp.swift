import LocalAuthentication
import SwiftUI

@main
struct CodexMobileApp: App {
    @StateObject private var model = WorkspaceModel()
    @Environment(\.scenePhase) private var phase
    @AppStorage("theme") private var theme = "system"
    @AppStorage("accent") private var accent = "blue"
    @AppStorage("appLock") private var appLock = false
    @State private var unlocked = false
    @State private var authenticating = false
    @State private var lockError: String?

    var body: some Scene {
        WindowGroup {
            Group {
                if appLock && !unlocked {
                    VStack(spacing: 20) {
                        Image(systemName: "lock.shield").font(.largeTitle)
                        Text("Codex Mobile Is Locked").font(.title2.weight(.semibold))
                        Button("Unlock", action: unlock)
                            .buttonStyle(.borderedProminent)
                            .disabled(authenticating)
                        if let lockError { Text(lockError).foregroundStyle(.secondary) }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemBackground))
                } else {
                    WorkspaceView(model: model)
                }
            }
            .preferredColorScheme(theme == "system" ? nil : theme == "light" ? .light : .dark)
            .tint(accent == "purple" ? .purple : accent == "teal" ? .teal : .blue)
            .onChange(of: phase) { newPhase in
                model.setForeground(newPhase == .active)
                if newPhase == .background { unlocked = false }
            }
            .onChange(of: appLock) { enabled in
                if enabled { unlocked = true }
            }
        }
    }

    private func unlock() {
        let context = LAContext()
        authenticating = true
        lockError = nil
        Task { @MainActor in
            defer { authenticating = false }
            do {
                let allowed = try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                               localizedReason: "Unlock Codex Mobile")
                if phase == .active { unlocked = allowed }
            } catch { lockError = error.localizedDescription }
        }
    }
}
