import AppKit
import DeskTodoCore

/// Header above the completed tasks: label, count, and "清除已完成".
final class SectionHeaderView: NSView {
    var onClear: (() -> Void)?
    var debugClearButton: NSButton { clearButton }

    private let count: Int
    private let clearButton = PillButton()

    override var isFlipped: Bool { true }

    init(count: Int) {
        self.count = count
        super.init(frame: .zero)
        clearButton.titleText = "清除已完成"
        clearButton.toolTip = "删除所有已完成的任务"
        clearButton.target = self
        clearButton.action = #selector(clearPressed)
        addSubview(clearButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let size = clearButton.intrinsicContentSize
        clearButton.frame = NSRect(
            x: bounds.width - 6 - size.width,
            y: ((bounds.height - size.height) / 2).rounded(),
            width: size.width,
            height: size.height
        )
    }

    @objc private func clearPressed() {
        onClear?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let label = "已完成"
        let labelSize = Draw.textSize(label, font: Typography.section)
        let labelY = ((bounds.height - labelSize.height) / 2).rounded()
        Draw.text(label, at: NSPoint(x: 12, y: labelY), font: Typography.section, color: Palette.inkSecondary)

        let countString = "\(count)"
        let countSize = Draw.textSize(countString, font: Typography.meta)
        Draw.text(
            countString,
            at: NSPoint(
                x: 12 + labelSize.width + 7,
                y: ((bounds.height - countSize.height) / 2).rounded()
            ),
            font: Typography.meta,
            color: Palette.inkTertiary
        )
    }
}

/// Scrolling document view. It owns the row and section-header subviews and
/// computes its own height for the given width; everything else is drawn.
final class ListView: NSView {
    var onToggle: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onCommitEdit: ((UUID, String) -> Void)?
    var onClearCompleted: (() -> Void)?

    private var rowViews: [TodoRowView] = []
    private var headerViews: [SectionHeaderView] = []
    private var showsEmptyState = false
    private var showsAllDoneBanner = false
    private var allDoneBannerFrame: NSRect = .zero

