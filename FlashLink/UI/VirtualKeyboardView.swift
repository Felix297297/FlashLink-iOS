// SPDX-License-Identifier: GPL-3.0-only
import UIKit

final class VirtualKeyboardOverlayView: UIView {
    struct KeyDef {
        let label: String
        let vk: UInt16
        let units: CGFloat
        let modifierBit: Int8 // 1=Shift, 2=Ctrl, 4=Alt, 8=Win
        let isActionCollapse: Bool

        init(_ label: String, vk: UInt16 = 0, units: CGFloat = 1.0, mod: Int8 = 0, collapse: Bool = false) {
            self.label = label
            self.vk = vk
            self.units = units
            self.modifierBit = mod
            self.isActionCollapse = collapse
        }
    }

    var onCollapseRequested: (() -> Void)?
    private var stickyModifiers: Int8 = 0
    private var lockedModifiers: Int8 = 0
    private var lastModTapTime: [Int8: TimeInterval] = [:]
    private var modButtons: [Int8: [UIButton]] = [:]
    private var repeatTimer: Timer?
    private var activeRepeatVk: UInt16 = 0
    private var keyboardAlpha: CGFloat = 0.88

    private let headerBar = UIView()
    private let keysContainer = UIStackView()

    // Exact 75% 6-row layout (16.0U per row) inspired by FlashLinkVirtualKeyboardLayout
    private let rows: [[KeyDef]] = [
        [
            KeyDef("Esc", vk: 0x1B, units: 1.0),
            KeyDef("F1", vk: 0x70), KeyDef("F2", vk: 0x71), KeyDef("F3", vk: 0x72), KeyDef("F4", vk: 0x73),
            KeyDef("F5", vk: 0x74), KeyDef("F6", vk: 0x75), KeyDef("F7", vk: 0x76), KeyDef("F8", vk: 0x77),
            KeyDef("F9", vk: 0x78), KeyDef("F10", vk: 0x79), KeyDef("F11", vk: 0x7A), KeyDef("F12", vk: 0x7B),
            KeyDef("Prt", vk: 0x2C), KeyDef("Del", vk: 0x2E),
            KeyDef("收起", units: 1.0, collapse: true)
        ],
        [
            KeyDef("`", vk: 0xC0),
            KeyDef("1", vk: 0x31), KeyDef("2", vk: 0x32), KeyDef("3", vk: 0x33), KeyDef("4", vk: 0x34),
            KeyDef("5", vk: 0x35), KeyDef("6", vk: 0x36), KeyDef("7", vk: 0x37), KeyDef("8", vk: 0x38),
            KeyDef("9", vk: 0x39), KeyDef("0", vk: 0x30), KeyDef("-", vk: 0xBD), KeyDef("=", vk: 0xBB),
            KeyDef("⌫", vk: 0x08, units: 2.0),
            KeyDef("Home", vk: 0x24)
        ],
        [
            KeyDef("Tab", vk: 0x09, units: 1.5),
            KeyDef("Q", vk: 0x51), KeyDef("W", vk: 0x57), KeyDef("E", vk: 0x45), KeyDef("R", vk: 0x52),
            KeyDef("T", vk: 0x54), KeyDef("Y", vk: 0x59), KeyDef("U", vk: 0x55), KeyDef("I", vk: 0x49),
            KeyDef("O", vk: 0x4F), KeyDef("P", vk: 0x50), KeyDef("[", vk: 0xDB), KeyDef("]", vk: 0xDD),
            KeyDef("\\", vk: 0xDC, units: 1.5),
            KeyDef("PgUp", vk: 0x21)
        ],
        [
            KeyDef("Caps", vk: 0x14, units: 1.75),
            KeyDef("A", vk: 0x41), KeyDef("S", vk: 0x53), KeyDef("D", vk: 0x44), KeyDef("F", vk: 0x46),
            KeyDef("G", vk: 0x47), KeyDef("H", vk: 0x48), KeyDef("J", vk: 0x4A), KeyDef("K", vk: 0x4B),
            KeyDef("L", vk: 0x4C), KeyDef(";", vk: 0xBA), KeyDef("'", vk: 0xDE),
            KeyDef("Enter", vk: 0x0D, units: 2.25),
            KeyDef("PgDn", vk: 0x22)
        ],
        [
            KeyDef("Shift", vk: 0xA0, units: 2.25, mod: 0x01),
            KeyDef("Z", vk: 0x5A), KeyDef("X", vk: 0x58), KeyDef("C", vk: 0x43), KeyDef("V", vk: 0x56),
            KeyDef("B", vk: 0x42), KeyDef("N", vk: 0x4E), KeyDef("M", vk: 0x4D), KeyDef(",", vk: 0xBC),
            KeyDef(".", vk: 0xBE), KeyDef("/", vk: 0xBF),
            KeyDef("Shift", vk: 0xA1, units: 1.75, mod: 0x01),
            KeyDef("↑", vk: 0x26),
            KeyDef("End", vk: 0x23)
        ],
        [
            KeyDef("Ctrl", vk: 0xA2, units: 1.25, mod: 0x02),
            KeyDef("Win", vk: 0x5B, units: 1.25, mod: 0x08),
            KeyDef("Alt", vk: 0xA4, units: 1.25, mod: 0x04),
            KeyDef("Space", vk: 0x20, units: 6.25),
            KeyDef("Alt", vk: 0xA5, units: 1.0, mod: 0x04),
            KeyDef("Fn", vk: 0x5D, units: 1.0),
            KeyDef("Ctrl", vk: 0xA3, units: 1.0, mod: 0x02),
            KeyDef("←", vk: 0x25),
            KeyDef("↓", vk: 0x28),
            KeyDef("→", vk: 0x27)
        ]
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupUI()
    }

