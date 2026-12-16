import KineticDomain
import SwiftUI

struct MouseProfileBanner: View {
    @Environment(SettingsStore.self) private var store

    var showsActiveProfile = false

    var body: some View {
        let state = store.state
        if showsActiveProfile {
            let profile = state.liveProfile
            Section {
                Text("Scrolling and buttons: \(profile.title)")
                    .font(.callout)
                if let reason = profile.reason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if profile.key != nil {
                    Button("Open active profile") { store.send(.openProfile()) }
                }
            }
        }
        if state.selectedMouseKey != KineticConfig.allMiceKey {
            Section {
                if state.config.mice[state.selectedMouseKey] == nil {
                    Label(
                        "This mouse follows “All Mice”. Changing anything here gives it its own pointer, scrolling and button settings.",
                        systemImage: "link"
                    )
                    .font(.callout)
                } else {
                    HStack {
                        Label("This mouse has its own pointer, scrolling and button settings.", systemImage: "link.badge.plus")
                            .font(.callout)
                        Spacer()
                        Button("Follow “All Mice”") {
                            store.send(.edit(.removeMouseProfile(state.selectedMouseKey)))
                        }
                    }
                }
                if !showsActiveProfile, let reason = state.config.mouseProfileUse(devices: state.status.devices).reason {
                    Label("Scrolling and buttons use “All Mice”. \(reason)", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }
}