    private let sideInset: CGFloat = 10

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)
    }

    /// Rebuilds rows and returns the required document height.
    @discardableResult
    func reload(
        pending: [TodoItem],
        completed: [TodoItem],
        width: CGFloat,
        viewportHeight: CGFloat
    ) -> CGFloat {
        rowViews.forEach { $0.removeFromSuperview() }
        headerViews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()
        headerViews.removeAll()
        showsEmptyState = false
        showsAllDoneBanner = false

        if pending.isEmpty && completed.isEmpty {
            showsEmptyState = true
            needsDisplay = true
            return max(viewportHeight, 1)
        }

        let rowWidth = max(80, width - sideInset * 2)
        var y: CGFloat = 10

        if pending.isEmpty {
            showsAllDoneBanner = true
            allDoneBannerFrame = NSRect(x: sideInset, y: y, width: rowWidth, height: 50)
            y += 50 + 6
        } else {
            for item in pending {
                let rowHeight = TodoRowView.height(for: item, rowWidth: rowWidth)
                let row = makeRow(item: item, frame: NSRect(x: sideInset, y: y, width: rowWidth, height: rowHeight))
                addSubview(row)
                rowViews.append(row)
                y += rowHeight
            }
        }

        if !completed.isEmpty {
            if !pending.isEmpty { y += 10 }
            let header = SectionHeaderView(count: completed.count)
            header.frame = NSRect(x: sideInset, y: y, width: rowWidth, height: 36)
            header.onClear = { [weak self] in self?.onClearCompleted?() }
            addSubview(header)
            headerViews.append(header)
            header.needsLayout = true
            header.layoutSubtreeIfNeeded()
            y += 36

            for item in completed {
                let rowHeight = TodoRowView.height(for: item, rowWidth: rowWidth)
                let row = makeRow(item: item, frame: NSRect(x: sideInset, y: y, width: rowWidth, height: rowHeight))
                addSubview(row)
                rowViews.append(row)
                y += rowHeight
            }
        }

        y += 10
        needsDisplay = true
        return max(y, viewportHeight)
    }

    private func makeRow(item: TodoItem, frame: NSRect) -> TodoRowView {
        let row = TodoRowView(item: item, frame: frame)
        row.onToggle = { [weak self] id in self?.onToggle?(id) }
        row.onDelete = { [weak self] id in self?.onDelete?(id) }
        row.onCommitEdit = { [weak self] id, title in self?.onCommitEdit?(id, title) }
        row.needsLayout = true
        row.layoutSubtreeIfNeeded()
        return row
    }

    // MARK: - Debug hooks

    var debugRows: [TodoRowView] { rowViews }
    var debugHeaders: [SectionHeaderView] { headerViews }

    func debugSetFirstRowHovered() {
        rowViews.first?.setHoveredForDebug(true)
    }

    func debugBeginEditingFirstRow() {
        rowViews.first?.beginEditingForDebug()
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        if showsEmptyState {
            drawEmptyState()
            return
        }
        if showsAllDoneBanner {
            drawAllDoneBanner()
        }
    }

    private func drawAllDoneBanner() {
        let rect = allDoneBannerFrame
        Draw.fillRoundedRect(rect, radius: 12, color: Palette.accentSoft)

        let circle = NSRect(x: rect.minX + 16, y: (rect.midY - 11).rounded(), width: 22, height: 22)
        Palette.accent.setFill()
        NSBezierPath(ovalIn: circle).fill()

        let check = NSBezierPath()
        check.move(to: NSPoint(x: circle.minX + 6, y: circle.midY + 0.5))
        check.line(to: NSPoint(x: circle.minX + 9.5, y: circle.midY + 4))
        check.line(to: NSPoint(x: circle.minX + 16, y: circle.midY - 3.5))
        check.lineWidth = 1.8
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        NSColor.white.setStroke()
        check.stroke()

        let text = "都完成了，今天辛苦了。"
        let size = Draw.textSize(text, font: Typography.banner)
        Draw.text(
            text,
            at: NSPoint(x: circle.maxX + 12, y: (rect.midY - size.height / 2).rounded()),
            font: Typography.banner,
            color: Palette.ink
        )
    }

    private func drawEmptyState() {
        let centerX = bounds.midX
        let title = "桌面清空了"
        let body = "写下今天第一件想完成的小事。"
        let titleSize = Draw.textSize(title, font: Typography.emptyTitle)
        let bodySize = Draw.textSize(body, font: Typography.emptyBody)
        let circleSide: CGFloat = 64
        let gapAfterCircle: CGFloat = 18
        let gapAfterTitle: CGFloat = 7
        let blockHeight = circleSide + gapAfterCircle + titleSize.height + gapAfterTitle + bodySize.height
        let top = ((bounds.height - blockHeight) / 2 - 4).rounded()

        let circle = NSRect(x: (centerX - circleSide / 2).rounded(), y: top, width: circleSide, height: circleSide)
        let ring = NSBezierPath(ovalIn: circle.insetBy(dx: 1, dy: 1))
        Palette.ink.withAlphaComponent(0.14).setStroke()
        ring.lineWidth = 1.5
        ring.stroke()

        let check = NSBezierPath()
        check.move(to: NSPoint(x: centerX - 13.5, y: circle.midY + 1))
        check.line(to: NSPoint(x: centerX - 4, y: circle.midY + 10.5))
        check.line(to: NSPoint(x: centerX + 14.5, y: circle.midY - 10))
        check.lineWidth = 2.6
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        Palette.accent.setStroke()
        check.stroke()

        let titleTop = circle.maxY + gapAfterCircle
        Draw.centeredText(title, centerX: centerX, top: titleTop, font: Typography.emptyTitle, color: Palette.ink)
        Draw.centeredText(
            body,
            centerX: centerX,
            top: titleTop + titleSize.height + gapAfterTitle,
            font: Typography.emptyBody,
            color: Palette.inkSecondary
        )
    }
}
