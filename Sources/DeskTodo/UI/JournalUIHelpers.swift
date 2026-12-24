import AppKit
import DeskTodoCore

enum JournalDateFormat {
    static func weekdayName(_ date: LocalDate) -> String {
        switch date.weekday() {
        case .monday: return "星期一"
        case .tuesday: return "星期二"
        case .wednesday: return "星期三"
        case .thursday: return "星期四"
        case .friday: return "星期五"
        case .saturday: return "星期六"
        case .sunday: return "星期日"
        }
    }

    static func longDate(_ date: LocalDate) -> String {
        "\(date.year)年\(date.month)月\(date.day)日 · \(weekdayName(date))"
    }
}

enum JournalUI {
    static func color(forHex hex: String?, fallback: NSColor = Palette.accent) -> NSColor {
        guard let hex, let color = NSColor(hex: hex) else { return fallback }
        return color
    }

    static func wrappingLabel(
        _ text: String = "",
        font: NSFont,
        color: NSColor
    ) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.isSelectable = false
        label.isEditable = false
        label.refusesFirstResponder = true
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        return label
    }

    static func singleLineLabel(
        _ text: String = "",
        font: NSFont,
        color: NSColor
    ) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.isSelectable = false
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    static func textField(placeholder: String) -> InputTextField {
        let field = InputTextField()
        configureInlineTextField(
            field,
            font: Typography.editorField,
            textColor: Palette.ink,
            placeholder: placeholder
        )
        field.appearance = NSAppearance(named: .aqua)
        return field
    }

    static func wrappedHeight(
        _ text: String,
        font: NSFont,
        width: CGFloat
    ) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        // NSTextField's wrapping cell needs a few extra points beyond the
        // string bounding box before it renders the final line.
        return Draw.wrappedTextSize(text, font: font, width: max(30, width - Typography.spacing(4))).height + 4
    }

    /// Lays out compact buttons left-to-right in a flipped coordinate space,
    /// wrapping to a new row when the available width is exhausted.
    @discardableResult
    static func flowButtons(
        _ buttons: [NSButton],
        x: CGFloat,
        startY: CGFloat,
        maxWidth: CGFloat,
        gap: CGFloat? = nil,
        rowGap: CGFloat? = nil
    ) -> CGFloat {
        let itemGap = gap ?? Typography.spacing(6)
        let lineGap = rowGap ?? Typography.spacing(6)
        let limit = max(40, maxWidth)
        var cursorX = x
        var cursorY = startY
        var rowHeight: CGFloat = 0
        for button in buttons where !button.isHidden {
            let intrinsic = button.intrinsicContentSize
            let width = min(max(Typography.spacing(36), intrinsic.width), limit)
            let height = max(Typography.spacing(24), intrinsic.height)
            if cursorX > x + 0.5, cursorX + width > x + limit + 0.5 {
                cursorX = x
                cursorY += rowHeight + lineGap
                rowHeight = 0
            }
            button.frame = NSRect(x: cursorX, y: cursorY, width: width, height: height)
            cursorX += width + itemGap
            rowHeight = max(rowHeight, height)
        }
        return cursorY + rowHeight
    }

    static func confirmDeleteEntry(_ entry: JournalEntry, parentWindow: NSWindow?) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "删除这条记录？"
        alert.informativeText = "「\(entry.text)」删除后无法恢复。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "删除")
        if let parentWindow {
            alert.window.level = parentWindow.level
        }
        return alert.runModal() == .alertSecondButtonReturn
    }

    static func confirmDeleteCollection(_ collection: JournalCollection, parentWindow: NSWindow?) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "删除合集「\(collection.name)」？"
        alert.informativeText = "合集内的条目会保留并移到创建当天的日志，不会删除任何记录。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "删除")
        if let parentWindow {
            alert.window.level = parentWindow.level
        }
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Inline save feedback text used by reflection editors.
    static func outcomeMessage(_ outcome: JournalSaveOutcome, emptyNote: Bool = false) -> (text: String, isError: Bool) {
        switch outcome {
        case .saved:
            return ("已保存", false)
        case .unchanged:
            return ("内容未更改", false)
        case .failed(let message):
            return ("\(message)；草稿已保留，可重试或放弃草稿", true)
        }
    }
}