    private func setupUI() {
        backgroundColor = UIColor(white: 0.08, alpha: keyboardAlpha)
        layer.cornerRadius = 14
        layer.borderWidth = 1
        layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        clipsToBounds = true

        headerBar.translatesAutoresizingMaskIntoConstraints = false
        headerBar.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        addSubview(headerBar)

        let dragLabel = UILabel()
        dragLabel.translatesAutoresizingMaskIntoConstraints = false
        dragLabel.text = "⠿ FlashLink 75% PC 鍵盤（拖動頂欄移動 · 雙擊修飾鍵鎖定）"
        dragLabel.font = .systemFont(ofSize: 11, weight: .medium)
        dragLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        headerBar.addSubview(dragLabel)

        let alphaBtn = UIButton(type: .system)
        alphaBtn.translatesAutoresizingMaskIntoConstraints = false
        alphaBtn.setTitle("透明度", for: .normal)
        alphaBtn.titleLabel?.font = .systemFont(ofSize: 11, weight: .semibold)
        alphaBtn.tintColor = .white
        alphaBtn.addTarget(self, action: #selector(cycleOpacity), for: .touchUpInside)
        headerBar.addSubview(alphaBtn)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleHeaderDrag(_:)))
        headerBar.addGestureRecognizer(pan)

