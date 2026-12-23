import AppKit
import CoreGraphics
import DeskTodoCore

// MARK: - Shared text helpers

private enum StatsDraw {
    static func attributes(
        font: NSFont,
        color: NSColor,
        lineSpacing: CGFloat = 0,
        alignment: NSTextAlignment = .left,
        lineBreakMode: NSLineBreakMode = .byWordWrapping
    ) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.alignment = alignment
        style.lineBreakMode = lineBreakMode
        return [.font: font, .foregroundColor: color, .paragraphStyle: style]
    }

    static func wrappedHeight(
        _ text: String,
        font: NSFont,
        width: CGFloat,
        lineSpacing: CGFloat = 0
    ) -> CGFloat {
        Draw.wrappedTextSize(text, font: font, width: max(10, width), lineSpacing: lineSpacing).height
    }

    static func draw(
        _ text: String,
        in rect: NSRect,
        attributes: [NSAttributedString.Key: Any]
    ) {
        (text as NSString).draw(
            with: rect,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes
        )
    }
}

// MARK: - Period selector

/// Custom-drawn 日 / 周 / 月 segmented control. Native segmented controls do
/// not grow with the global font scale, so this measures the live typography.
final class StatsPeriodSelector: NSView {
    private(set) var selected: TimeStatsGranularity = .day
    var onSelect: ((TimeStatsGranularity) -> Void)?

    private let order: [TimeStatsGranularity] = [.day, .week, .month]
    private var segmentRects: [(TimeStatsGranularity, NSRect)] = []

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private static func title(for granularity: TimeStatsGranularity) -> String {
        switch granularity {
        case .day: return "日"
        case .week: return "周"
        case .month: return "月"
        }
    }

    static func preferredHeight() -> CGFloat {
        max(
            Typography.spacing(28),
            ceil(Typography.lineHeight(Typography.pill)) + Typography.spacing(10)
        )
    }

    override var intrinsicContentSize: NSSize {
        let widest = order
            .map { Draw.textSize(Self.title(for: $0), font: Typography.pill).width }
            .max() ?? 12
        let segmentWidth = max(Typography.spacing(38), ceil(widest) + Typography.spacing(18))
        return NSSize(
            width: segmentWidth * CGFloat(order.count) + Typography.spacing(6),
            height: Self.preferredHeight()
        )
    }

    func setSelected(_ granularity: TimeStatsGranularity) {
        guard granularity != selected else { return }
        selected = granularity
        needsDisplay = true
    }

    private func computeSegmentRects() {
        let inset = Typography.spacing(3)
        let track = bounds.insetBy(dx: inset, dy: inset)
        let count = CGFloat(order.count)
        let gap = Typography.spacing(2)
        let segmentWidth = max(10, (track.width - gap * (count - 1)) / count)
        var rects: [(TimeStatsGranularity, NSRect)] = []
        for (index, granularity) in order.enumerated() {
            let x = track.minX + CGFloat(index) * (segmentWidth + gap)
            rects.append((granularity, NSRect(x: x, y: track.minY, width: segmentWidth, height: track.height)))
        }
        segmentRects = rects
    }

    override func layout() {
        super.layout()
        computeSegmentRects()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        computeSegmentRects()
        let radius = min(Typography.spacing(8), bounds.height / 2)
        Draw.fillRoundedRect(bounds.insetBy(dx: 0.5, dy: 0.5), radius: radius, color: Palette.track)
        for (granularity, rect) in segmentRects {
            let isSelected = granularity == selected
            if isSelected {
                Draw.fillRoundedRect(
                    rect,
                    radius: min(Typography.spacing(6), rect.height / 2),
                    color: Palette.accent
                )
            }
            let title = Self.title(for: granularity)
            let size = Draw.textSize(title, font: Typography.pill)
            let origin = NSPoint(
                x: (rect.midX - size.width / 2).rounded(),
                y: (rect.midY - size.height / 2).rounded()
            )
            Draw.text(
                title,
                at: origin,
                font: Typography.pill,
                color: isSelected ? .white : Palette.inkSecondary
            )
        }
    }

    private func handleClick(at point: NSPoint) {
        computeSegmentRects()
        guard let match = segmentRects.first(where: { $0.1.contains(point) }) else { return }
        let granularity = match.0
        guard granularity != selected else { return }
        selected = granularity
        needsDisplay = true
        onSelect?(granularity)
    }

    override func mouseDown(with event: NSEvent) {
        handleClick(at: convert(event.locationInWindow, from: nil))
    }

    // MARK: Debug hooks

    var debugSegmentRects: [(TimeStatsGranularity, NSRect)] {
        computeSegmentRects()
        return segmentRects
    }

    func debugClick(_ granularity: TimeStatsGranularity) {
        computeSegmentRects()
        guard let rect = segmentRects.first(where: { $0.0 == granularity })?.1 else { return }
        handleClick(at: NSPoint(x: rect.midX, y: rect.midY))
    }
}

// MARK: - Range header

/// Wrapping period title ("2026年12月23日 · 周三", week range or month).
final class StatsRangeHeaderView: NSView {
    var titleText: String = "" {
        didSet {
            if oldValue != titleText { needsDisplay = true }
        }
    }

    override var isFlipped: Bool { true }

    func height(for width: CGFloat, lineSpacing: CGFloat? = nil) -> CGFloat {
        let spacing = lineSpacing ?? Typography.spacing(2)
        return StatsDraw.wrappedHeight(
            titleText,
            font: Typography.statsRange,
            width: max(20, width),
            lineSpacing: spacing
        ) + 2
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !titleText.isEmpty else { return }
        let attributes = StatsDraw.attributes(
            font: Typography.statsRange,
            color: Palette.ink,
            lineSpacing: Typography.spacing(2)
        )
        StatsDraw.draw(titleText, in: bounds.insetBy(dx: 0, dy: -0.5), attributes: attributes)
    }
}

