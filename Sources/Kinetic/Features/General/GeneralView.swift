import KineticDomain
import KineticInfrastructure
import SwiftUI

struct GeneralView: View {
    @Binding var updatesRequest: Int
    @Environment(SettingsStore.self) private var store
    @Environment(UpdateMonitor.self) private var updates
    @State private var isConfirmingReset = false
    @FocusState private var updateActionFocused: Bool

    var body: some View {
        ScrollViewReader { reader in
            Form {
                agentSection
                permissionsSection
                devicesSection
                settingsFileSection
                updatesSection
            }
            .formStyle(.grouped)
            .onChange(of: updatesRequest, initial: true) {
                guard updatesRequest != 0 else { return }
                reader.scrollTo("updates", anchor: .top)
                updateActionFocused = updates.release != nil
                updatesRequest = 0
            }
        }
        .navigationTitle("General")
        .confirmationDialog("Reset all Kinetic settings?", isPresented: $isConfirmingReset) {
            Button("Reset", role: .destructive) {
                store.send(.resetToDefaults)
            }
        } message: {
            Text("This removes every mouse profile, button mapping and keyboard setting. You can't undo it, but you can Export first.")
        }
    }

    private var agentSection: some View {
        Section {
            LabeledContent("Status") {
                HStack(spacing: 8) {
                    Circle()
                        .fill(store.state.agentRunning ? .green : .red)
                        .frame(width: 8, height: 8)
                    Text(store.state.agentRunning ? "Running" : "Not running")
                    Button(store.state.agentRunning ? "Restart" : "Start") {
                        store.send(.restartAgent)
                    }
                }
            }
            Toggle(
                "Keep Kinetic on, including after login",
                isOn: store.binding(\.isAgentEnabled) { .setAgentEnabled($0) }
            )
            Toggle(
                "Pause all changes",
                isOn: store.edit(\.config.paused) { .setPaused($0) }
            )
            Toggle(
                "Show menu bar icon",
                isOn: store.edit(\.config.showMenuBarIcon) { .setShowMenuBarIcon($0) }
            )
        } header: {
            Text("Kinetic Agent")
        } footer: {
            Text("Turning Kinetic off or pausing it puts your mouse and keyboard back to how macOS has them. Hiding the menu bar icon uses less memory, because its interface never loads.")
                .foregroundStyle(.secondary)
        }
    }

    private var permissionsSection: some View {
        let state = store.state
        let allGranted = state.accessibilityGranted && state.inputMonitoringGranted

        return Section("Kinetic Agent's permissions") {
            PermissionRow(
                title: "Accessibility",
                isGranted: state.accessibilityGranted,
                reason: "Lets it trigger actions like Mission Control."
            ) {
                store.send(.requestPermission(.accessibility))
            }
            PermissionRow(
                title: "Input Monitoring",
                isGranted: state.inputMonitoringGranted,
                reason: "Lets it see scroll, button and F-key events."
            ) {
                store.send(.requestPermission(.inputMonitoring))
            }
            LabeledContent("Event handling", value: state.isListening ? "Active" : "Not active")
        }
        .task(id: allGranted) {
            guard !allGranted else { return }
            while !Task.isCancelled {
                store.send(.checkStatus)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var devicesSection: some View {
        Section {
            if store.state.status.devices.isEmpty {
                Text("No devices reported yet.")
                    .foregroundStyle(.secondary)
            }
            ForEach(store.state.status.devices) { device in
                DeviceRow(device: device)
            }
        } header: {
            Text("Devices")
        } footer: {
            Text("Some keyboards, mice and wireless receivers report themselves as both. Turn off whichever one yours isn't.")
                .foregroundStyle(.secondary)
        }
    }

    private var settingsFileSection: some View {
        Section("Settings file") {
            HStack {
                Button("Export…") {
                    store.send(.exportSettings)
                }
                Button("Import…") {
                    store.send(.importSettings)
                }
                Spacer()
                Button("Reset to Defaults…", role: .destructive) {
                    isConfirmingReset = true
                }
            }
            Button("Show setup again") {
                store.send(.presentOnboarding)
            }
        }
    }

    private var updatesSection: some View {
        Section {
            LabeledContent("Installed version", value: updates.installed)
                .id("updates")
            Button("Check for Updates") {
                updates.checkNow()
            }
            .disabled(!updates.hasKnownInstalledVersion || updates.isChecking || updates.isInstalling)

            if updates.isChecking {
                Text("Checking…")
                    .foregroundStyle(.secondary)
            }
            switch updates.result {
            case .idle:
                EmptyView()
            case .current:
                Text("Kinetic is up to date.")
                    .foregroundStyle(.secondary)
            case .available(let release):
                availableRows(release, failed: false)
            case .installFailed(let release):
                availableRows(release, failed: true)
            case .installing(let release):
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Installing Kinetic \(release.tag)…")
                }
            case .failed:
                Text("Couldn’t check for updates. Try again.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Updates")
        } footer: {
            Group {
                if updates.hasKnownInstalledVersion {
                    Text("Settings checks GitHub once a day while open. Kinetic installs an update only when you choose Install and Relaunch.")
                } else {
                    Text("Kinetic can’t check for updates because the installed version is unknown.")
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func availableRows(_ release: UpdateCheck.Release, failed: Bool) -> some View {
        Text("Kinetic \(release.tag) is available.")
            .foregroundStyle(.secondary)
        if failed {
            Text("Couldn’t install the update. Try again, or download it from GitHub.")
                .foregroundStyle(.secondary)
        }
        if updates.canInstall {
            Button("Install and Relaunch") {
                updates.install()
            }
            .disabled(updates.isChecking)
            .focused($updateActionFocused)
            Link("View Release on GitHub", destination: release.url)
        } else {
            Text("Kinetic can’t replace itself in this folder. Move it to Applications, or download the update from GitHub.")
                .foregroundStyle(.secondary)
            Link("View Release on GitHub", destination: release.url)
                .focused($updateActionFocused)
        }
    }
}

private struct DeviceRow: View {
    @Environment(SettingsStore.self) private var store
    let device: DeviceInfo

    var body: some View {
        if device.isBuiltIn {
            LabeledContent {
                Text("Built-in")
                    .foregroundStyle(.secondary)
            } label: {
                Label(device.name, systemImage: symbol)
            }
        } else {
            let key = device.key
            Toggle(
                isOn: store.edit({ !$0.config.hiddenDevices.contains(key) }) {
                    .setDeviceHidden(key: key, !$0)
                }
            ) {
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(device.name)
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: symbol)
                }
            }
        }
    }

    private var symbol: String {
        device.kind == .mouse ? "computermouse" : "keyboard"
    }

    private var detail: String {
        let kind = device.kind == .mouse ? "Mouse" : "Keyboard"
        let ids = String(format: "%04X:%04X", device.vendorID, device.productID)
        guard device.isCompound else { return "\(kind) · \(ids)" }
        return "\(kind) · \(ids) · also reports as a \(device.kind == .mouse ? "keyboard" : "mouse")"
    }
}

private struct PermissionRow: View {
    let title: String
    let isGranted: Bool
    let reason: String
    let onOpenSettings: () -> Void

    var body: some View {
        HStack {
            Image(systemName: isGranted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isGranted ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !isGranted {
                Button("Open System Settings", action: onOpenSettings)
            }
        }
        .animation(.smooth, value: isGranted)
    }
}
