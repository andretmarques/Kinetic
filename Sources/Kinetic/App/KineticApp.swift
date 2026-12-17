import AppKit
import KineticDomain
import KineticInfrastructure
import SwiftUI

@main
struct KineticApp: App {
    @NSApplicationDelegateAdaptor(KineticAppDelegate.self) private var appDelegate
    @State private var store: SettingsStore
    @State private var effects: SettingsEffectHandler
    @State private var updates: UpdateMonitor

    init() {
        let repository = ConfigRepository()
        let store = SettingsStore(
            initialState: SettingsState(config: repository.loadConfig(), status: repository.loadStatus())
        )
        let effects = SettingsEffectHandler(store: store, repository: repository)
        store.effectHandler = { effects.handle($0) }
        _store = State(initialValue: store)
        _effects = State(initialValue: effects)
        let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let updates = UpdateMonitor(installed: installed ?? "Unknown") {
            await effects.relaunchAfterUpdate()
        }
        effects.isInstalling = { updates.isInstalling }
        _updates = State(initialValue: updates)
    }

    var body: some Scene {
        Window("Kinetic", id: "main") {
            RootView()
                .environment(store)
                .environment(updates)
                .onAppear {
                    appDelegate.updates = updates
                    updates.start()
                }
                .onDisappear { updates.stop() }
                .frame(minWidth: 760, minHeight: 520)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 860, height: 620)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("Re-apply Settings") {
                    store.send(.reapply)
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }
    }
}

final class KineticAppDelegate: NSObject, NSApplicationDelegate {
    weak var updates: UpdateMonitor?

    /// Quitting cancels an install that hasn't swapped the app, and waits for one that has.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let updates, updates.isInstalling else { return .terminateNow }
        Task {
            await updates.finishBeforeQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