// MARK: - Donut chart

/// Native CoreGraphics ring chart. Every sector is drawn from the category's
/// raw-second fraction; zero data means no sectors at all and the view is
/// hidden in favour of the empty state. The center shows the total actual time.
final class DonutChartView: NSView {
    struct Sector: Equatable {
        let categoryId: UUID
        let colorHex: String
        /// Raw fraction of total actual time (0…1).
        let fraction: Double
        /// Y-up view angle where this sector begins (clockwise sweep).
        let startAngle: CGFloat
        let endAngle: CGFloat
    }

    private(set) var sectors: [Sector] = []
    private(set) var selectedCategoryId: UUID?
    private(set) var totalSeconds: TimeInterval = 0
    private(set) var totalText: String = ""
    private(set) var captionText: String = "总实际时长"
    var onSelect: ((UUID) -> Void)?

    private(set) var chartCenter: CGPoint = .zero
    private(set) var outerRadius: CGFloat = 0
    private(set) var innerRadius: CGFloat = 0
    private(set) var selectionExpansion: CGFloat = 0

    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.image)
        setAccessibilityLabel("时间分类占比环形图")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(
        categories: [CategoryTimeStat],
        totalSeconds: TimeInterval,
        selectedCategoryId: UUID?,
        totalText: String
    ) {
        self.totalSeconds = totalSeconds
        self.totalText = totalText
        self.selectedCategoryId = selectedCategoryId
        rebuildSectors(categories)
        needsDisplay = true
    }

    private func rebuildSectors(_ categories: [CategoryTimeStat]) {
        let positive = categories.filter { $0.fraction > 0 }
        guard !positive.isEmpty else {
            sectors = []
            return
        }
        // Fractions are raw seconds / total seconds; normalize only for
        // floating-point boundary closure so sectors always tile the ring.
        let sum = positive.reduce(0) { $0 + $1.fraction }
        guard sum > 0 else {
            sectors = []
            return
        }
        let top = CGFloat.pi / 2
        var cumulative = 0.0
        var result: [Sector] = []
        for (index, category) in positive.enumerated() {
            let normalized = category.fraction / sum
            let startFraction = cumulative
            cumulative += normalized
            let startAngle = top - CGFloat(startFraction) * 2 * .pi
            let endAngle = index == positive.count - 1
                ? top - 2 * .pi
                : top - CGFloat(cumulative) * 2 * .pi
            result.append(
                Sector(
                    categoryId: category.categoryId,
                    colorHex: category.colorHex,
                    fraction: category.fraction,
                    startAngle: startAngle,
                    endAngle: endAngle
                )
            )
        }
        sectors = result
    }

    private func updateGeometry() {
        chartCenter = CGPoint(x: bounds.midX, y: bounds.midY)
        selectionExpansion = Typography.spacing(2)
        let available = max(1, min(bounds.width, bounds.height) / 2 - selectionExpansion - 1)
        outerRadius = available
        innerRadius = available * 0.66
    }

    override func layout() {
        super.layout()
        updateGeometry()
    }

    private func ringPath(
        outer: CGFloat,
        inner: CGFloat,
        startAngle: CGFloat,
        endAngle: CGFloat
    ) -> CGPath? {
        let sweep = startAngle - endAngle
        guard sweep > 0.000_1, outer > inner else { return nil }
        let path = CGMutablePath()
        let outerStart = CGPoint(
            x: chartCenter.x + cos(startAngle) * outer,
            y: chartCenter.y + sin(startAngle) * outer
        )
        path.move(to: outerStart)
        path.addArc(
            center: chartCenter,
            radius: outer,
            startAngle: startAngle,
            endAngle: endAngle,
            clockwise: true
        )
        let innerEnd = CGPoint(
            x: chartCenter.x + cos(endAngle) * inner,
            y: chartCenter.y + sin(endAngle) * inner
        )
        path.addLine(to: innerEnd)
        path.addArc(
            center: chartCenter,
            radius: inner,
            startAngle: endAngle,
            endAngle: startAngle,
            clockwise: false
        )
        path.closeSubpath()
        return path
    }

    /// Center text block measured from the live font; also used by tests to
    /// verify the labels stay inside the ring.
    func centerTextLayout() -> (total: NSRect, caption: NSRect) {
        updateGeometry()
        let textWidth = max(24, innerRadius * 1.9)
        let lineSpacing = Typography.spacing(1)
        let gap = Typography.spacing(2)
        let totalHeight = StatsDraw.wrappedHeight(
            totalText,
            font: Typography.statsDonutTotal,
            width: textWidth,
            lineSpacing: lineSpacing
        )
        let captionHeight = StatsDraw.wrappedHeight(
            captionText,
            font: Typography.statsDonutCaption,
            width: textWidth,
            lineSpacing: 0
        )
        let blockHeight = totalHeight + gap + captionHeight
        let bottom = chartCenter.y - blockHeight / 2
        let captionRect = NSRect(
            x: chartCenter.x - textWidth / 2,
            y: bottom,
            width: textWidth,
            height: captionHeight + 1
        )
        let totalRect = NSRect(
            x: chartCenter.x - textWidth / 2,
            y: bottom + captionHeight + gap,
            width: textWidth,
            height: totalHeight + 1
        )
        return (totalRect, captionRect)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext,
              bounds.width > 1, bounds.height > 1 else { return }
        updateGeometry()
        guard outerRadius > innerRadius else { return }

        // Neutral track underneath the ring.
        let track = CGMutablePath()
        track.addEllipse(in: CGRect(
            x: chartCenter.x - outerRadius,
            y: chartCenter.y - outerRadius,
            width: outerRadius * 2,
            height: outerRadius * 2
        ))
        track.addEllipse(in: CGRect(
            x: chartCenter.x - innerRadius,
            y: chartCenter.y - innerRadius,
            width: innerRadius * 2,
            height: innerRadius * 2
        ))
        context.addPath(track)
        context.setFillColor(Palette.track.cgColor)
        context.fillPath(using: .evenOdd)

        // Sector paths are proportioned from raw effective seconds.
        func fill(_ sector: Sector, outer: CGFloat) {
            guard let path = ringPath(
                outer: outer,
                inner: innerRadius,
                startAngle: sector.startAngle,
                endAngle: sector.endAngle
            ) else { return }
            let color = NSColor(hex: sector.colorHex) ?? Palette.accent
            context.addPath(path)
            context.setFillColor(color.cgColor)
            context.fillPath()
        }
        for sector in sectors {
            fill(sector, outer: outerRadius)
        }
        // Selected sector pops out slightly and is redrawn last.
        if let selectedCategoryId,
           let selected = sectors.first(where: { $0.categoryId == selectedCategoryId }) {
            fill(selected, outer: outerRadius + selectionExpansion)
        }

        // Center total actual time + caption.
        let layout = centerTextLayout()
        let totalAttributes = StatsDraw.attributes(
            font: Typography.statsDonutTotal,
            color: Palette.ink,
            lineSpacing: Typography.spacing(1),
            alignment: .center
        )
        let captionAttributes = StatsDraw.attributes(
            font: Typography.statsDonutCaption,
            color: Palette.inkSecondary,
            alignment: .center
        )
        StatsDraw.draw(totalText, in: layout.total, attributes: totalAttributes)
        StatsDraw.draw(captionText, in: layout.caption, attributes: captionAttributes)
    }

    // MARK: Click handling

    private func handleClick(at point: CGPoint) {
        updateGeometry()
        guard !sectors.isEmpty, outerRadius > innerRadius else { return }
        let dx = point.x - chartCenter.x
        let dy = point.y - chartCenter.y
        let distance = hypot(dx, dy)
        guard distance >= innerRadius - 2,
              distance <= outerRadius + selectionExpansion + 3 else { return }
        let angle = atan2(dy, dx)
        let twoPi = CGFloat.pi * 2
        for sector in sectors {
            var delta = (sector.startAngle - angle).truncatingRemainder(dividingBy: twoPi)
            if delta < 0 { delta += twoPi }
            let sweep = sector.startAngle - sector.endAngle
            if delta <= sweep + 0.000_5 || delta >= twoPi - 0.000_5 {
                onSelect?(sector.categoryId)
                return
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        handleClick(at: convert(event.locationInWindow, from: nil))
    }

    // MARK: Debug hooks

    var debugSectors: [Sector] { sectors }
    var debugChartCenter: CGPoint { updateGeometry(); return chartCenter }
    var debugInnerRadius: CGFloat { updateGeometry(); return innerRadius }
    var debugOuterRadius: CGFloat { updateGeometry(); return outerRadius }

    func debugSectorHitPoint(for sector: Sector, radiusFraction: CGFloat = 0.5) -> CGPoint {
        updateGeometry()
        let mid = (sector.startAngle + sector.endAngle) / 2
        let radius = innerRadius + (outerRadius - innerRadius) * radiusFraction
        return CGPoint(
            x: chartCenter.x + cos(mid) * radius,
            y: chartCenter.y + sin(mid) * radius
        )
    }

    func debugClick(at point: CGPoint) {
        handleClick(at: point)
    }
}

// MARK: - Legend

/// Interactive legend rows sorted by raw actual seconds descending. Shows a
/// color dot, category name, actual duration and percentage. On narrow widths
/// the metadata wraps beneath the name; rows are hit-tested for clicks.
final class StatsLegendView: NSView {
    private(set) var categories: [CategoryTimeStat] = []
    private(set) var selectedCategoryId: UUID?
    private var totalSeconds: TimeInterval = 0
    private(set) var rowRects: [NSRect] = []
    private(set) var nameRects: [NSRect] = []
    private(set) var metaRects: [NSRect] = []
    private(set) var dotRects: [NSRect] = []
    private(set) var metaTexts: [String] = []
    private(set) var contentHeight: CGFloat = 0
    var onSelect: ((UUID) -> Void)?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.list)
        setAccessibilityLabel("分类实际时长图例")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private static func metaText(for category: CategoryTimeStat) -> String {
        "\(TimeStatsFormat.durationText(seconds: category.totalSeconds)) · \(TimeStatsFormat.percentText(fraction: category.fraction))"
    }

    /// Lays out all rows for `width` and returns the required height.
    @discardableResult
    func update(
        categories: [CategoryTimeStat],
        selectedCategoryId: UUID?,
        totalSeconds: TimeInterval,
        width: CGFloat
    ) -> CGFloat {
        self.categories = categories
        self.selectedCategoryId = selectedCategoryId
        self.totalSeconds = totalSeconds
        layoutRows(width: max(40, width))
        needsDisplay = true
        return contentHeight
    }

    private func layoutRows(width: CGFloat) {
        let paddingH = Typography.spacing(10)
        let paddingV = Typography.spacing(8)
        let rowGap = Typography.spacing(4)
        let dotSize = max(8, Typography.spacing(9))
        let nameFont = Typography.statsLegendName
        let metaFont = Typography.statsLegendMeta
        let nameLineHeight = ceil(Typography.lineHeight(nameFont)) + 1
        let metaLineHeight = ceil(Typography.lineHeight(metaFont)) + 1
        let nameSpacing = Typography.spacing(1.5)
        let metaSpacing = Typography.spacing(1.5)
        let inlineGap = Typography.spacing(12)
        let stackGap = Typography.spacing(2)
        let slack = Typography.spacing(2)

        var rows: [NSRect] = []
        var names: [NSRect] = []
        var metas: [NSRect] = []
        var dots: [NSRect] = []
        var texts: [String] = []
        var y: CGFloat = 0

        for category in categories {
            let metaText = Self.metaText(for: category)
            texts.append(metaText)
            let textX = paddingH + dotSize + Typography.spacing(8)
            let available = max(24, width - textX - paddingH)
            let nameSize = Draw.textSize(category.name, font: nameFont)
            let metaSize = Draw.textSize(metaText, font: metaFont)
            let fitsInline = nameSize.width + slack + inlineGap + metaSize.width <= available
            var nameRect: NSRect
            var metaRect: NSRect
            if fitsInline {
                let rowHeight = max(dotSize, nameLineHeight, metaLineHeight) + paddingV * 2
                let row = NSRect(x: 0, y: y, width: width, height: rowHeight)
                let nameTop = y + (rowHeight - nameLineHeight) / 2
                let metaTop = y + (rowHeight - metaLineHeight) / 2
                nameRect = NSRect(
                    x: textX,
                    y: nameTop,
                    width: min(available, nameSize.width + slack),
                    height: nameLineHeight
                )
                metaRect = NSRect(
                    x: width - paddingH - metaSize.width - slack,
                    y: metaTop,
                    width: metaSize.width + slack,
                    height: metaLineHeight
                )
                rows.append(row)
            } else {
                let nameHeight = StatsDraw.wrappedHeight(
                    category.name,
                    font: nameFont,
                    width: available,
                    lineSpacing: nameSpacing
                )
                let metaHeight = StatsDraw.wrappedHeight(
                    metaText,
                    font: metaFont,
                    width: available,
                    lineSpacing: metaSpacing
                )
                let rowHeight = paddingV + nameHeight + stackGap + metaHeight + paddingV
                let row = NSRect(x: 0, y: y, width: width, height: rowHeight)
                nameRect = NSRect(
                    x: textX,
                    y: y + paddingV,
                    width: available + slack,
                    height: nameHeight + 1
                )
                metaRect = NSRect(
                    x: textX,
                    y: y + paddingV + nameHeight + stackGap,
                    width: available + slack,
                    height: metaHeight + 1
                )
                rows.append(row)
            }
            let dotY = nameRect.minY + (nameLineHeight - dotSize) / 2
            names.append(nameRect)
            metas.append(metaRect)
            dots.append(NSRect(x: paddingH, y: dotY, width: dotSize, height: dotSize))
            y += rows.last!.height + rowGap
        }
        let trailing = rows.isEmpty ? 0 : rowGap
        rowRects = rows
        nameRects = names
        metaRects = metas
        dotRects = dots
        metaTexts = texts
        contentHeight = max(0, y - trailing)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !categories.isEmpty else { return }
        let nameFont = Typography.statsLegendName
        let metaFont = Typography.statsLegendMeta
        let nameSpacing = Typography.spacing(1.5)
        let metaSpacing = Typography.spacing(1.5)
        for (index, category) in categories.enumerated() where rowRects.indices.contains(index) {
            let row = rowRects[index]
            let isSelected = category.categoryId == selectedCategoryId
            if isSelected {
                Draw.fillRoundedRect(
                    row.insetBy(dx: 0.5, dy: 0.5),
                    radius: Typography.spacing(8),
                    color: Palette.accent.withAlphaComponent(0.10)
                )
            }
            let dot = dotRects[index]
            let color = NSColor(hex: category.colorHex) ?? Palette.accent
            color.setFill()
            NSBezierPath(ovalIn: dot).fill()

            let nameAttrs = StatsDraw.attributes(
                font: nameFont,
                color: isSelected ? Palette.accent : Palette.ink,
                lineSpacing: nameSpacing
            )
            StatsDraw.draw(category.name, in: nameRects[index], attributes: nameAttrs)
            let metaAttrs = StatsDraw.attributes(
                font: metaFont,
                color: Palette.inkSecondary,
                lineSpacing: metaSpacing
            )
            if metaTexts.indices.contains(index) {
                StatsDraw.draw(metaTexts[index], in: metaRects[index], attributes: metaAttrs)
            }
        }
    }

    private func handleClick(at point: NSPoint) {
        guard let index = rowRects.firstIndex(where: { $0.contains(point) }),
              categories.indices.contains(index) else { return }
        onSelect?(categories[index].categoryId)
    }

    override func mouseDown(with event: NSEvent) {
        handleClick(at: convert(event.locationInWindow, from: nil))
    }

    // MARK: Debug hooks

    var debugRowCount: Int { rowRects.count }
    func debugClickRow(_ index: Int) {
        guard rowRects.indices.contains(index) else { return }
        let rect = rowRects[index]
        handleClick(at: NSPoint(x: rect.midX, y: rect.midY))
    }
}