/// Scroll view used by reflection editors. When the editor's text fits inside
/// its fixed height, wheel / trackpad scrolling is handed to the enclosing
/// page scroll view instead of being swallowed by the inner scroll view.
final class JournalReflectionScrollView: NSScrollView {
    var canScrollVertically: Bool {
        let visibleHeight = contentSize.height
        let documentHeight = documentView?.frame.height ?? 0
        return visibleHeight > 1 && documentHeight > visibleHeight + 1
    }

    override func scrollWheel(with event: NSEvent) {
        if !canScrollVertically,
           let outer = enclosingScrollView,
           outer !== self {
            outer.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// NSTextView routes wheel events through its reflection scroll view so they
/// can bubble to the page when there is nothing to scroll inside the editor.
final class JournalReflectionTextView: NSTextView {
    override func scrollWheel(with event: NSEvent) {
        if let reflectionScroll = enclosingScrollView as? JournalReflectionScrollView {
            reflectionScroll.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// Multi-line reflection editor with the same paper styling as the card.
final class JournalReflectionEditor: NSView, NSTextViewDelegate {
    let textView = JournalReflectionTextView()
    private let scrollView = JournalReflectionScrollView()
    var onTextChange: (() -> Void)?
    var isWritable: Bool = true {
        didSet { applyWritableState() }
    }
    private var isApplyingProgrammaticText = false
    private var lastEditorWidth: CGFloat = -1

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.backgroundColor = Palette.surface.cgColor
        layer?.borderColor = Palette.hairline.cgColor
        layer?.borderWidth = 1
        layer?.masksToBounds = true

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.contentView.drawsBackground = false

        textView.delegate = self
        textView.isRichText = false
        textView.font = Typography.reviewText
        textView.textColor = Palette.ink
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        let inset = Typography.spacing(8)
        textView.textContainerInset = NSSize(width: inset, height: inset)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 2
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.typingAttributes = [
            .font: Typography.reviewText,
            .foregroundColor: Palette.ink
        ]
        textView.setAccessibilityLabel("反思输入")
        scrollView.documentView = textView
        addSubview(scrollView)
        applyWritableState()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func applyWritableState() {
        textView.isSelectable = true
        textView.isEditable = isWritable
        if !isWritable, window?.firstResponder === textView {
            window?.makeFirstResponder(nil)
        }
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        let contentSize = scrollView.contentSize
        textView.minSize = NSSize(width: contentSize.width, height: 0)
        textView.maxSize = NSSize(width: contentSize.width, height: .greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(
            width: contentSize.width,
            height: .greatestFiniteMagnitude
        )
        if textView.frame.width != contentSize.width {
            textView.frame = NSRect(
                x: 0,
                y: 0,
                width: contentSize.width,
                height: max(textView.frame.height, contentSize.height)
            )
        }
        lastEditorWidth = contentSize.width
    }

    var string: String {
        get { textView.string }
        set {
            isApplyingProgrammaticText = true
            let font = Typography.reviewText
            let attributed = NSAttributedString(
                string: newValue,
                attributes: [
                    .font: font,
                    .foregroundColor: Palette.ink
                ]
            )
            textView.font = font
            textView.textStorage?.setAttributedString(attributed)
            textView.typingAttributes = [
                .font: font,
                .foregroundColor: Palette.ink
            ]
            textView.undoManager?.removeAllActions()
            isApplyingProgrammaticText = false
        }
    }

    func applyTypographyChange() {
        let current = textView.string
        let font = Typography.reviewText
        textView.font = font
        let range = NSRange(location: 0, length: (current as NSString).length)
        if let storage = textView.textStorage {
            storage.addAttribute(.font, value: font, range: range)
        }
        let inset = Typography.spacing(8)
        textView.textContainerInset = NSSize(width: inset, height: inset)
        textView.typingAttributes = [
            .font: font,
            .foregroundColor: Palette.ink
        ]
        needsLayout = true
    }

    func textDidChange(_ notification: Notification) {
        guard isWritable, !isApplyingProgrammaticText else { return }
        onTextChange?()
    }

    // MARK: - Debug hooks

    var debugScrollView: JournalReflectionScrollView { scrollView }
    var debugCanScrollInternally: Bool { scrollView.canScrollVertically }
    var debugIsEditable: Bool { textView.isEditable }
}

/// A page hosted by `RootView`'s shared main-window scroll view.
protocol JournalDocumentPage: NSView {
    var pageScrollKey: String { get }
    @discardableResult
    func updateLayout(width: CGFloat) -> CGFloat
    func applyTypographyChange()
    func reloadFromStorePreservingState()
}

struct JournalEventOption: Equatable {
    let id: UUID
    let title: String
}

enum JournalDetailText {
    /// All events available as optional parents for a task, with location so
    /// duplicate event titles can still be told apart in selectors.
    static func eventOptions(for store: BulletJournalStore) -> [JournalEventOption] {
        store.eventEntries().map { event in
            let location = shortLocationTitle(event.location, store: store)
            return JournalEventOption(
                id: event.id,
                title: "○ \(event.text) · \(location)"
            )
        }
    }

    /// Extra provenance/detail text displayed below an entry row.
    static func make(
        for entry: JournalEntry,
        store: BulletJournalStore,
        inCollectionID: UUID? = nil,
        includesAssignedTasks: Bool = true
    ) -> String? {
        var parts: [String] = []
        let names = entry.collectionIds.compactMap { store.collection(id: $0)?.name }
        if !names.isEmpty {
            parts.append("合集：\(names.joined(separator: "、"))")
        }
        if entry.kind == .task,
           let eventID = entry.eventId,
           let parentEvent = store.entry(id: eventID),
           parentEvent.kind == .event {
            parts.append("归属事件：○ \(parentEvent.text)")
        }
        if entry.kind == .event, includesAssignedTasks {
            let assignedTasks = store.tasks(assignedToEvent: entry.id)
                .filter { !$0.isArchivedTaskState }
            if !assignedTasks.isEmpty {
                let summary = assignedTasks.map { task -> String in
                    switch task.state {
                    case .open:
                        return "\(task.kind.symbol) \(task.text)"
                    case .completed:
                        return "\(task.kind.symbol)× \(task.text)（已完成）"
                    case .cancelled:
                        return "\(task.kind.symbol)~ \(task.text)（已取消）"
                    case .migrated, .scheduled:
                        return "\(task.kind.symbol) \(task.text)（\(task.state.title)）"
                    }
                }.joined(separator: "、")
                parts.append("归属任务（\(assignedTasks.count)）：\(summary)")
            }
        }
        if let from = entry.migratedFromId, let source = store.entry(id: from) {
            parts.append("来自 \(JournalDetailText.locationTitle(source.location, store: store))")
        }
        if let to = entry.migratedToId, let target = store.entry(id: to) {
            parts.append("已迁移到 \(JournalDetailText.locationTitle(target.location, store: store))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func shortLocationTitle(_ location: JournalEntryLocation, store: BulletJournalStore) -> String {
        switch location {
        case .daily(let date):
            return "\(date.month)月\(date.day)日"
        case .monthly(let month):
            return "\(month.year)年\(month.month)月月志"
        case .future(let month):
            return "\(month.year)年\(month.month)月未来志"
        case .collection(let id):
            return "合集「\(store.collection(id: id)?.name ?? "已删除")」"
        }
    }

    static func locationTitle(_ location: JournalEntryLocation, store: BulletJournalStore) -> String {
        switch location {
        case .daily(let date): return "日记（\(date.iso)）"
        case .monthly(let month): return "月日志（\(month.title)）"
        case .future(let month): return "未来日志（\(month.title)）"
        case .collection(let id): return "合集「\(store.collection(id: id)?.name ?? "已删除")」"
        }
    }
}
