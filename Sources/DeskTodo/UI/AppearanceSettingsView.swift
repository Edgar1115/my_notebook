import AppKit
import DeskTodoCore

/// Appearance sheet: global font size slider (75%–200%, 5% steps), live
/// percent readout, font reset, and window size reset. Changes apply to the
/// whole app immediately without restarting.
final class AppearanceSettingsSheet: NSObject {
    private let panel = PlanSheetWindow(contentSize: NSSize(width: 460, height: 430))
    private let form = SheetFormView()

    private let headingLabel = SheetStyle.heading("外观设置")
    private let introLabel = SheetStyle.wrappingLabel(
        "字体大小会即时应用到待办、周计划、日期分类、统计、计时、执行记录与编辑弹窗；窗口大小可单独拖动调整，两者互不绑定。",
        color: Palette.inkSecondary
    )
    private let percentLabel = SheetStyle.label("", font: Typography.statistic, color: Palette.ink)
    private let slider = NSSlider(frame: .zero)
    private let sliderHintLabel = SheetStyle.label(
        "拖动滑块调整字体大小（75%–200%，每次 5%）· ⌘+ 放大 · ⌘- 缩小 · ⌘0 恢复默认",
        font: Typography.sheetHint,
        color: Palette.inkTertiary
    )
    private let previewBox = NSView(frame: .zero)
    private let previewLabel = SheetStyle.wrappingLabel("", font: Typography.row, color: Palette.ink)
    private let resetFontButton = PillButton(title: "恢复默认字体（100%）")
    private let resetWindowButton = PillButton(title: "恢复默认窗口大小")
    private let doneButton = PillButton(title: "完成", prominent: true)

    private let onApplyScale: (Double) -> Void
    private let onResetWindow: () -> Void
    private var typographyObserver: NSObjectProtocol?

    private var padding: CGFloat { PlanSheet.horizontalPadding }
    private var width: CGFloat { PlanSheet.preferredWidth(460) }

    private init(
        currentScale: CGFloat,
        onApplyScale: @escaping (Double) -> Void,
        onResetWindow: @escaping () -> Void
    ) {
        self.onApplyScale = onApplyScale
        self.onResetWindow = onResetWindow
        super.init()
        slider.minValue = Double(FontScale.minimumPercent)
        slider.maxValue = Double(FontScale.maximumPercent)
        slider.doubleValue = Double(FontScale.percent(for: Double(currentScale)))
        slider.isContinuous = true
        slider.allowsTickMarkValuesOnly = false
        slider.numberOfTickMarks = 0
        slider.setAccessibilityLabel("字体大小")
    }

    deinit {
        if let typographyObserver {
            NotificationCenter.default.removeObserver(typographyObserver)
        }
    }

    static func present(
        currentScale: CGFloat,
        parentWindow: NSWindow?,
        onApplyScale: @escaping (Double) -> Void,
        onResetWindow: @escaping () -> Void
    ) {
        let sheet = AppearanceSettingsSheet(
            currentScale: currentScale,
            onApplyScale: onApplyScale,
            onResetWindow: onResetWindow
        )
        sheet.prepareUI()
        PlanSheet.present(sheet.panel, parentWindow: parentWindow, focus: sheet.slider)
    }

    static func debugMakeSheet(
        currentScale: CGFloat = Typography.scale,
        onApplyScale: @escaping (Double) -> Void = { _ in },
        onResetWindow: @escaping () -> Void = {}
    ) -> AppearanceSettingsSheet {
        let sheet = AppearanceSettingsSheet(
            currentScale: currentScale,
            onApplyScale: onApplyScale,
            onResetWindow: onResetWindow
        )
        sheet.prepareUI()
        return sheet
    }

    private func prepareUI() {
        let views: [NSView] = [
            headingLabel, introLabel, percentLabel, slider, sliderHintLabel,
            previewBox, resetFontButton, resetWindowButton, doneButton
        ]
        views.forEach { form.addSubview($0) }
        previewBox.addSubview(previewLabel)

        previewBox.wantsLayer = true
        previewBox.layer?.cornerRadius = 10
        previewBox.layer?.backgroundColor = Palette.surface.cgColor
        previewBox.layer?.borderColor = Palette.hairline.cgColor
        previewBox.layer?.borderWidth = 1

        slider.target = self
        slider.action = #selector(sliderChanged)
        resetFontButton.target = self
        resetFontButton.action = #selector(resetFontPressed)
        resetFontButton.toolTip = "恢复 100% 字体大小（⌘0）"
        resetWindowButton.target = self
        resetWindowButton.action = #selector(resetWindowPressed)
        resetWindowButton.toolTip = "把卡片恢复为当前屏幕的默认尺寸与右上角位置"
        doneButton.target = self
        doneButton.action = #selector(donePressed)
        doneButton.keyEquivalent = "\u{1b}"

        panel.contentView = form
        panel.onCancel = { [weak self] in
            guard let self else { return }
            PlanSheet.finish(self.panel, code: .cancel)
        }
        typographyObserver = NotificationCenter.default.addObserver(
            forName: Typography.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshForTypography(keepTop: true)
        }
        refreshForTypography(keepTop: false)
    }

    private func refreshForTypography(keepTop: Bool) {
        slider.doubleValue = Double(Typography.scalePercent)
        percentLabel.stringValue = "当前字体大小：\(Typography.scalePercent)%"
        previewLabel.stringValue = "预览：写下一件要做的事 · 周计划 09:00–11:00 · 剩余 25:00 · 实际 30 分钟"
        layoutContent(keepTop: keepTop)
    }

