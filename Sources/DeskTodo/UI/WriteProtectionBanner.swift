import AppKit
import DeskTodoCore

/// Persistent, non-modal warning shown while journal mutations are protected
/// (unsupported data/version, failed first migration, or failed recovery).
final class WriteProtectionBanner: NSView {
    let messageLabel = JournalUI.wrappingLabel(
        "",
        font: Typography.sheetHint,
        color: Palette.danger
    )
    let actionButton = PillButton(title: "重新尝试迁移", prominent: true)
    var onAction: (() -> Void)?

    private(set) var protection: JournalWriteProtection?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Typography.spacing(10)
        layer?.masksToBounds = true
        messageLabel.maximumNumberOfLines = 0
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.setAccessibilityLabel("数据写保护提示")
        addSubview(messageLabel)
        actionButton.appearance = NSAppearance(named: .aqua)
        actionButton.target = self
        actionButton.action = #selector(actionPressed)
        addSubview(actionButton)
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func messageText(for protection: JournalWriteProtection) -> String {
        "\(protection.title)：\(protection.message)"
    }

    private static func actionTitle(for protection: JournalWriteProtection) -> String {
        protection.canRetryMigration ? "重新尝试迁移" : "重新载入"
    }

    private static func textHeight(for protection: JournalWriteProtection, width: CGFloat) -> CGFloat {
        let text = messageText(for: protection)
        return max(
            ceil(Typography.lineHeight(Typography.sheetHint)),
            Draw.wrappedTextSize(text, font: Typography.sheetHint, width: max(40, width)).height
        )
    }

    static func height(forWidth width: CGFloat, protection: JournalWriteProtection?) -> CGFloat {
        guard let protection else { return 0 }
        let pad = Typography.spacing(12)
        let inner = max(40, width - pad * 2)
        let textH = textHeight(for: protection, width: inner)
        let buttonH = max(
            Typography.spacing(26),
            PillButton.height(for: actionTitle(for: protection))
        )
        return pad + textH + Typography.spacing(8) + buttonH + pad
    }

    func update(protection: JournalWriteProtection?) {
        self.protection = protection
        guard let protection else {
            isHidden = true
            messageLabel.stringValue = ""
            actionButton.titleText = "重新尝试迁移"
            frame = .zero
            return
        }
        isHidden = false
        messageLabel.stringValue = Self.messageText(for: protection)
        actionButton.titleText = Self.actionTitle(for: protection)
        actionButton.toolTip = protection.canRetryMigration
            ? "重新读取原旧版文件并尝试迁移；不会覆盖已成功迁入的数据"
            : "重新从磁盘读取日志文件；如果原文件已修复或被替换，可恢复正常编辑"
        needsLayout = true
        needsDisplay = true
    }

    func applyTypographyChange() {
        messageLabel.font = Typography.sheetHint
        actionButton.invalidateIntrinsicContentSize()
        needsLayout = true
    }

    @discardableResult
    func updateLayout(width: CGFloat) -> CGFloat {
        guard let protection else { return 0 }
        let pad = Typography.spacing(12)
        let inner = max(40, width - pad * 2)
        let textH = Self.textHeight(for: protection, width: inner)
        messageLabel.font = Typography.sheetHint
        messageLabel.frame = NSRect(x: pad, y: pad, width: inner, height: textH + 2)

        let title = Self.actionTitle(for: protection)
        actionButton.titleText = title
        let buttonH = max(Typography.spacing(26), PillButton.height(for: title))
        let buttonW = min(inner, max(Typography.spacing(92), ceil(actionButton.intrinsicContentSize.width)))
        actionButton.frame = NSRect(
            x: width - pad - buttonW,
            y: pad + textH + Typography.spacing(8),
            width: buttonW,
            height: buttonH
        )
        return Self.height(forWidth: width, protection: protection)
    }

    override func layout() {
        super.layout()
        if bounds.width > 1, protection != nil {
            _ = updateLayout(width: bounds.width)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard protection != nil else { return }
        Draw.fillRoundedRect(
            bounds.insetBy(dx: 0.5, dy: 0.5),
            radius: Typography.spacing(10),
            color: Palette.danger.withAlphaComponent(0.075)
        )
        Draw.strokeRoundedRect(
            bounds.insetBy(dx: 0.5, dy: 0.5),
            radius: Typography.spacing(10),
            color: Palette.danger.withAlphaComponent(0.38),
            lineWidth: 1
        )
    }

    @objc private func actionPressed() {
        onAction?()
    }

    // MARK: - Debug hooks

    var debugActionButton: NSButton { actionButton }
    var debugMessageLabel: NSTextField { messageLabel }
}