// MARK: - Category task detail

/// Expanded task breakdown for the selected category. One row per task with
/// its date (when the period spans multiple days), actual duration and the
/// raw-second source breakdown (manual / timer records / legacy migration).
final class StatsDetailView: NSView {
    private struct RowLayout {
        let title: String
        let source: String
        let duration: String
        let separatorY: CGFloat
        let titleRect: NSRect
        let durationRect: NSRect
        let sourceRect: NSRect
    }

    private(set) var category: CategoryTimeStat?
    private var rows: [RowLayout] = []
    private(set) var headerRect: NSRect = .zero
    private(set) var summaryRect: NSRect = .zero
    private(set) var headerTitle: String = ""
    private(set) var headerSummary: String = ""
    private(set) var contentHeight: CGFloat = 0

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.group)
        setAccessibilityLabel("分类任务耗时明细")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func sourceText(for task: TaskTimeStat, granularity: TimeStatsGranularity) -> String {
        var parts: [String] = []
        if granularity != .day {
            parts.append("\(task.date.month)月\(task.date.day)日")
        }
        if task.manualSeconds > 0 {
            parts.append("手动 \(TimeStatsFormat.durationText(seconds: task.manualSeconds))")
        }
        if task.timerSeconds > 0 || task.executionCount > 0 {
            parts.append(
                "计时 \(task.executionCount) 次 \(TimeStatsFormat.durationText(seconds: task.timerSeconds))"
            )
        }
        if task.legacySeconds > 0 {
            parts.append("迁移记录 \(TimeStatsFormat.durationText(seconds: task.legacySeconds))")
        }
        if parts.isEmpty {
            parts.append(TimeStatsFormat.durationText(seconds: task.totalSeconds))
        }
        return parts.joined(separator: " · ")
    }

    /// Lays out the detail card for `width` and returns its height.
    @discardableResult
    func update(
        category: CategoryTimeStat,
        granularity: TimeStatsGranularity,
        width: CGFloat
    ) -> CGFloat {
        self.category = category
        layoutContent(category: category, granularity: granularity, width: max(80, width))
        needsDisplay = true
        return contentHeight
    }

    private func layoutContent(
        category: CategoryTimeStat,
        granularity: TimeStatsGranularity,
        width: CGFloat
    ) {
        let padding = Typography.spacing(12)
        let innerWidth = max(30, width - padding * 2)
        let headerFont = Typography.statsDetailTitle
        let metaFont = Typography.statsDetailMeta
        let nameFont = Typography.statsLegendName
        let durationFont = Typography.statsLegendName
        let headerLineH = ceil(Typography.lineHeight(headerFont)) + 1
        let nameLineH = ceil(Typography.lineHeight(nameFont)) + 1
        let metaLineH = ceil(Typography.lineHeight(metaFont)) + 1
        let slack = Typography.spacing(2)

        headerTitle = "\(category.name) · 耗时明细"
        headerSummary = "共 \(category.tasks.count) 项 · \(TimeStatsFormat.durationText(seconds: category.totalSeconds))"

        var y = padding
        let headerW = Draw.textSize(headerTitle, font: headerFont).width
        let summarySize = Draw.textSize(headerSummary, font: metaFont)
        let inlineGap = Typography.spacing(10)
        if headerW + slack + inlineGap + summarySize.width <= innerWidth {
            let headerH = max(headerLineH, metaLineH)
            headerRect = NSRect(x: padding, y: y, width: headerW + slack, height: headerH)
            summaryRect = NSRect(
                x: width - padding - summarySize.width - slack,
                y: y + (headerH - metaLineH) / 2,
                width: summarySize.width + slack,
                height: metaLineH
            )
            y += headerH + Typography.spacing(6)
        } else {
            let summaryH = StatsDraw.wrappedHeight(
                headerSummary,
                font: metaFont,
                width: innerWidth,
                lineSpacing: Typography.spacing(1)
            )
            headerRect = NSRect(
                x: padding,
                y: y,
                width: innerWidth + slack,
                height: StatsDraw.wrappedHeight(
                    headerTitle,
                    font: headerFont,
                    width: innerWidth,
                    lineSpacing: Typography.spacing(1.5)
                ) + 1
            )
            y += headerRect.height + Typography.spacing(2)
            summaryRect = NSRect(x: padding, y: y, width: innerWidth + slack, height: summaryH + 1)
            y += summaryH + Typography.spacing(6)
        }

        var built: [RowLayout] = []
        let rowPaddingV = Typography.spacing(7)
        let titleSpacing = Typography.spacing(1.5)
        let metaSpacing = Typography.spacing(1.5)
        for (index, task) in category.tasks.enumerated() {
            let durationText = TimeStatsFormat.durationText(seconds: task.totalSeconds)
            let sourceText = Self.sourceText(for: task, granularity: granularity)
            let titleW = Draw.textSize(task.title, font: nameFont).width
            let durationW = Draw.textSize(durationText, font: durationFont).width
            var titleRect: NSRect
            var durationRect: NSRect
            if titleW + slack + Typography.spacing(10) + durationW + slack <= innerWidth {
                let lineH = max(nameLineH, metaLineH)
                let rowTop = y
                titleRect = NSRect(
                    x: padding,
                    y: rowTop,
                    width: min(innerWidth, titleW + slack),
                    height: lineH
                )
                durationRect = NSRect(
                    x: width - padding - durationW - slack,
                    y: rowTop,
                    width: durationW + slack,
                    height: lineH
                )
                y += lineH + Typography.spacing(2)
            } else {
                let titleH = StatsDraw.wrappedHeight(
                    task.title,
                    font: nameFont,
                    width: innerWidth,
                    lineSpacing: titleSpacing
                )
                let rowTop = y
                titleRect = NSRect(
                    x: padding,
                    y: rowTop,
                    width: innerWidth + slack,
                    height: titleH + 1
                )
                y += titleH + Typography.spacing(2)
                durationRect = NSRect(
                    x: width - padding - durationW - slack,
                    y: y,
                    width: min(innerWidth, durationW + slack),
                    height: metaLineH
                )
                y += metaLineH + Typography.spacing(2)
            }
            let sourceH = StatsDraw.wrappedHeight(
                sourceText,
                font: metaFont,
                width: innerWidth,
                lineSpacing: metaSpacing
            )
            let sourceRect = NSRect(x: padding, y: y, width: innerWidth + slack, height: sourceH + 1)
            y += sourceH + rowPaddingV
            let separatorY = index < category.tasks.count - 1 ? y : -1
            if index < category.tasks.count - 1 {
                y += Typography.spacing(1)
            }
            built.append(
                RowLayout(
                    title: task.title,
                    source: sourceText,
                    duration: durationText,
                    separatorY: separatorY,
                    titleRect: titleRect,
                    durationRect: durationRect,
                    sourceRect: sourceRect
                )
            )
        }
        rows = built
        contentHeight = y + padding
    }

    override func draw(_ dirtyRect: NSRect) {
        guard category != nil, !rows.isEmpty else { return }
        let card = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = Typography.spacing(10)
        Draw.fillRoundedRect(card, radius: radius, color: Palette.surface)
        Draw.strokeRoundedRect(card, radius: radius, color: Palette.hairline, lineWidth: 1)

        let headerAttrs = StatsDraw.attributes(
            font: Typography.statsDetailTitle,
            color: Palette.ink,
            lineSpacing: Typography.spacing(1.5)
        )
        StatsDraw.draw(headerTitle, in: headerRect, attributes: headerAttrs)
        let summaryAttrs = StatsDraw.attributes(
            font: Typography.statsDetailMeta,
            color: Palette.inkSecondary,
            lineSpacing: Typography.spacing(1)
        )
        StatsDraw.draw(headerSummary, in: summaryRect, attributes: summaryAttrs)

        let nameFont = Typography.statsLegendName
        let metaFont = Typography.statsDetailMeta
        let titleAttrs = StatsDraw.attributes(
            font: nameFont,
            color: Palette.ink,
            lineSpacing: Typography.spacing(1.5)
        )
        let durationAttrs = StatsDraw.attributes(
            font: nameFont,
            color: Palette.ink,
            lineSpacing: Typography.spacing(1.5),
            alignment: .right
        )
        let metaAttrs = StatsDraw.attributes(
            font: metaFont,
            color: Palette.inkSecondary,
            lineSpacing: Typography.spacing(1.5)
        )
        for row in rows {
            StatsDraw.draw(row.title, in: row.titleRect, attributes: titleAttrs)
            StatsDraw.draw(row.duration, in: row.durationRect, attributes: durationAttrs)
            StatsDraw.draw(row.source, in: row.sourceRect, attributes: metaAttrs)
            if row.separatorY >= 0 {
                let separator = NSRect(
                    x: Typography.spacing(12),
                    y: row.separatorY,
                    width: max(0, bounds.width - Typography.spacing(24)),
                    height: 1
                )
                Palette.hairline.setFill()
                separator.fill()
            }
        }
    }

    // MARK: Debug hooks

    var debugRowCount: Int { rows.count }
    var debugRowTitles: [String] { rows.map(\.title) }
    var debugRowSources: [String] { rows.map(\.source) }
    var debugRowDurations: [String] { rows.map(\.duration) }
}

