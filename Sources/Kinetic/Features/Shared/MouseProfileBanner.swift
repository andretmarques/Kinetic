import KineticDomain
import SwiftUI

struct MouseProfileBanner: View {
    @Environment(SettingsStore.self) private var store
    var showsActiveScope = false

    var body: some View {
        let state = store.state
        if showsActiveScope && state.isListening && !state.config.paused {
            let active = state.activeMouseKey
            let name = state.externalMice.first { $0.key == active }?.name ?? "All Mice"
            Section {
                LabeledContent {
                    if active == state.selectedMouseKey {
                        Text(name)
                    } else {
                        Button(name) { store.send(.selectMouse(active)) }
                            .help("Edit the profile currently used for scrolling and buttons")
                    }
                } label: {
                    Label("Active for scrolling and buttons", systemImage: "computermouse")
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
                if state.externalMice.count > 1 {
                    Label(
                        "With more than one mouse connected, scrolling and buttons use “All Mice”, because macOS doesn't say which mouse an event came from. Pointer speed still applies per mouse.",
                        systemImage: "info.circle"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }
}
