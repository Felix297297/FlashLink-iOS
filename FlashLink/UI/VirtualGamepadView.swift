// SPDX-License-Identifier: GPL-3.0-only
import UIKit

/// Translucent on-screen virtual Xbox controller overlay with customizable drag-and-drop layout.
final class VirtualGamepadOverlayView: UIView {
    private var buttonMask: UInt16 = 0
    private var leftTrigger: UInt8 = 0
    private var rightTrigger: UInt8 = 0
    private var leftStickX: Int16 = 0
    private var leftStickY: Int16 = 0
    private var rightStickX: Int16 = 0
    private var rightStickY: Int16 = 0

    private let stickBase = UIView()
    private let stickKnob = UIView()
    private var stickPanGesture: UIPanGestureRecognizer?

    // Edit-mode floating toolbar
    private let editToolbar = UIView()
    private let editHintLabel = UILabel()
    private let resetLayoutButton = UIButton(type: .system)
    private let doneEditButton = UIButton(type: .system)

    var isEditingLayout: Bool = false {
        didSet {
            if oldValue != isEditingLayout {
                applyEditModeAppearance()
            }
        }
    }

    var onFinishEditing: (() -> Void)?

    // Limelight.h Xbox button flags
    private static let flagUp: UInt16 = 0x0001
    private static let flagDown: UInt16 = 0x0002
    private static let flagLeft: UInt16 = 0x0004
    private static let flagRight: UInt16 = 0x0008
    private static let flagStart: UInt16 = 0x0010
    private static let flagBack: UInt16 = 0x0020
    private static let flagLB: UInt16 = 0x0100
    private static let flagRB: UInt16 = 0x0200
    private static let flagA: UInt16 = 0x1000
    private static let flagB: UInt16 = 0x2000
    private static let flagX: UInt16 = 0x4000
    private static let flagY: UInt16 = 0x8000