// MARK: - Empty state

/// Shown when there is no positive actual execution time in the period. It
/// draws only a neutral placeholder ring (no colored sectors or fake values).
final class StatsEmptyStateView: NSView {
    private(set) var titleText = "这段时间还没有实际时长记录"
    private(set) var bodyText = "开始计时并完成任务，或手动填写实际时长后，这里会显示各分类的时间占比与任务明细。"
    private(set) var ringRect: NSRect = .zero
    private(set) var titleRect: NSRect = .zero
    private(set) var bodyRect: NSRect = .zero
    private(set) var contentHeight: CGFloat = 0

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.group)
        setAccessibilityLabel("暂无时间统计")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @discardableResult
    func update(width: CGFloat) -> CGFloat {
        let innerWidth = max(40, width - Typography.spacing(16) * 2)
        let ringSize = min(innerWidth, Typography.spacing(58))
        let titleFont = Typography.statsEmptyTitle
        let bodyFont = Typography.statsEmptyBody
        let titleH = StatsDraw.wrappedHeight(
            titleText,
            font: titleFont,
            width: innerWidth,
            lineSpacing: Typography.spacing(2)
        )
        let bodyH = StatsDraw.wrappedHeight(
            bodyText,
            font: bodyFont,
            width: innerWidth,
            lineSpacing: Typography.spacing(2)
        )
        let top = Typography.spacing(28)
        let gapAfterRing = Typography.spacing(14)
        let gapTitleBody = Typography.spacing(6)
        let bottom = Typography.spacing(28)
        let height = top + ringSize + gapAfterRing + titleH + gapTitleBody + bodyH + bottom
        let contentWidth = max(40, width - Typography.spacing(16) * 2)
        let x = (width - contentWidth) / 2
        ringRect = NSRect(x: (width - ringSize) / 2, y: top, width: ringSize, height: ringSize)
        titleRect = NSRect(x: x, y: top + ringSize + gapAfterRing, width: contentWidth, height: titleH + 1)
        bodyRect = NSRect(
            x: x,
            y: titleRect.maxY + gapTitleBody,
            width: contentWidth,
            height: bodyH + 1
        )
        contentHeight = height
        needsDisplay = true
        return height
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !ringRect.isEmpty else { return }
        // Neutral placeholder ring only: no category colors and no values.
        let thickness = max(4, Typography.spacing(7))
        let outer = ringRect
        let inner = outer.insetBy(dx: thickness, dy: thickness)
        let path = CGMutablePath()
        path.addEllipse(in: outer)
        path.addEllipse(in: inner)
        if let context = NSGraphicsContext.current?.cgContext {
            context.addPath(path)
            context.setFillColor(Palette.track.cgColor)
            context.fillPath(using: .evenOdd)
        }
        let titleAttrs = StatsDraw.attributes(
            font: Typography.statsEmptyTitle,
            color: Palette.ink,
            lineSpacing: Typography.spacing(2),
            alignment: .center
        )
        let bodyAttrs = StatsDraw.attributes(
            font: Typography.statsEmptyBody,
            color: Palette.inkSecondary,
            lineSpacing: Typography.spacing(2),
            alignment: .center
        )
        StatsDraw.draw(titleText, in: titleRect, attributes: titleAttrs)
        StatsDraw.draw(bodyText, in: bodyRect, attributes: bodyAttrs)
    }
}

