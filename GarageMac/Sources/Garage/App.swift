import Darwin
import SwiftUI

@main struct GarageApp: App {
  @StateObject var store = Store()
  private let installedPath = Bundle.main.bundleURL

  // A self-update must wait until the final Codex answer is on disk.
  @MainActor private func restartIfUpdated() {
    #if !GARAGE_DEV
    guard store.sessions.isEmpty, !store.busy, !store.syncing, !store.presentingSheet,
      store.loaded, store.saveError == nil, NSApp.modalWindow == nil,
      let current = Bundle.main.object(forInfoDictionaryKey: "GarageRevision") as? String,
      let next = NSDictionary(contentsOf: installedPath.appendingPathComponent("Contents/Info.plist")),
      next["CFBundleIdentifier"] as? String == "com.sesh11.GarageMac",
      let revision = next["GarageRevision"] as? String, revision != current,
      let request = try? String(contentsOf: installedPath.deletingLastPathComponent()
        .appendingPathComponent("restart-revision"), encoding: .utf8), request == revision
    else { return }
    let launcher = Process()
    launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
    launcher.arguments = ["-c", #"while kill -0 "$1" 2>/dev/null; do sleep 0.3; done; exec /usr/bin/open "$2""#,
                          "garage-restart", String(getpid()), installedPath.path]
    do {
      try launcher.run()
      NSApp.terminate(nil)
    } catch { store.error = "Update installed. Reopen Garage to finish." }
    #endif
  }

  init() {
    signal(SIGPIPE, SIG_IGN)
    umask(0o077)
    NSApplication.shared.setActivationPolicy(.regular)
  }
  var body: some Scene {
    Window(AppIdentity.name + " " + AppIdentity.version, id: "workspace") {
      Workspace().environmentObject(store)
        .frame(minWidth: 1030, minHeight: 670)
        .tint(ink)
        .task {
          NSApp.activate(ignoringOtherApps: true)
          store.refresh(discover: true)
          while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(25))
            if !Task.isCancelled && store.review == nil {
              restartIfUpdated()
              store.refresh()
            }
          }
        }
    }
    .windowStyle(.hiddenTitleBar)
    .defaultSize(width: 1240, height: 810)
    .commands {
      CommandGroup(replacing: .newItem) {
        Button("New Chat") { store.newRequest() }.keyboardShortcut("n")
          .disabled(!store.available || store.presentingSheet)
        Button("New Project…") { store.projectEditor = .create }.keyboardShortcut(
          "n", modifiers: [.command, .shift]
        )
        .disabled(store.presentingSheet)
        Button("Open Folder…") { store.addFolder(replace: false) }.keyboardShortcut("o")
          .disabled(store.presentingSheet)
      }
      CommandGroup(after: .sidebar) {
        Button("Toggle Inspector") { store.inspector.toggle() }.keyboardShortcut(
          "i", modifiers: [.command, .option])
        Button("Refresh Garage") { store.refresh(discover: true) }.keyboardShortcut("r")
          .disabled(store.presentingSheet)
      }
      CommandGroup(replacing: .appSettings) {
        Button("Settings…") { store.connections = true }.keyboardShortcut(",").disabled(
          store.presentingSheet)
      }
    }
  }
}
