import AppKit
import DeskTodoCore

// MARK: - Shared sheet window

final class PlanSheetWindow: NSPanel {
    var onCancel: (() -> Void)?

    init(contentSize: NSSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        level = .floating
        // Sheets always use the fixed light paper palette, so native controls
        // (popups, segmented controls, checkboxes) must not switch to dark mode.
        appearance = NSAppearance(named: .aqua)
        backgroundColor = Palette.paper
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isMovableByWindowBackground = true
        hasShadow = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

final class SheetFormView: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Palette.paper.setFill()
        bounds.fill()
    }
}

enum PlanSheet {
    /// Preferred sheet width grows with the font scale and is capped to the
    /// current display's visible width with a small margin.
    static func preferredWidth(_ base: CGFloat) -> CGFloat {
        let scale = CGFloat(FontScale.clamped(Double(Typography.scale)))
        let screenWidth = NSScreen.main?.visibleFrame.width ?? 1440
        let available = max(240, screenWidth - Typography.spacing(32))
        return min(max(base, ceil(base * scale)), available)
    }

    static var horizontalPadding: CGFloat { Typography.spacing(22) }

    static func present(_ panel: NSPanel, parentWindow: NSWindow?, focus: NSView?) {
        let size = panel.frame.size
        if let parentWindow, parentWindow.isVisible {
            let parentFrame = parentWindow.frame
            let screen = parentWindow.screen ?? NSScreen.main
            var origin = NSPoint(
                x: parentFrame.midX - size.width / 2,
                y: parentFrame.midY - size.height / 2
            )
            if let visible = screen?.visibleFrame {
                let minX = visible.minX + 8
                let minY = visible.minY + 8
                let maxX = max(minX, visible.maxX - size.width - 8)
                let maxY = max(minY, visible.maxY - size.height - 8)
                origin.x = min(max(origin.x, minX), maxX)
                origin.y = min(max(origin.y, minY), maxY)
            }
            panel.setFrameOrigin(NSPoint(x: origin.x.rounded(), y: origin.y.rounded()))
        } else if let visible = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(
                NSPoint(
                    x: (visible.midX - size.width / 2).rounded(),
                    y: (visible.midY - size.height / 2).rounded()
                )
            )
        } else {
            panel.center()
        }
        panel.makeKeyAndOrderFront(nil)
        if let focus {
            panel.makeFirstResponder(focus)
        }
        _ = NSApp.runModal(for: panel)
        panel.orderOut(nil)
    }

    static func finish(_ panel: NSPanel, code: NSApplication.ModalResponse = .OK) {
        NSApp.stopModal(withCode: code)
        panel.orderOut(nil)
    }

    static func resizeKeepingTop(_ panel: NSPanel, contentSize: NSSize) {
        let top = panel.frame.maxY
        let originX = panel.frame.minX
        panel.setContentSize(contentSize)
        panel.setFrameOrigin(NSPoint(x: originX, y: top - panel.frame.height))
    }
}

enum SheetStyle {
    static func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Typography.sheetTitle
        label.textColor = Palette.ink
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    static func label(_ text: String, font: NSFont = Typography.sheetLabel, color: NSColor = Palette.inkSecondary) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    static func wrappingLabel(_ text: String, font: NSFont = Typography.sheetHint, color: NSColor = Palette.inkSecondary) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.isSelectable = false
        label.isEditable = false
        label.refusesFirstResponder = true
        label.maximumNumberOfLines = 0
        return label
    }

    static var buttonHeight: CGFloat {
        max(Typography.spacing(30), PillButton.height(for: "保存"))
    }

    static func wrappedHeight(
        _ text: String,
        font: NSFont = Typography.sheetHint,
        width: CGFloat,
        lineSpacing: CGFloat = 2
    ) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.lineBreakMode = .byWordWrapping
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: max(20, width), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: style]
        )
        return ceil(rect.height)
    }
}