        keysContainer.translatesAutoresizingMaskIntoConstraints = false
        keysContainer.axis = .vertical
        keysContainer.distribution = .fillEqually
        keysContainer.spacing = 4
        addSubview(keysContainer)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 28),

            dragLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 10),
            dragLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            alphaBtn.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -10),
            alphaBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            keysContainer.topAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: 5),
            keysContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            keysContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            keysContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])

        buildRows()
    }

    private func buildRows() {
        for row in rows {
            let rowStack = UIStackView()
            rowStack.axis = .horizontal
            rowStack.spacing = 3
            rowStack.distribution = .fill

            var firstButton: UIButton?
            var firstUnits: CGFloat = 1.0

            for key in row {
                let btn = makeKeyButton(key)
                rowStack.addArrangedSubview(btn)
                if let first = firstButton {
                    btn.widthAnchor.constraint(equalTo: first.widthAnchor, multiplier: key.units / firstUnits).isActive = true
                } else {
                    firstButton = btn
                    firstUnits = key.units
                }
            }
            keysContainer.addArrangedSubview(rowStack)
        }
    }

    private func makeKeyButton(_ key: KeyDef) -> UIButton {
        let btn = UIButton(type: .custom)
        btn.setTitle(key.label, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: key.label.count > 2 ? 10 : 12, weight: .semibold)
        btn.titleLabel?.adjustsFontSizeToFitWidth = true
        btn.titleLabel?.minimumScaleFactor = 0.65
        btn.setTitleColor(.white, for: .normal)
        btn.backgroundColor = key.isActionCollapse
            ? UIColor.systemPink.withAlphaComponent(0.55)
            : UIColor.white.withAlphaComponent(0.14)
        btn.layer.cornerRadius = 6
        btn.tag = Int(key.vk)

        if key.isActionCollapse {
            btn.addTarget(self, action: #selector(collapseTapped), for: .touchUpInside)
            return btn
        }

        if key.modifierBit != 0 {
            modButtons[key.modifierBit, default: []].append(btn)
            btn.accessibilityValue = "\(key.modifierBit)"
            btn.addTarget(self, action: #selector(modKeyTapped(_:)), for: .touchUpInside)
        } else {
            btn.addTarget(self, action: #selector(normalKeyDown(_:)), for: .touchDown)
            btn.addTarget(self, action: #selector(normalKeyUp(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
        return btn
    }

    @objc private func collapseTapped() {
        onCollapseRequested?()
    }

    @objc private func cycleOpacity() {
        if keyboardAlpha > 0.8 { keyboardAlpha = 0.62 }
        else if keyboardAlpha > 0.5 { keyboardAlpha = 0.38 }
        else { keyboardAlpha = 0.88 }
        backgroundColor = UIColor(white: 0.08, alpha: keyboardAlpha)
    }

    @objc private func handleHeaderDrag(_ g: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        let delta = g.translation(in: parent)
        g.setTranslation(.zero, in: parent)
        var nextCenter = CGPoint(x: center.x + delta.x, y: center.y + delta.y)
        let halfW = bounds.width / 2
        let halfH = bounds.height / 2
        nextCenter.x = max(halfW + 4, min(parent.bounds.width - halfW - 4, nextCenter.x))
        nextCenter.y = max(halfH + 4, min(parent.bounds.height - halfH - 4, nextCenter.y))
        center = nextCenter
    }

    @objc private func modKeyTapped(_ sender: UIButton) {
        guard let str = sender.accessibilityValue, let bit = Int8(str) else { return }
        let now = CACurrentMediaTime()
        let prevTap = lastModTapTime[bit] ?? 0
        lastModTapTime[bit] = now

        if (lockedModifiers & bit) != 0 {
            lockedModifiers &= ~bit
            stickyModifiers &= ~bit
        } else if (stickyModifiers & bit) != 0 && (now - prevTap) < 0.45 {
            lockedModifiers |= bit
            stickyModifiers |= bit
        } else if (stickyModifiers & bit) != 0 {
            stickyModifiers &= ~bit
        } else {
            stickyModifiers |= bit
        }
        refreshModifierAppearance()
    }

    @objc private func normalKeyDown(_ sender: UIButton) {
        sender.backgroundColor = UIColor.white.withAlphaComponent(0.36)
        let vk = UInt16(sender.tag)
        sendVk(vk, down: true)

        repeatTimer?.invalidate()
        activeRepeatVk = vk
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            guard let self, self.activeRepeatVk == vk else { return }
            self.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.055, repeats: true) { [weak self] _ in
                self?.sendVk(vk, down: true)
            }
        }
    }

    @objc private func normalKeyUp(_ sender: UIButton) {
        sender.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        repeatTimer?.invalidate()
        repeatTimer = nil
        activeRepeatVk = 0

        let vk = UInt16(sender.tag)
        sendVk(vk, down: false)

        if stickyModifiers != lockedModifiers {
            stickyModifiers = lockedModifiers
            refreshModifierAppearance()
        }
    }

    private func sendVk(_ vk: UInt16, down: Bool) {
        let code = Int16(bitPattern: 0x8000 | vk)
        let action: Int8 = down ? 0x03 : 0x04 // KEY_ACTION_DOWN : KEY_ACTION_UP
        _ = fl_ml_send_keyboard(code, action, stickyModifiers)
    }

    private func refreshModifierAppearance() {
        for (bit, buttons) in modButtons {
            let isLocked = (lockedModifiers & bit) != 0
            let isSticky = (stickyModifiers & bit) != 0
            for b in buttons {
                if isLocked {
                    b.backgroundColor = UIColor.systemPink.withAlphaComponent(0.75)
                } else if isSticky {
                    b.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.65)
                } else {
                    b.backgroundColor = UIColor.white.withAlphaComponent(0.14)
                }
            }
        }
    }
}