// MARK: - Document view

private final class StatsDocumentView: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Palette.paper.setFill()
        bounds.fill()
    }
}

// MARK: - Time statistics page

/// Dedicated "统计" tab: day / week / month actual execution time by category
/// with a native CoreGraphics donut chart, interactive legend, task detail
/// and zero-data empty state. It reads `WeeklyPlanStore` without mutating it,
/// so switching to or using this tab never affects a running timer.
final class TimeStatsView: NSView {
    private let store: WeeklyPlanStore
    private let calendar: Calendar
    let periodSelector = StatsPeriodSelector()
    let prevButton = PillButton(title: "上一期")
    let nextButton = PillButton(title: "下一期")
    let todayButton = PillButton(title: "今天")
    let rangeLabel = StatsRangeHeaderView()
    let chartView = DonutChartView()
    let legendView = StatsLegendView()
    let detailView = StatsDetailView()
    let emptyView = StatsEmptyStateView()
    private let scrollView = TodoScrollView()
    private let documentView = StatsDocumentView()

    private(set) var stats: TimeStats
    private(set) var selectedDate: LocalDate
    private(set) var granularity: TimeStatsGranularity = .day
    private(set) var selectedCategoryId: UUID?
    /// True while the page follows the real today (default). Navigating to
    /// history turns it off so midnight/wake notifications keep the browsed
    /// period; 「今天」 turns it back on.
    private(set) var isFollowingToday = true
    private(set) var documentHeight: CGFloat = 0