    private func layoutContent(keepTop: Bool) {
        let sheetWidth = width
        let inset = self.padding
        let innerWidth = sheetWidth - inset * 2
        var y = Typography.spacing(20)

        headingLabel.font = Typography.sheetTitle
        let headingH = max(Typography.spacing(22), ceil(Typography.lineHeight(Typography.sheetTitle)) + 2)
        headingLabel.frame = NSRect(x: inset, y: y, width: innerWidth, height: headingH)
        y += headingH + Typography.spacing(4)

        introLabel.font = Typography.sheetHint
        let introH = SheetStyle.wrappedHeight(introLabel.stringValue, font: Typography.sheetHint, width: innerWidth)
        introLabel.frame = NSRect(x: inset, y: y, width: innerWidth, height: introH + 2)
        y += introH + 2 + Typography.spacing(14)

        percentLabel.font = Typography.statistic
        let percentH = ceil(Typography.lineHeight(Typography.statistic)) + 2
        percentLabel.frame = NSRect(x: inset, y: y, width: innerWidth, height: percentH)
        y += percentH + Typography.spacing(6)

        let sliderHeight = max(Typography.spacing(24), 22)
        slider.frame = NSRect(x: inset, y: y, width: innerWidth, height: sliderHeight)
        y += sliderHeight + Typography.spacing(4)

        sliderHintLabel.font = Typography.sheetHint
        let hintWrapped = SheetStyle.wrappedHeight(sliderHintLabel.stringValue, font: Typography.sheetHint, width: innerWidth)
        sliderHintLabel.isHidden = false
        sliderHintLabel.lineBreakMode = .byWordWrapping
        sliderHintLabel.maximumNumberOfLines = 0
        sliderHintLabel.frame = NSRect(x: inset, y: y, width: innerWidth, height: hintWrapped + 2)
        y += hintWrapped + 2 + Typography.spacing(12)

        previewLabel.font = Typography.row
        let previewFont = Typography.row
        let previewTextH = SheetStyle.wrappedHeight(previewLabel.stringValue, font: previewFont, width: innerWidth - Typography.spacing(20))
        let previewBoxH = previewTextH + Typography.spacing(20)
        previewBox.frame = NSRect(x: inset, y: y, width: innerWidth, height: previewBoxH)
        previewLabel.frame = NSRect(
            x: Typography.spacing(10),
            y: Typography.spacing(10),
            width: innerWidth - Typography.spacing(20),
            height: previewTextH + 2
        )
        y += previewBoxH + Typography.spacing(14)

        let resetFontSize = resetFontButton.intrinsicContentSize
        let resetWindowSize = resetWindowButton.intrinsicContentSize
        let doneSize = doneButton.intrinsicContentSize
        let buttonHeight = max(
            SheetStyle.buttonHeight,
            resetFontSize.height,
            resetWindowSize.height,
            doneSize.height
        )
        let resetFontWidth = max(Typography.spacing(120), resetFontSize.width)
        let resetWindowWidth = max(Typography.spacing(120), resetWindowSize.width)
        if resetFontWidth + Typography.spacing(8) + resetWindowWidth <= innerWidth {
            resetFontButton.frame = NSRect(x: inset, y: y, width: resetFontWidth, height: buttonHeight)
            resetWindowButton.frame = NSRect(
                x: resetFontButton.frame.maxX + Typography.spacing(8),
                y: y,
                width: resetWindowWidth,
                height: buttonHeight
            )
            y += buttonHeight + Typography.spacing(10)
        } else {
            resetFontButton.frame = NSRect(x: inset, y: y, width: min(resetFontWidth, innerWidth), height: buttonHeight)
            y += buttonHeight + Typography.spacing(6)
            resetWindowButton.frame = NSRect(x: inset, y: y, width: min(resetWindowWidth, innerWidth), height: buttonHeight)
            y += buttonHeight + Typography.spacing(10)
        }

        let doneWidth = max(Typography.spacing(68), doneSize.width)
        doneButton.frame = NSRect(x: inset + innerWidth - doneWidth, y: y, width: doneWidth, height: buttonHeight)
        y += buttonHeight + Typography.spacing(20)

        let size = NSSize(width: sheetWidth, height: y)
        if keepTop {
            PlanSheet.resizeKeepingTop(panel, contentSize: size)
        } else {
            panel.setContentSize(size)
        }
        form.frame = NSRect(origin: .zero, size: size)
        form.needsDisplay = true
    }

    @objc private func sliderChanged() {
        let snapped = FontScale.scale(fromPercent: slider.doubleValue)
        slider.doubleValue = Double(FontScale.percent(for: snapped))
        percentLabel.stringValue = "当前字体大小：\(FontScale.percent(for: snapped))%"
        onApplyScale(snapped)
    }

    @objc private func resetFontPressed() {
        slider.doubleValue = Double(FontScale.defaultValue * 100)
        onApplyScale(FontScale.defaultValue)
        refreshForTypography(keepTop: true)
    }

    @objc private func resetWindowPressed() {
        onResetWindow()
    }

    @objc private func donePressed() {
        PlanSheet.finish(panel)
    }

    // MARK: Debug hooks

    var debugPanel: PlanSheetWindow { panel }
    var debugSlider: NSSlider { slider }
    var debugPercentLabel: NSTextField { percentLabel }
    var debugPreviewLabel: NSTextField { previewLabel }
    var debugResetFontButton: NSButton { resetFontButton }
    var debugResetWindowButton: NSButton { resetWindowButton }
    var debugDoneButton: NSButton { doneButton }
}