    private var namedButtons: [String: UIButton] = [:]
    private var editDragGestures: [UIPanGestureRecognizer] = []
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true
        isMultipleTouchEnabled = true
        setupControls()
        setupEditToolbar()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupControls()
        setupEditToolbar()
    }

    /// Pass touches outside interactive controls straight through (unless hidden -> ignore all).
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled else { return nil }
        for sub in subviews.reversed() {
            guard !sub.isHidden, sub.alpha > 0.01, sub.isUserInteractionEnabled else { continue }
            let local = sub.convert(point, from: self)
            if sub.point(inside: local, with: event) {
                return sub.hitTest(local, with: event)
            }
        }
        return nil
    }

    private func setupControls() {
        // Left Analog Stick
        stickBase.backgroundColor = UIColor.black.withAlphaComponent(0.32)
        stickBase.layer.borderWidth = 1.5
        stickBase.layer.borderColor = UIColor.white.withAlphaComponent(0.30).cgColor
        stickBase.layer.cornerRadius = 56
        stickBase.accessibilityIdentifier = "LStick"
        addSubview(stickBase)

        stickKnob.backgroundColor = UIColor.white.withAlphaComponent(0.42)
        stickKnob.layer.cornerRadius = 24
        stickKnob.isUserInteractionEnabled = false
        stickBase.addSubview(stickKnob)

        let stickPan = UIPanGestureRecognizer(target: self, action: #selector(handleStickPan(_:)))
        stickBase.addGestureRecognizer(stickPan)
        stickPanGesture = stickPan

        let stickEditDrag = UIPanGestureRecognizer(target: self, action: #selector(handleControlEditDrag(_:)))
        stickEditDrag.isEnabled = false
        stickBase.addGestureRecognizer(stickEditDrag)
        editDragGestures.append(stickEditDrag)

        // Face buttons (A, B, X, Y)
        addButton("A", tag: Int(Self.flagA), color: UIColor.systemGreen.withAlphaComponent(0.45), size: 52)
        addButton("B", tag: Int(Self.flagB), color: UIColor.systemRed.withAlphaComponent(0.45), size: 52)
        addButton("X", tag: Int(Self.flagX), color: UIColor.systemBlue.withAlphaComponent(0.45), size: 52)
        addButton("Y", tag: Int(Self.flagY), color: UIColor.systemYellow.withAlphaComponent(0.45), size: 52)

        // Shoulder & Trigger buttons
        addButton("LT", tag: -1, color: UIColor.black.withAlphaComponent(0.42), size: 46, width: 64)
        addButton("LB", tag: Int(Self.flagLB), color: UIColor.black.withAlphaComponent(0.42), size: 40, width: 64)
        addButton("RT", tag: -2, color: UIColor.black.withAlphaComponent(0.42), size: 46, width: 64)
        addButton("RB", tag: Int(Self.flagRB), color: UIColor.black.withAlphaComponent(0.42), size: 40, width: 64)

        // Center Menu buttons
        addButton("Back", tag: Int(Self.flagBack), color: UIColor.black.withAlphaComponent(0.42), size: 32, width: 58)
        addButton("Start", tag: Int(Self.flagStart), color: UIColor.black.withAlphaComponent(0.42), size: 32, width: 58)

        // D-Pad
        addButton("▲", tag: Int(Self.flagUp), color: UIColor.black.withAlphaComponent(0.38), size: 38)
        addButton("▼", tag: Int(Self.flagDown), color: UIColor.black.withAlphaComponent(0.38), size: 38)
        addButton("◀", tag: Int(Self.flagLeft), color: UIColor.black.withAlphaComponent(0.38), size: 38)
        addButton("▶", tag: Int(Self.flagRight), color: UIColor.black.withAlphaComponent(0.38), size: 38)
    }

    private func setupEditToolbar() {
        editToolbar.backgroundColor = UIColor.black.withAlphaComponent(0.78)
        editToolbar.layer.cornerRadius = 18
        editToolbar.layer.borderWidth = 1
        editToolbar.layer.borderColor = UIColor.systemCyan.withAlphaComponent(0.65).cgColor
        editToolbar.isHidden = true

        editHintLabel.text = "拖曳任意按鍵調整位置"
        editHintLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        editHintLabel.textColor = .white

        resetLayoutButton.setTitle("重設預設", for: .normal)
        resetLayoutButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .bold)
        resetLayoutButton.tintColor = .systemOrange
        resetLayoutButton.addTarget(self, action: #selector(resetLayoutTapped), for: .touchUpInside)

        doneEditButton.setTitle("完成", for: .normal)
        doneEditButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .bold)
        doneEditButton.setTitleColor(.white, for: .normal)
        doneEditButton.backgroundColor = UIColor.systemCyan
        doneEditButton.layer.cornerRadius = 12
        doneEditButton.contentEdgeInsets = UIEdgeInsets(top: 5, left: 12, bottom: 5, right: 12)
        doneEditButton.addTarget(self, action: #selector(doneEditTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [editHintLabel, resetLayoutButton, doneEditButton])
        stack.axis = .horizontal
        stack.spacing = 12
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        editToolbar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: editToolbar.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: editToolbar.trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: editToolbar.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: editToolbar.bottomAnchor, constant: -6)
        ])
        addSubview(editToolbar)
    }

    private func addButton(_ title: String, tag: Int, color: UIColor, size: CGFloat, width: CGFloat? = nil) {
        let btn = UIButton(type: .custom)
        btn.setTitle(title, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: title.count > 2 ? 12 : 16, weight: .bold)
        btn.setTitleColor(.white, for: .normal)
        btn.backgroundColor = color
        let w = width ?? size
        btn.frame = CGRect(x: 0, y: 0, width: w, height: size)
        btn.layer.cornerRadius = width == nil ? size / 2 : 12
        btn.layer.borderWidth = 1.2
        btn.layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
        btn.tag = tag
        btn.accessibilityIdentifier = title
        btn.addTarget(self, action: #selector(btnDown(_:)), for: .touchDown)
        btn.addTarget(self, action: #selector(btnUp(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        let drag = UIPanGestureRecognizer(target: self, action: #selector(handleControlEditDrag(_:)))
        drag.isEnabled = false
        btn.addGestureRecognizer(drag)
        editDragGestures.append(drag)

        addSubview(btn)
        namedButtons[title] = btn
    }

    private func applyEditModeAppearance() {
        editToolbar.isHidden = !isEditingLayout
        stickPanGesture?.isEnabled = !isEditingLayout
        for g in editDragGestures {
            g.isEnabled = isEditingLayout
        }

        let borderColor = isEditingLayout
            ? UIColor.systemCyan.cgColor
            : UIColor.white.withAlphaComponent(0.35).cgColor
        let borderWidth: CGFloat = isEditingLayout ? 2.2 : 1.2

        stickBase.layer.borderColor = borderColor
        stickBase.layer.borderWidth = isEditingLayout ? 2.4 : 1.5
        for btn in namedButtons.values {
            btn.layer.borderColor = borderColor
            btn.layer.borderWidth = borderWidth
        }

        if isEditingLayout {
            // Release any held buttons when entering edit mode
            buttonMask = 0
            leftTrigger = 0
            rightTrigger = 0
            leftStickX = 0
            leftStickY = 0
            sendState()
            bringSubviewToFront(editToolbar)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let safe = safeAreaInsets
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }

        // Toolbar top-center
        editToolbar.sizeToFit()
        let tbW = max(270, editToolbar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width)
        editToolbar.frame = CGRect(x: (w - tbW) / 2, y: safe.top + 38, width: tbW, height: 38)

        let saved = HostStore.shared.settings.gamepadLayout

        // Left stick
        let stickSize: CGFloat = 112
        let defaultStickCenter = CGPoint(x: safe.left + 26 + stickSize / 2, y: h - safe.bottom - 28 - stickSize / 2)
        stickBase.bounds = CGRect(x: 0, y: 0, width: stickSize, height: stickSize)
        stickBase.center = resolvedCenter(id: "LStick", defaultCenter: defaultStickCenter, saved: saved, controlSize: CGSize(width: stickSize, height: stickSize))
        stickKnob.frame = CGRect(x: (stickSize - 48) / 2, y: (stickSize - 48) / 2, width: 48, height: 48)

        // Default centers for all buttons
        let dpX = safe.left + 168
        let dpY = h - safe.bottom - 90
        let fx = w - safe.right - 92
        let fy = h - safe.bottom - 94

        let defaults: [String: CGPoint] = [
            "▲": CGPoint(x: dpX, y: dpY - 34),
            "▼": CGPoint(x: dpX, y: dpY + 34),
            "◀": CGPoint(x: dpX - 34, y: dpY),
            "▶": CGPoint(x: dpX + 34, y: dpY),
            "Y": CGPoint(x: fx, y: fy - 46),
            "A": CGPoint(x: fx, y: fy + 46),
            "X": CGPoint(x: fx - 46, y: fy),
            "B": CGPoint(x: fx + 46, y: fy),
            "LT": CGPoint(x: safe.left + 58, y: safe.top + 86),
            "LB": CGPoint(x: safe.left + 58, y: safe.top + 136),
            "RT": CGPoint(x: w - safe.right - 58, y: safe.top + 86),
            "RB": CGPoint(x: w - safe.right - 58, y: safe.top + 136),
            "Back": CGPoint(x: w / 2 - 44, y: h - safe.bottom - 26),
            "Start": CGPoint(x: w / 2 + 44, y: h - safe.bottom - 26)
        ]

        for (name, btn) in namedButtons {
            let defPt = defaults[name] ?? CGPoint(x: w / 2, y: h / 2)
            btn.center = resolvedCenter(id: name, defaultCenter: defPt, saved: saved, controlSize: btn.bounds.size)
        }
    }

    private func resolvedCenter(id: String, defaultCenter: CGPoint, saved: [String: GamepadControlPos], controlSize: CGSize) -> CGPoint {
        guard let pos = saved[id] else { return defaultCenter }
        let halfW = controlSize.width / 2
        let halfH = controlSize.height / 2
        let x = max(halfW + 6, min(bounds.width - halfW - 6, bounds.width * CGFloat(pos.normX)))
        let y = max(halfH + 6, min(bounds.height - halfH - 6, bounds.height * CGFloat(pos.normY)))
        return CGPoint(x: x, y: y)
    }

    @objc private func handleControlEditDrag(_ g: UIPanGestureRecognizer) {
        guard isEditingLayout, let target = g.view, let id = target.accessibilityIdentifier else { return }
        let delta = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        let halfW = target.bounds.width / 2
        let halfH = target.bounds.height / 2
        let nx = max(halfW + 6, min(bounds.width - halfW - 6, target.center.x + delta.x))
        let ny = max(halfH + 6, min(bounds.height - halfH - 6, target.center.y + delta.y))
        target.center = CGPoint(x: nx, y: ny)

        if g.state == .ended || g.state == .cancelled {
            let normX = Double(nx / max(1, bounds.width))
            let normY = Double(ny / max(1, bounds.height))
            HostStore.shared.settings.gamepadLayout[id] = GamepadControlPos(normX: normX, normY: normY)
            HostStore.shared.saveSettings()
        }
    }

    @objc private func resetLayoutTapped() {
        haptic.impactOccurred()
        HostStore.shared.settings.gamepadLayout.removeAll()
        HostStore.shared.saveSettings()
        setNeedsLayout()
        UIView.animate(withDuration: 0.22) {
            self.layoutIfNeeded()
        }
    }

    @objc private func doneEditTapped() {
        isEditingLayout = false
        onFinishEditing?()
    }

    @objc private func btnDown(_ sender: UIButton) {
        guard !isEditingLayout else { return }
        haptic.impactOccurred()
        sender.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        if sender.tag == -1 {
            leftTrigger = 255
        } else if sender.tag == -2 {
            rightTrigger = 255
        } else {
            buttonMask |= UInt16(sender.tag)
        }
        sendState()
    }

    @objc private func btnUp(_ sender: UIButton) {
        guard !isEditingLayout else { return }
        sender.transform = .identity
        if sender.tag == -1 {
            leftTrigger = 0
        } else if sender.tag == -2 {
            rightTrigger = 0
        } else {
            buttonMask &= ~UInt16(sender.tag)
        }
        sendState()
    }

    @objc private func handleStickPan(_ g: UIPanGestureRecognizer) {
        guard !isEditingLayout else { return }
        let radius: CGFloat = 44
        let center = CGPoint(x: stickBase.bounds.width / 2, y: stickBase.bounds.height / 2)
        switch g.state {
        case .began, .changed:
            let loc = g.location(in: stickBase)
            var dx = loc.x - center.x
            var dy = loc.y - center.y
            let dist = hypot(dx, dy)
            if dist > radius {
                dx = dx / dist * radius
                dy = dy / dist * radius
            }
            stickKnob.center = CGPoint(x: center.x + dx, y: center.y + dy)
            leftStickX = Int16(clamping: Int((dx / radius) * 32767.0))
            // Gamepad Y axis is inverted relative to UIKit Y
            leftStickY = Int16(clamping: Int((-dy / radius) * 32767.0))
            sendState()
        case .ended, .cancelled:
            stickKnob.center = center
            leftStickX = 0
            leftStickY = 0
            sendState()
        default:
            break
        }
    }

    private func sendState() {
        _ = fl_ml_send_controller(
            Int16(bitPattern: buttonMask),
            leftTrigger,
            rightTrigger,
            leftStickX,
            leftStickY,
            rightStickX,
            rightStickY
        )
    }
}
