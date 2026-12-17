import KineticDomain
import SwiftUI

struct ButtonsView: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        let state = store.state

        Form {
            MouseProfileBanner(showsActiveProfile: true)

            Section {
                if let warning = state.buttonTestCancellationMessage {
                    Text(warning)
                } else {
                    if let test = state.buttonTest, let action = state.buttonTestAction {
                        testStatus(test, action: action)
                    }
                    if state.isIdentifyingButtons {
                        PressPrompt(button: state.highlightedButton, isListening: state.isListening)
                    } else if state.buttonTest == nil {
                        Text("Button identification and tests need Kinetic Agent to be active.")
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                if state.isIdentifyingButtons, state.buttonTestCancellationMessage == nil {
                    Text("Press a remappable button to identify it without running its action.")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                ForEach(state.buttonRows, id: \.self) { button in
                    let mouse = state.selectedMouseKey
                    let displayedAction = state.mouse.buttons[String(button)]
                    ButtonRow(
                        button: button,
                        action: actionBinding(for: button),
                        isHighlighted: state.highlightedButton == button,
                        displayedAction: displayedAction,
                        canTest: state.canTestButton(button)
                    ) { action in
                        store.send(.testButton(mouse: mouse, button: button, expected: action,
                                               id: UUID(), now: DispatchTime.now().uptimeNanoseconds))
                    }
                }
            } header: {
                Text("Buttons")
            } footer: {
                Text("Left and right buttons can't be remapped. Default keeps the button’s usual behavior. Test runs this action now in the frontmost app.")
                    .foregroundStyle(.secondary)
                if state.isIdentifyingButtons, state.buttonTest?.phase.isSettled != false,
                   !state.buttonRows.contains(where: state.canTestButton) {
                    Text(state.config.paused ? "Resume Kinetic to test a binding."
                         : "Testing requires a saved assignment and a connection to Kinetic Agent.")
                        .foregroundStyle(.secondary)
                }
            }

            if usesDesktopNumberAction, store.state.actionGuidance == nil {
                Section {
                    Label(
                        "Check the “Switch to Desktop” shortcuts in \(ActionFailure.missionControlPath).",
                        systemImage: "info.circle"
                    )
                    .font(.callout)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Buttons")
        .onChange(of: testAnnouncement) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
        .onAppear {
            store.send(.buttonsScreenAppeared)
        }
        .onDisappear {
            store.send(.buttonsScreenDisappeared)
        }
    }

    private var testAnnouncement: String? {
        let state = store.state
        if let warning = state.buttonTestCancellationMessage { return warning }
        guard let test = state.buttonTest, let action = state.buttonTestAction,
              let message = state.buttonTestMessage else { return nil }
        let status = if case .armed = test.phase { test.targetInstructions } else { message }
        return "\(MouseButtons.name(test.button)), \(action.title). \(status)"
    }

    @ViewBuilder
    private func testStatus(_ test: BindingTest, action: KineticAction) -> some View {
        LabeledContent("\(MouseButtons.name(test.button)) · \(action.title)") {
            Text(store.state.buttonTestMessage ?? test.phase.message)
        }
        if case .armed = test.phase {
            Text(test.targetInstructions)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let now = DispatchTime.now().uptimeNanoseconds
                let remaining = test.deadline > now ? Double(test.deadline - now) / 1_000_000_000 : 0
                Text("Seconds remaining: \(Int(remaining.rounded(.up)))")
                    .monospacedDigit()
            }
        }
        if test.phase.canCancel {
            Button("Cancel") { store.send(.cancelButtonTest) }
                .accessibilityLabel("Cancel test for \(MouseButtons.name(test.button)), \(action.title)")
        }
    }

    private var usesDesktopNumberAction: Bool {
        store.state.mouse.buttons.values.contains { action in
            if case .desktop = action { true } else { false }
        }
    }

    private func actionBinding(for button: Int) -> Binding<KineticAction?> {
        let mouse = store.state.selectedMouseKey
        return store.edit({ $0.mouse.buttons[String(button)] }) {
            .setButtonAction(mouse: mouse, button: button, $0)
        }
    }
}

private struct PressPrompt: View {
    let button: Int?
    let isListening: Bool

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "computermouse.fill")
                .font(.system(size: 30, weight: .light))
                .symbolEffect(.bounce, value: button)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(button.map(MouseButtons.name) ?? "Press any button on your mouse…")
                    .font(.headline)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 4)
        .animation(.smooth(duration: 0.25), value: button)
    }

    private var subtitle: String {
        if !isListening {
            return "Waiting for Kinetic Agent's permissions."
        }
        return button == nil ? "Its row will light up." : "Pick its action below."
    }
}

private struct ButtonRow: View {
    let button: Int
    @Binding var action: KineticAction?
    let isHighlighted: Bool
    let displayedAction: KineticAction?
    let canTest: Bool
    let test: (KineticAction) -> Void

    var body: some View {
        LabeledContent {
            HStack {
                ActionPicker(selection: $action, defaultTitle: "Default")
                if let displayedAction, displayedAction != .passThrough {
                    let verb = displayedAction.category == .mouse ? "Arm" : "Test"
                    Button(verb) { test(displayedAction) }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("\(verb) \(MouseButtons.name(button)), \(displayedAction.title)")
                        .disabled(!canTest)
                }
            }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(isHighlighted ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    .frame(width: 8, height: 8)
                Text(MouseButtons.name(button))
                    .fontWeight(isHighlighted ? .semibold : .regular)
            }
        }
        .animation(.smooth(duration: 0.25), value: isHighlighted)
    }
}
