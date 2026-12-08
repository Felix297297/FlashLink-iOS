// SPDX-License-Identifier: GPL-3.0-only
import UIKit

/// Translucent on-screen virtual Xbox controller overlay sending Moonlight controller packets.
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
    private var stickOrigin: CGPoint = .zero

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

    private var padButtons: [(UIButton, CGRect)] = []
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true
        setupControls()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupControls()
    }

    /// Pass touches outside interactive controls straight through to the stream canvas.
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
        addSubview(stickBase)

        stickKnob.backgroundColor = UIColor.white.withAlphaComponent(0.42)
        stickKnob.layer.cornerRadius = 24
        stickKnob.isUserInteractionEnabled = false
        stickBase.addSubview(stickKnob)

        let stickPan = UIPanGestureRecognizer(target: self, action: #selector(handleStickPan(_:)))
        stickBase.addGestureRecognizer(stickPan)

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

    private var namedButtons: [String: UIButton] = [:]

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
        btn.addTarget(self, action: #selector(btnDown(_:)), for: .touchDown)
        btn.addTarget(self, action: #selector(btnUp(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        addSubview(btn)
        namedButtons[title] = btn
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let safe = safeAreaInsets
        let w = bounds.width
        let h = bounds.height

        // Left stick bottom-left
        let stickSize: CGFloat = 112
        stickBase.frame = CGRect(x: safe.left + 26, y: h - safe.bottom - stickSize - 28, width: stickSize, height: stickSize)
        stickKnob.frame = CGRect(x: (stickSize - 48) / 2, y: (stickSize - 48) / 2, width: 48, height: 48)

        // D-Pad above/beside left stick
        let dpX = safe.left + 168
        let dpY = h - safe.bottom - 90
        namedButtons["▲"]?.center = CGPoint(x: dpX, y: dpY - 34)
        namedButtons["▼"]?.center = CGPoint(x: dpX, y: dpY + 34)
        namedButtons["◀"]?.center = CGPoint(x: dpX - 34, y: dpY)
        namedButtons["▶"]?.center = CGPoint(x: dpX + 34, y: dpY)

        // Face buttons bottom-right diamond
        let fx = w - safe.right - 92
        let fy = h - safe.bottom - 94
        namedButtons["Y"]?.center = CGPoint(x: fx, y: fy - 46)
        namedButtons["A"]?.center = CGPoint(x: fx, y: fy + 46)
        namedButtons["X"]?.center = CGPoint(x: fx - 46, y: fy)
        namedButtons["B"]?.center = CGPoint(x: fx + 46, y: fy)

        // Shoulders top-left and top-right
        namedButtons["LT"]?.center = CGPoint(x: safe.left + 58, y: safe.top + 86)
        namedButtons["LB"]?.center = CGPoint(x: safe.left + 58, y: safe.top + 136)
        namedButtons["RT"]?.center = CGPoint(x: w - safe.right - 58, y: safe.top + 86)
        namedButtons["RB"]?.center = CGPoint(x: w - safe.right - 58, y: safe.top + 136)

        // Start / Back bottom-center
        namedButtons["Back"]?.center = CGPoint(x: w / 2 - 44, y: h - safe.bottom - 26)
        namedButtons["Start"]?.center = CGPoint(x: w / 2 + 44, y: h - safe.bottom - 26)
    }

    @objc private func btnDown(_ sender: UIButton) {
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
