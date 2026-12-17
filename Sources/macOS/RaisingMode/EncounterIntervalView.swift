import AppKit

/// Fine-grained control over the first minute, then a logarithmic range up to one day.
/// Every value can also be entered directly.
enum EncounterScale {
    static func position(_ seconds: Int) -> Double {
        let s = Double(seconds)
        if seconds <= 60 { return (s - 1) / 118 }
        return 0.5 + 0.5 * log(s / 60) / log(1440)
    }

    static func seconds(_ position: Double) -> Int {
        let p = min(1, max(0, position))
        let s = p <= 0.5 ? 1 + 118 * p : 60 * pow(1440, 2 * p - 1)
        return Int(s.rounded())
    }
}

/// One editor for both schedules. The lower bar is read-only and never changes a setting.
final class EncounterIntervalView: NSStackView {
    private let mode = NSSegmentedControl(labels: [L("encounter.fixed"), L("encounter.random")],
                                          trackingMode: .selectOne, target: nil, action: nil)
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let value = NSTextField(string: "")
    private let units = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let status = NSTextField(labelWithString: "")
    private var fixed: Bool { mode.selectedSegment == 0 }
    var isEditing: Bool { value.currentEditor() != nil || slider.cell?.isHighlighted == true }


    init(width: CGFloat) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        let title = NSTextField(labelWithString: L("label.encounter"))
        title.font = .rounded(12, .medium)
        title.textColor = Palette.ink
        mode.controlSize = .small
        mode.selectedSegment = AppSettings.shared.useFixedEncounters ? 0 : 1
        mode.target = self
        mode.action = #selector(encounterModeChanged)
        mode.setToolTip(L("encounter.fixed.tip"), forSegment: 0)
        mode.setToolTip(L("encounter.random.tip"), forSegment: 1)
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(slide)
        value.alignment = .right
        value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        value.target = self
        value.action = #selector(commit)
        value.cell?.sendsActionOnEndEditing = true
        value.widthAnchor.constraint(equalToConstant: 59).isActive = true
        units.font = .rounded(12, .medium)
        units.textColor = Palette.label
        units.setContentHuggingPriority(.required, for: .horizontal)
        progress.style = .bar
        progress.controlSize = .small
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        status.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        status.textColor = Palette.label
        status.setContentHuggingPriority(.required, for: .horizontal)
        progress.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        func row(_ views: [NSView]) {
            let line = NSStackView(views: views)
            line.orientation = .horizontal
            line.alignment = .centerY
            line.spacing = 8
            line.widthAnchor.constraint(equalToConstant: width).isActive = true
            addArrangedSubview(line)
        }
        row([title, NSView(), mode])
        row([slider, value, units])
        row([progress, status])
        sync()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func sync() {
        let s = AppSettings.shared
        slider.minValue = fixed ? 0 : AppSettings.encounterRange.lowerBound
        slider.maxValue = fixed ? 1 : AppSettings.encounterRange.upperBound
        slider.doubleValue = fixed ? EncounterScale.position(s.fixedEncounterSeconds) : Double(s.encounterMinutes)
        value.stringValue = fixed ? String(s.fixedEncounterSeconds) : String(Int(s.encounterMinutes.rounded()))
        units.stringValue = L(fixed ? "encounter.seconds" : "encounter.minutes")
        value.toolTip = L(fixed ? "encounter.range" : "encounter.random.tip")
        let name = mode.label(forSegment: mode.selectedSegment) ?? L("label.encounter")
        slider.setAccessibilityLabel(name + " " + units.stringValue)
        value.setAccessibilityLabel(name + " " + units.stringValue)
        slider.setAccessibilityValueDescription(value.stringValue + " " + units.stringValue)
        refreshProgress()
    }

    @objc private func encounterModeChanged() {
        // A field losing focus belongs to the old unit, never the new one.
        let choice = mode.selectedSegment
        if value.currentEditor() != nil {
            mode.selectedSegment = AppSettings.shared.useFixedEncounters ? 0 : 1
            window?.makeFirstResponder(nil)
            mode.selectedSegment = choice
        }
        AppSettings.shared.useFixedEncounters = fixed
        sync()
    }

    @objc private func slide() {
        let position = slider.doubleValue
        if value.currentEditor() != nil { window?.makeFirstResponder(nil) }
        let s = AppSettings.shared
        if fixed { s.fixedEncounterSeconds = EncounterScale.seconds(position) }
        else { s.encounterMinutes = CGFloat(position.rounded()) }
        sync()
    }

    @objc private func commit() {
        let text = value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = AppSettings.shared
        if fixed, let seconds = AppSettings.parseFixedSeconds(text) {
            s.fixedEncounterSeconds = seconds
        } else if !fixed, let n = Int(text), AppSettings.encounterRange.contains(Double(n)) {
            s.encounterMinutes = CGFloat(n)
        } else {
            NSSound.beep()
        }
        sync()
    }

    func refreshProgress() {
        func display(_ key: String, remaining: Double = 0, total: Double = 0) {
            let n = max(0, Int(remaining.rounded(.up)))
            let time = n >= 3600 ? String(format: "%d:%02d:%02d", n/3600, n/60%60, n%60)
                                 : String(format: "%02d:%02d", n/60, n%60)
            let text = L(key) + (total > 0 ? "  " + time : "")
            if status.stringValue != text { status.stringValue = text }
            progress.doubleValue = total > 0 ? min(1, max(0, 1 - remaining / total)) : 0
            progress.setAccessibilityLabel(text)
        }
        guard AppSettings.shared.wildSpawnsEnabled else { return display("encounter.off") }
        guard let battle = BattleController.current, !battle.encountersPaused else { return display("encounter.paused") }
        guard !battle.isBattling else { return display("encounter.battle") }
        guard let partner = RaisingState.shared.active else { return display("encounter.recalled") }
        if partner.isFainted {
            let left = partner.reviveDelay + (partner.faintedAt?.timeIntervalSinceNow ?? 0)
            return display("encounter.recover", remaining: left, total: partner.reviveDelay)
        }
        if let countdown = battle.encounterCountdown {
            display("encounter.next", remaining: countdown.remaining, total: countdown.total)
        } else {
            display(battle.wildIsPresent ? "encounter.present" : "encounter.waiting")
        }
    }
}