    override var isFlipped: Bool { true }

    init(frame frameRect: NSRect, store: WeeklyPlanStore) {
        self.store = store
        self.calendar = store.calendar
        let today = store.today
        self.selectedDate = today
        self.stats = store.timeStats(for: today, granularity: .day)
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        periodSelector.onSelect = { [weak self] granularity in
            self?.selectGranularity(granularity)
        }
        prevButton.target = self
        prevButton.action = #selector(prevPressed)
        prevButton.toolTip = "查看上一期"
        nextButton.target = self
        nextButton.action = #selector(nextPressed)
        nextButton.toolTip = "查看下一期"
        todayButton.target = self
        todayButton.action = #selector(todayPressed)
        todayButton.toolTip = "回到今天"

        chartView.onSelect = { [weak self] id in self?.toggleCategory(id) }
        legendView.onSelect = { [weak self] id in self?.toggleCategory(id) }

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .automatic
        scrollView.contentView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.documentView = documentView
        addSubview(scrollView)

        for view in [
            periodSelector, prevButton, todayButton, nextButton, rangeLabel,
            chartView, legendView, detailView, emptyView
        ] as [NSView] {
            documentView.addSubview(view)
        }
        detailView.isHidden = true
        emptyView.isHidden = true
        reload()
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        layoutDocument()
    }

