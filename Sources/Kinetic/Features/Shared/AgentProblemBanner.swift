import KineticDomain
import SwiftUI

struct AgentProblemBanner: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        let banner = store.state.banner
        if let message = banner?.message ?? store.state.actionGuidance {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.callout)
                    .lineLimit(banner == nil ? nil : 2)
                    .fixedSize(horizontal: false, vertical: banner == nil)
                Spacer()
                if let banner, banner != .startupOff(.notRegistered) {
                    Button(banner.actionTitle) {
                        store.send(banner.intent)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.orange.opacity(0.12))
        }
    }
}

private extension SettingsBanner {
    var message: String {
        switch self {
        case .turnedOff: "Kinetic is turned off, so your mouse and keyboard are as macOS has them."
        case .startupOff(.enabled): "Kinetic’s startup setting is off. Its login item is still enabled."
        case .startupOff(.requiresApproval): "Kinetic’s startup setting is off. Its login item needs approval."
        case .startupOff(.notRegistered): "Kinetic Agent is running. Startup is off."
        case .startupOff(.unavailable): "Kinetic’s startup setting is off. Login item status is unavailable."
        case .needsLoginItemApproval: "Kinetic Agent is turned off in Login Items, so nothing is being applied."
        case .notRunning: "Kinetic Agent isn't running, so nothing is being applied."
        case .needsPermissions: "Kinetic Agent still needs permission before mouse buttons, scrolling and F-keys work."
        }
    }

    var actionTitle: String {
        switch self {
        case .turnedOff: "Turn On"
        case .startupOff, .needsLoginItemApproval: "Open Login Items"
        case .notRunning: "Start Agent"
        case .needsPermissions: "Show Me"
        }
    }

    var intent: SettingsIntent {
        switch self {
        case .turnedOff: .setAgentEnabled(true)
        case .startupOff, .needsLoginItemApproval: .openLoginItems
        case .notRunning: .restartAgent
        case .needsPermissions: .presentOnboarding
        }
    }
}
