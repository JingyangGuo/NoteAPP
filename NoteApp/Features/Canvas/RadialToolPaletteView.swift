import UIKit

/// Glassmorphic Radial Quick-Tool Palette summoned right at the Apple Pencil Pro tip on Squeeze.
/// Supports tap selection, live Pencil hover highlighting with haptic detents, and automatic viewport clamping.
public final class RadialToolPaletteView: UIView {

    public var onSelectAction: ((RadialQuickAction) -> Void)?
    public var onDismissed: (() -> Void)?

    public private(set) var isPresented: Bool = false

    private let actions: [RadialQuickAction] = [
        .pen,
        .highlighter,
        .studyTape,
        .eraser,
        .lasso,
        .richText,
        .objectSelect,
        .undo
    ]

    private let paletteDiameter: CGFloat = 248
    private let buttonSize: CGFloat = 50
    private let ringRadius: CGFloat = 86

    private let backdropButton = UIButton(type: .custom)
    private let wheelContainer = UIView()
    private let blurRingView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let centerHubView = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    private let centerIconView = UIImageView()
    private let centerTitleLabel = UILabel()

    private var actionButtons: [RadialQuickAction: UIButton] = [:]
    private var hoveredAction: RadialQuickAction?
    private var activeHighlightAction: RadialQuickAction = .pen

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupHierarchy()
    }

    private func setupHierarchy() {
        isHidden = true
        alpha = 0
        backgroundColor = .clear

        // Fullscreen tap-outside dismissal scrim
        backdropButton.backgroundColor = UIColor.black.withAlphaComponent(0.06)
        backdropButton.addTarget(self, action: #selector(handleBackdropTap), for: .touchUpInside)
        addSubview(backdropButton)

        // Floating circular wheel container
        wheelContainer.frame = CGRect(x: 0, y: 0, width: paletteDiameter, height: paletteDiameter)
        wheelContainer.backgroundColor = .clear
        wheelContainer.layer.shadowColor = UIColor.black.cgColor
        wheelContainer.layer.shadowOpacity = 0.24
        wheelContainer.layer.shadowRadius = 22
        wheelContainer.layer.shadowOffset = CGSize(width: 0, height: 8)
        addSubview(wheelContainer)

        blurRingView.frame = wheelContainer.bounds
        blurRingView.layer.cornerRadius = paletteDiameter / 2
        blurRingView.layer.masksToBounds = true
        blurRingView.layer.borderWidth = 1.2
        blurRingView.layer.borderColor = UIColor.separator.withAlphaComponent(0.45).cgColor
        wheelContainer.addSubview(blurRingView)

        // Central status hub showing hovered or active tool
        let hubSize: CGFloat = 78
        centerHubView.frame = CGRect(
            x: (paletteDiameter - hubSize) / 2,
            y: (paletteDiameter - hubSize) / 2,
            width: hubSize,
            height: hubSize
        )
        centerHubView.layer.cornerRadius = hubSize / 2
        centerHubView.layer.masksToBounds = true
        centerHubView.layer.borderWidth = 1
        centerHubView.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
        wheelContainer.addSubview(centerHubView)

        centerIconView.contentMode = .scaleAspectFit
        centerIconView.tintColor = .tintColor
        centerIconView.translatesAutoresizingMaskIntoConstraints = false

        centerTitleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        centerTitleLabel.textColor = .label
        centerTitleLabel.textAlignment = .center
        centerTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        let hubStack = UIStackView(arrangedSubviews: [centerIconView, centerTitleLabel])
        hubStack.axis = .vertical
        hubStack.alignment = .center
        hubStack.spacing = 3
        hubStack.translatesAutoresizingMaskIntoConstraints = false
        centerHubView.contentView.addSubview(hubStack)

        NSLayoutConstraint.activate([
            hubStack.centerXAnchor.constraint(equalTo: centerHubView.contentView.centerXAnchor),
            hubStack.centerYAnchor.constraint(equalTo: centerHubView.contentView.centerYAnchor),
            centerIconView.widthAnchor.constraint(equalToConstant: 22),
            centerIconView.heightAnchor.constraint(equalToConstant: 22)
        ])

        // Radial action buttons distributed around 360 degrees (starting at top -pi/2)
        let centerPoint = CGPoint(x: paletteDiameter / 2, y: paletteDiameter / 2)
        let angleStep = (2.0 * CGFloat.pi) / CGFloat(actions.count)

        for (index, action) in actions.enumerated() {
            let angle = -CGFloat.pi / 2 + CGFloat(index) * angleStep
            let bx = centerPoint.x + cos(angle) * ringRadius
            let by = centerPoint.y + sin(angle) * ringRadius

            let button = UIButton(type: .system)
            button.frame = CGRect(x: bx - buttonSize / 2, y: by - buttonSize / 2, width: buttonSize, height: buttonSize)
            button.layer.cornerRadius = buttonSize / 2
            button.tag = index

            let symConfig = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
            button.setImage(UIImage(systemName: action.symbolName, withConfiguration: symConfig), for: .normal)
            button.accessibilityLabel = action.title
            button.addTarget(self, action: #selector(handleActionButtonTap(_:)), for: .touchUpInside)

            wheelContainer.addSubview(button)
            actionButtons[action] = button
        }

        refreshButtonVisuals()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        backdropButton.frame = bounds
        if isPresented && bounds.width > 10 && bounds.height > 10 {
            let margin = paletteDiameter * 0.5 + 18
            let clampedX = max(margin, min(max(margin, bounds.width - margin), wheelContainer.center.x))
            let clampedY = max(margin, min(max(margin, bounds.height - margin), wheelContainer.center.y))
            wheelContainer.center = CGPoint(x: clampedX, y: clampedY)
        }
    }

    // MARK: - Present / Dismiss

    public func present(at anchorPoint: CGPoint, activeAction: RadialQuickAction) {
        activeHighlightAction = activeAction
        hoveredAction = nil
        refreshButtonVisuals()
        updateCenterHub(for: activeAction)

        let margin = paletteDiameter * 0.5 + 18
        let clampedX = max(margin, min(max(margin, bounds.width - margin), anchorPoint.x))
        let clampedY = max(margin, min(max(margin, bounds.height - margin), anchorPoint.y))
        wheelContainer.center = CGPoint(x: clampedX, y: clampedY)

        isHidden = false
        isPresented = true
        wheelContainer.transform = CGAffineTransform(scaleX: 0.42, y: 0.42)
        alpha = 0

        UIView.animate(
            withDuration: 0.28,
            delay: 0,
            usingSpringWithDamping: 0.72,
            initialSpringVelocity: 0.9,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.alpha = 1
            self.wheelContainer.transform = .identity
        }
    }

    public func dismiss(animated: Bool = true) {
        guard isPresented else { return }
        isPresented = false
        hoveredAction = nil

        if animated {
            UIView.animate(
                withDuration: 0.16,
                delay: 0,
                options: [.curveEaseIn, .beginFromCurrentState]
            ) {
                self.alpha = 0
                self.wheelContainer.transform = CGAffineTransform(scaleX: 0.75, y: 0.75)
            } completion: { _ in
                if !self.isPresented {
                    self.isHidden = true
                    self.wheelContainer.transform = .identity
                    self.onDismissed?()
                }
            }
        } else {
            alpha = 0
            isHidden = true
            wheelContainer.transform = .identity
            onDismissed?()
        }
    }

    // MARK: - Apple Pencil Pro Hover Scrubbing

    /// Tracks Apple Pencil Pro hover over the open radial palette, highlighting segments with haptic clicks.
    public func updateHoverLocation(_ locationInSelf: CGPoint) {
        guard isPresented else { return }
        let localPoint = convert(locationInSelf, to: wheelContainer)
        let center = CGPoint(x: paletteDiameter / 2, y: paletteDiameter / 2)
        let dx = localPoint.x - center.x
        let dy = localPoint.y - center.y
        let distance = hypot(dx, dy)

        let matched: RadialQuickAction?
        if distance >= 34 && distance <= paletteDiameter * 0.56 {
            var angle = atan2(dy, dx) + CGFloat.pi / 2
            if angle < 0 { angle += 2 * .pi }
            let sectorSize = (2 * .pi) / CGFloat(actions.count)
            let sectorIndex = Int(((angle + sectorSize / 2).truncatingRemainder(dividingBy: 2 * .pi)) / sectorSize) % actions.count
            matched = actions[sectorIndex]
        } else {
            matched = nil
        }

        if matched != hoveredAction {
            hoveredAction = matched
            refreshButtonVisuals()
            updateCenterHub(for: matched ?? activeHighlightAction)
            if matched != nil {
                HapticFeedbackEngine.shared.radialSegmentChanged(at: locationInSelf)
            }
        }
    }

    /// Commits whichever radial item the user was hovering over (supports squeeze-hold-and-release ergonomics).
    @discardableResult
    public func commitHoveredActionIfAny() -> Bool {
        guard isPresented, let target = hoveredAction else { return false }
        triggerAction(target, at: wheelContainer.center)
        return true
    }

    // MARK: - Actions & Visual Styling

    @objc private func handleBackdropTap() {
        dismiss(animated: true)
    }

    @objc private func handleActionButtonTap(_ sender: UIButton) {
        guard sender.tag >= 0 && sender.tag < actions.count else { return }
        let action = actions[sender.tag]
        let loc = sender.superview?.convert(sender.center, to: self) ?? wheelContainer.center
        triggerAction(action, at: loc)
    }

    private func triggerAction(_ action: RadialQuickAction, at location: CGPoint) {
        HapticFeedbackEngine.shared.toolSelected(at: location)
        onSelectAction?(action)
        dismiss(animated: true)
    }

    private func refreshButtonVisuals() {
        for (action, button) in actionButtons {
            let isHovered = (hoveredAction == action)
            let isActive = (activeHighlightAction == action)

            UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                if isHovered {
                    button.backgroundColor = self.accentColor(for: action)
                    button.tintColor = .white
                    button.transform = CGAffineTransform(scaleX: 1.18, y: 1.18)
                } else if isActive {
                    button.backgroundColor = self.accentColor(for: action).withAlphaComponent(0.22)
                    button.tintColor = self.accentColor(for: action)
                    button.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
                } else {
                    button.backgroundColor = UIColor.secondarySystemFill.withAlphaComponent(0.45)
                    button.tintColor = .label
                    button.transform = .identity
                }
            }
        }
    }

    private func updateCenterHub(for action: RadialQuickAction) {
        let symConfig = UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        centerIconView.image = UIImage(systemName: action.symbolName, withConfiguration: symConfig)
        centerIconView.tintColor = accentColor(for: action)
        centerTitleLabel.text = action.title
    }

    private func accentColor(for action: RadialQuickAction) -> UIColor {
        switch action {
        case .pen: return UIColor.systemBlue
        case .highlighter: return UIColor.systemYellow.darker(by: 0.18)
        case .studyTape: return UIColor.systemOrange
        case .eraser: return UIColor.systemPink
        case .lasso: return UIColor.systemIndigo
        case .richText: return UIColor.systemTeal
        case .objectSelect: return UIColor.systemPurple
        case .undo: return UIColor.systemGray
        }
    }
}

private extension UIColor {
    func darker(by percentage: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return self }
        return UIColor(
            red: max(0, r - percentage),
            green: max(0, g - percentage),
            blue: max(0, b - percentage),
            alpha: a
        )
    }
}