    // MARK: Data

    private func rangeTitle(for stats: TimeStats) -> String {
        switch stats.granularity {
        case .day:
            let date = stats.anchorDate
            let weekday = date.weekday(calendar: calendar).chineseName
            return "\(date.year)年\(date.month)月\(date.day)日 · \(weekday)"
        case .week:
            return WeekFormat.longRange(weekStart: stats.range.startDate)
        case .month:
            return "\(stats.range.startDate.year)年\(stats.range.startDate.month)月"
        }
    }

    /// Re-reads the store for the selected period and refreshes the page.
    /// Safe to call while hidden or while a timer is running.
    func reload() {
        let fresh = store.timeStats(for: selectedDate, granularity: granularity)
        stats = fresh
        if let selectedCategoryId, fresh.category(selectedCategoryId) == nil {
            self.selectedCategoryId = nil
        }
        periodSelector.setSelected(granularity)
        periodSelector.needsDisplay = true
        rangeLabel.titleText = rangeTitle(for: fresh)
        rangeLabel.needsDisplay = true

        chartView.update(
            categories: fresh.categories,
            totalSeconds: fresh.totalSeconds,
            selectedCategoryId: selectedCategoryId,
            totalText: TimeStatsFormat.durationText(seconds: fresh.totalSeconds)
        )
        chartView.isHidden = fresh.isEmpty
        legendView.isHidden = fresh.isEmpty
        emptyView.isHidden = !fresh.isEmpty
        if fresh.isEmpty {
            detailView.isHidden = true
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        needsDisplay = true
    }

    func applyTypographyChange() {
        for button in [prevButton, nextButton, todayButton] {
            button.invalidateIntrinsicContentSize()
        }
        periodSelector.invalidateIntrinsicContentSize()
        reload()
    }

    // MARK: Layout

    private func layoutDocument() {
        let width = max(1, bounds.width)
        guard width > 1 else { return }
        let sideInset = Typography.spacing(14)
        let contentWidth = max(40, width - sideInset * 2)
        let maxX = width - sideInset
        let flowGap = Typography.spacing(6)
        let rowGap = Typography.spacing(5)

        // Header flow: period selector + history buttons wrap when tight.
        let selectorSize = periodSelector.intrinsicContentSize
        let buttonSizes = [prevButton, todayButton, nextButton].map { $0.intrinsicContentSize }
        let rowHeight = max(
            selectorSize.height,
            buttonSizes.map(\.height).max() ?? 0,
            Typography.spacing(26)
        )
        let items: [(NSView, CGSize)] = [
            (periodSelector, selectorSize),
            (prevButton, buttonSizes[0]),
            (todayButton, buttonSizes[1]),
            (nextButton, buttonSizes[2])
        ]
        var cursorX = sideInset
        var rowTop: CGFloat = Typography.spacing(8)
        var rowMaxHeight: CGFloat = 0
        for (view, size) in items {
            let itemWidth = min(max(24, size.width), contentWidth)
            if cursorX > sideInset + 0.5 && cursorX + itemWidth > maxX + 0.5 {
                cursorX = sideInset
                rowTop += rowMaxHeight + rowGap
                rowMaxHeight = 0
            }
            view.frame = NSRect(x: cursorX, y: rowTop, width: itemWidth, height: rowHeight)
            cursorX += itemWidth + flowGap
            rowMaxHeight = max(rowMaxHeight, rowHeight)
        }
        var y = rowTop + rowMaxHeight + Typography.spacing(7)

        let rangeH = rangeLabel.height(for: contentWidth)
        rangeLabel.frame = NSRect(x: sideInset, y: y, width: contentWidth, height: max(1, rangeH))
        y += rangeLabel.frame.height + Typography.spacing(8)

        if stats.isEmpty {
            let emptyH = emptyView.update(width: contentWidth)
            emptyView.isHidden = false
            emptyView.frame = NSRect(x: sideInset, y: y, width: contentWidth, height: max(1, emptyH))
            chartView.isHidden = true
            legendView.isHidden = true
            detailView.isHidden = true
            y += emptyH + Typography.spacing(16)
        } else {
            emptyView.isHidden = true
            chartView.isHidden = false
            legendView.isHidden = false
            let horizontalGap = Typography.spacing(16)
            // One continuous donut size regardless of legend placement, so
            // widening the window never makes the chart jump smaller at the
            // narrow→wide breakpoint.
            let maxDonut = Typography.spacing(280)
            let minDonut = Typography.spacing(120)
            let preferred = max(Typography.spacing(210), floor(contentWidth * 0.62))
            let donut = min(contentWidth, max(minDonut, min(maxDonut, preferred)))
            let wideLegendWidth = contentWidth - donut - horizontalGap
            let wide = contentWidth >= Typography.spacing(520) && wideLegendWidth >= Typography.spacing(120)
            if wide {
                let legendWidth = max(60, wideLegendWidth)
                let legendH = legendView.update(
                    categories: stats.categories,
                    selectedCategoryId: selectedCategoryId,
                    totalSeconds: stats.totalSeconds,
                    width: legendWidth
                )
                let rowH = max(donut, legendH)
                chartView.frame = NSRect(
                    x: sideInset,
                    y: y + floor((rowH - donut) / 2),
                    width: donut,
                    height: donut
                )
                legendView.frame = NSRect(
                    x: sideInset + donut + horizontalGap,
                    y: y,
                    width: legendWidth,
                    height: max(1, legendH)
                )
                y += rowH + Typography.spacing(12)
            } else {
                chartView.frame = NSRect(
                    x: sideInset + floor((contentWidth - donut) / 2),
                    y: y,
                    width: donut,
                    height: donut
                )
                y += donut + Typography.spacing(10)
                let legendH = legendView.update(
                    categories: stats.categories,
                    selectedCategoryId: selectedCategoryId,
                    totalSeconds: stats.totalSeconds,
                    width: contentWidth
                )
                legendView.frame = NSRect(
                    x: sideInset,
                    y: y,
                    width: contentWidth,
                    height: max(1, legendH)
                )
                y += legendH + Typography.spacing(12)
            }

            if let selectedCategoryId, let category = stats.category(selectedCategoryId) {
                let detailH = detailView.update(
                    category: category,
                    granularity: granularity,
                    width: contentWidth
                )
                detailView.isHidden = false
                detailView.frame = NSRect(x: sideInset, y: y, width: contentWidth, height: max(1, detailH))
                y += detailH + Typography.spacing(12)
            } else {
                detailView.isHidden = true
            }
        }

        let contentBottom = y + Typography.spacing(10)
        let visibleHeight = scrollView.contentSize.height
        let finalHeight = max(contentBottom, visibleHeight)
        documentHeight = finalHeight
        documentView.frame = NSRect(x: 0, y: 0, width: width, height: finalHeight)
        documentView.needsDisplay = true
    }

    // MARK: Navigation

    private func selectGranularity(_ newValue: TimeStatsGranularity) {
        guard newValue != granularity else {
            periodSelector.setSelected(granularity)
            return
        }
        granularity = newValue
        if isFollowingToday {
            selectedDate = store.today
        }
        reload()
    }

    private func step(_ delta: Int) {
        selectedDate = granularity.shiftedAnchor(selectedDate, by: delta, calendar: calendar)
        isFollowingToday = (selectedDate == store.today)
        reload()
    }

    private func goToToday() {
        selectedDate = store.today
        isFollowingToday = true
        reload()
    }

    @objc private func prevPressed() { step(-1) }
    @objc private func nextPressed() { step(1) }
    @objc private func todayPressed() { goToToday() }

    private func toggleCategory(_ id: UUID) {
        guard stats.category(id) != nil else { return }
        selectedCategoryId = (selectedCategoryId == id) ? nil : id
        reload()
    }

    /// Called when the calendar day changes or the machine wakes. Only a page
    /// still following today moves to the new today; history browsing stays.
    func handleDayOrWakeChange(today override: LocalDate? = nil) {
        guard isFollowingToday else { return }
        selectedDate = override ?? store.today
        reload()
    }

    // MARK: Debug hooks

    var debugCurrentStats: TimeStats { stats }
    var debugSelectedDate: LocalDate { selectedDate }
    var debugGranularity: TimeStatsGranularity { granularity }
    var debugSelectedCategoryId: UUID? { selectedCategoryId }
    var debugIsFollowingToday: Bool { isFollowingToday }
    var debugScrollView: NSScrollView { scrollView }
    var debugDocumentView: NSView { documentView }
    var debugContentBottom: CGFloat {
        let visible = [chartView, legendView, detailView, emptyView, rangeLabel]
            .filter { !$0.isHidden }
        return (visible.map(\.frame.maxY).max() ?? 0)
    }
    func debugSelectDate(_ date: LocalDate) {
        selectedDate = date
        isFollowingToday = (date == store.today)
        reload()
    }
    func debugSelectGranularity(_ newValue: TimeStatsGranularity) { selectGranularity(newValue) }
    func debugStep(_ delta: Int) { step(delta) }
    func debugGoToToday() { goToToday() }
    func debugToggleCategory(_ id: UUID) { toggleCategory(id) }
    func debugHandleDayOrWakeChange(today: LocalDate? = nil) {
        handleDayOrWakeChange(today: today)
    }
}
