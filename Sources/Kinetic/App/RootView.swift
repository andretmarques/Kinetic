import KineticDomain
import KineticInfrastructure
import SwiftUI

private extension SettingsSection {
    var symbol: String {
        switch self {
        case .pointer: "cursorarrow.motionlines"
        case .scrolling: "arrow.up.and.down"
        case .buttons: "computermouse"
        case .keyboard: "keyboard"
        case .general: "gearshape"
        }
    }

    var editsMouse: Bool {
        self == .pointer || self == .scrolling || self == .buttons
    }
}

/// Where General's row draws the update icon.
private struct UpdateIconKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = nextValue() ?? value }
}

struct RootView: View {
    @Environment(SettingsStore.self) private var store
    @Environment(UpdateMonitor.self) private var updates
    @State private var updatesRequest = 0
    @State private var hasStarted = false

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, id: \.self, selection: sectionBinding) { section in
                HStack {
                    Label(section.rawValue, systemImage: section.symbol)
                    if section == .general, updates.release != nil {
                        Spacer()
                        // The row draws the icon so it follows the selection tint; the button sits over it.
                        Image(systemName: "arrow.down.circle")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                            .anchorPreference(key: UpdateIconKey.self, value: .bounds) { $0 }
                    }
                }
                .tag(section)
            }
            // Drawn over the list: Tab treats a macOS list as one stop and skips buttons in its rows.
            .overlayPreferenceValue(UpdateIconKey.self) { icon in
                if let icon {
                    GeometryReader { list in
                        updateButton(size: list[icon].size)
                            .position(x: list[icon].midX, y: list[icon].midY)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 220)
            .safeAreaInset(edge: .bottom) {
                AgentStatusPill()
                    .padding(10)
            }
        } detail: {
            VStack(spacing: 0) {
                AgentProblemBanner()
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                if store.state.section?.editsMouse ?? true {
                    MouseDevicePicker()
                }
            }
        }
        .sheet(isPresented: onboardingBinding) {
            OnboardingView()
                .environment(store)
        }
        .alert("Kinetic", isPresented: alertBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.state.alertMessage ?? "")
        }
        .onAppear {
            guard !hasStarted else { return }
            hasStarted = true
            store.send(.started)
        }
    }

    private func updateButton(size: CGSize) -> some View {
        Button {
            sectionBinding.wrappedValue = .general
            updatesRequest += 1
        } label: {
            Color.clear
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .contentShape(.focusEffect, Circle())
        .help("Update available")
        .accessibilityLabel("Update available")
        .accessibilityHint("Show Updates in General")
    }

    @ViewBuilder
    private var detail: some View {
        switch store.state.section ?? .pointer {
        case .pointer: PointerView()
        case .scrolling: ScrollingView()
        case .buttons: ButtonsView()
        case .keyboard: KeyboardView()
        case .general: GeneralView(updatesRequest: $updatesRequest)
        }
    }

    private var sectionBinding: Binding<SettingsSection?> {
        store.binding(\.section) { .selectSection($0, now: ProcessInfo.processInfo.systemUptime) }
    }

    private var onboardingBinding: Binding<Bool> {
        store.binding(\.isOnboardingPresented) { _ in .onboardingDismissed }
    }

    private var alertBinding: Binding<Bool> {
        store.binding({ $0.alertMessage != nil }) { _ in .alertDismissed }
    }
}
