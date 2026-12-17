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
        let loaded = try? repository.loadSnapshot(quarantineCorruption: true)
        let snapshot = loaded ?? ConfigSnapshot()
        let store = SettingsStore(
            initialState: SettingsState(config: snapshot.config, status: repository.loadStatus(),
                                        history: snapshot.history, configAvailable: loaded != nil)
        )
        let effects = SettingsEffectHandler(store: store, repository: repository)
        store.effectHandler = { effects.handle($0) }
        _store = State(initialValue: store)
        _effects = State(initialValue: effects)
        let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        _updates = State(initialValue: UpdateMonitor(installed: installed ?? "Unknown"))
    }

    var body: some Scene {
        Window("Kinetic", id: "main") {
            RootView()
                .environment(store)
                .environment(updates)
                .onAppear { updates.start() }
                .onDisappear { updates.stop() }
                .frame(minWidth: 760, minHeight: 520)
                .onAppear { appDelegate.deferTermination = effects.deferTermination }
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
    var deferTermination: ((@escaping () -> Void) -> Bool)?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if deferTermination?({ sender.reply(toApplicationShouldTerminate: true) }) == true {
            return .terminateLater
        }
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
