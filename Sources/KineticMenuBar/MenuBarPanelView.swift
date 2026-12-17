import AppKit
import KineticDomain

final class MenuBarPanelView: NSView {
    private enum Layout {
        static let padding: CGFloat = 16
        static let tileSize: CGFloat = 92
        static let gap: CGFloat = 10
        static let headerHeight: CGFloat = 20
        static let headerGap: CGFloat = 14
        static let columns = 3
        static let rows = 2
        static let sliderGap: CGFloat = 16
        static let sliderRowHeight: CGFloat = 46
        static let profileTop = padding + headerHeight + gap
        static let reasonHeight = headerHeight + gap
        static let tilesTop = profileTop + headerHeight * 2 + reasonHeight + headerGap
        static let sliderTop = tilesTop + CGFloat(rows) * tileSize + CGFloat(rows - 1) * gap + sliderGap
        static let recoveryTop = sliderTop + sliderRowHeight + gap
        static let recoveryHeight = headerHeight * 2 + reasonHeight * 2 + gap
    }

    static let size = NSSize(
        width: Layout.padding * 2 + CGFloat(Layout.columns) * Layout.tileSize + CGFloat(Layout.columns - 1) * Layout.gap,
        height: Layout.recoveryTop + Layout.recoveryHeight + Layout.padding
    )

    var onCommand: ((MenuBarCommand) -> Void)?
    var onClose: (() -> Void)?
    private(set) var tiles: [MenuBarTileButton] = []

    private let healthDot = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let devicesLabel = NSTextField(labelWithString: "")
    private let profileLabel = NSTextField(labelWithString: "")
    private let profileReason = NSTextField(wrappingLabelWithString: "")
    private let openProfile = NSButton(title: "Open active profile", target: nil, action: nil)
    private let speedTitle = NSTextField(labelWithString: "Pointer Speed")
    private let speedValue = NSTextField(labelWithString: "")
    private let speedSlider = NSSlider(value: 10, minValue: 1, maxValue: 20, target: nil, action: nil)
    private var undoButton: RecoveryButton?
    private var checkpointButton: RecoveryButton?
    private let recoveryWarning = NSTextField(labelWithString: RecoveryKind.restoreWarning)
    private let recoveryError = NSTextField(wrappingLabelWithString: "")
    private var model: MenuBarModel?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        setUpHeader()
        setUpProfileRow()
        setUpSpeedRow()
        setUpRecoveryRows()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Not used")
    }

    func render(_ model: MenuBarModel) {
        self.model = model
        statusLabel.stringValue = model.statusText
        devicesLabel.stringValue = model.devicesText
        healthDot.layer?.backgroundColor = model.health.color.cgColor

        profileLabel.stringValue = "Scrolling and buttons: \(model.profile.title)"
        profileLabel.toolTip = profileLabel.stringValue
        openProfile.toolTip = profileLabel.stringValue
        profileReason.stringValue = model.profile.reason ?? ""
        openProfile.isHidden = model.profile.key == nil

        if NSApp.currentEvent?.type != .leftMouseDragged {
            speedSlider.doubleValue = model.pointerSpeed
        }
        speedValue.stringValue = model.speedDescription(for: speedSlider.doubleValue)

        if undoButton == nil || undoButton?.recovery != model.history.undo {
            undoButton?.removeFromSuperview()
            undoButton = addRecoveryButton("Undo", action: model.history.undo, top: Layout.recoveryTop)
        }
        if checkpointButton?.recovery != model.history.checkpoint {
            checkpointButton?.removeFromSuperview()
            checkpointButton = model.history.checkpoint.map {
                addRecoveryButton($0.kind.restoreTitle, action: $0, top: Layout.recoveryTop + Layout.headerHeight + Layout.gap)
            }
        }
        recoveryWarning.isHidden = checkpointButton == nil
        recoveryError.stringValue = model.menuError ?? ""

        createMissingTiles(count: model.tiles.count)
        for (button, tile) in zip(tiles, model.tiles) {
            button.render(tile) { [weak self] in
                self?.onCommand?(tile.command)
                if tile.closesPanel {
                    self?.onClose?()
                }
            }
        }
    }

    private func setUpHeader() {
        healthDot.wantsLayer = true
        healthDot.layer?.cornerRadius = 4
        healthDot.frame = NSRect(x: Layout.padding, y: Layout.padding + 6, width: 8, height: 8)
        addSubview(healthDot)

        statusLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        statusLabel.frame = NSRect(x: Layout.padding + 15, y: Layout.padding, width: 150, height: Layout.headerHeight)
        addSubview(statusLabel)

        let devicesX = Layout.padding + 165
        devicesLabel.font = .systemFont(ofSize: 11)
        devicesLabel.textColor = .secondaryLabelColor
        devicesLabel.alignment = .right
        devicesLabel.lineBreakMode = .byTruncatingHead
        devicesLabel.frame = NSRect(
            x: devicesX,
            y: Layout.padding + 2,
            width: Self.size.width - Layout.padding - devicesX,
            height: 16
        )
        addSubview(devicesLabel)
    }

    private func setUpProfileRow() {
        let width = Self.size.width - Layout.padding * 2
        let top = Layout.profileTop
        profileLabel.font = statusLabel.font
        profileLabel.lineBreakMode = .byTruncatingTail
        profileLabel.frame = NSRect(x: Layout.padding, y: top, width: width, height: Layout.headerHeight)
        addSubview(profileLabel)

        profileReason.font = devicesLabel.font
        profileReason.textColor = .secondaryLabelColor
        profileReason.frame = NSRect(x: Layout.padding, y: top + Layout.headerHeight, width: width, height: Layout.reasonHeight)
        addSubview(profileReason)

        openProfile.attributedTitle = NSAttributedString(string: openProfile.title, attributes: [
            .foregroundColor: NSColor.linkColor,
            .font: devicesLabel.font ?? NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ])
        openProfile.isBordered = false
        openProfile.alignment = .left
        openProfile.target = self
        openProfile.action = #selector(openActiveProfile)
        openProfile.setAccessibilityLabel(openProfile.title)
        openProfile.frame = NSRect(x: Layout.padding, y: top + Layout.headerHeight + Layout.reasonHeight,
                                   width: width, height: Layout.headerHeight)
        addSubview(openProfile)
    }

    @objc private func openActiveProfile() {
        onCommand?(.openProfile)
        onClose?()
    }

    private func setUpSpeedRow() {
        let top = Layout.sliderTop
        let width = Self.size.width - Layout.padding * 2

        speedTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        speedTitle.frame = NSRect(x: Layout.padding, y: top, width: 120, height: 17)
        addSubview(speedTitle)

        speedValue.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        speedValue.textColor = .secondaryLabelColor
        speedValue.alignment = .right
        speedValue.frame = NSRect(x: Layout.padding + 120, y: top + 1, width: width - 120, height: 16)
        addSubview(speedValue)

        addSymbol("tortoise", x: Layout.padding, y: top + 22)
        addSymbol("hare", x: Self.size.width - Layout.padding - 22, y: top + 22)

        speedSlider.numberOfTickMarks = 20
        speedSlider.allowsTickMarkValuesOnly = true
        speedSlider.tickMarkPosition = .below
        speedSlider.isContinuous = true
        speedSlider.target = self
        speedSlider.action = #selector(speedSliderMoved)
        speedSlider.setAccessibilityLabel("Pointer speed")
        speedSlider.frame = NSRect(x: Layout.padding + 28, y: top + 20, width: width - 56, height: 26)
        addSubview(speedSlider)
    }

    private func setUpRecoveryRows() {
        let width = Self.size.width - Layout.padding * 2
        let top = Layout.recoveryTop + Layout.headerHeight * 2 + Layout.gap
        for (index, label) in [recoveryWarning, recoveryError].enumerated() {
            label.font = devicesLabel.font
            label.textColor = .secondaryLabelColor
            label.frame = NSRect(x: Layout.padding, y: top + CGFloat(index) * Layout.reasonHeight,
                                 width: width, height: Layout.reasonHeight)
            addSubview(label)
        }
        recoveryWarning.isHidden = true
    }

    private func addRecoveryButton(_ title: String, action: RecoveryAction?, top: CGFloat) -> RecoveryButton {
        let button = RecoveryButton(title: title, recovery: action)
        button.target = self
        button.action = #selector(restoreSettings(_:))
        button.frame = NSRect(x: Layout.padding, y: top, width: button.intrinsicContentSize.width, height: Layout.headerHeight)
        addSubview(button)
        return button
    }

    @objc private func restoreSettings(_ sender: RecoveryButton) {
        if let action = sender.recovery { onCommand?(.restore(action)) }
    }

    private func addSymbol(_ name: String, x: CGFloat, y: CGFloat) {
        let view = NSImageView()
        view.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        view.contentTintColor = .secondaryLabelColor
        view.frame = NSRect(x: x, y: y, width: 22, height: 22)
        addSubview(view)
    }

    private func createMissingTiles(count: Int) {
        while tiles.count < count {
            let index = tiles.count
            let tile = MenuBarTileButton()
            tile.frame = NSRect(
                x: Layout.padding + CGFloat(index % Layout.columns) * (Layout.tileSize + Layout.gap),
                y: Layout.tilesTop + CGFloat(index / Layout.columns) * (Layout.tileSize + Layout.gap),
                width: Layout.tileSize,
                height: Layout.tileSize
            )
            addSubview(tile)
            tiles.append(tile)
        }
    }

    @objc private func speedSliderMoved() {
        let speed = speedSlider.doubleValue.rounded()
        speedValue.stringValue = model?.speedDescription(for: speed) ?? ""

        let eventType = NSApp.currentEvent?.type
        let isDragging = eventType == .leftMouseDragged || eventType == .leftMouseDown
        if !isDragging && speed != model?.pointerSpeed {
            onCommand?(.setPointerSpeed(speed))
        }
    }
}

private final class RecoveryButton: NSButton {
    let recovery: RecoveryAction?

    init(title: String, recovery: RecoveryAction?) {
        self.recovery = recovery
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .push
        isEnabled = recovery != nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Not used")
    }
}

private extension MenuBarModel.Health {
    var color: NSColor {
        switch self {
        case .good: .systemGreen
        case .paused: .systemYellow
        case .problem: .systemOrange
        }
    }
}
