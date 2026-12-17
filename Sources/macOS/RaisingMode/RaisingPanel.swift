// Raising mode — the panel embedded on the right of the Settings window (#10).
//
// Two views: a mainline-style party list (sprite + name + HP, up to 6) and a
// Gen 1/2-style summary shown when a party member is clicked. When no game is
// in progress it offers a base-form starter picker. Normal clickable UI
// (distinct from the click-through overlay).

import AppKit

final class RaisingPanelView: NSView {
    /// False in the standalone raising window (user request): party + bag
    /// only — the raising options (encounter interval, spawn toggles, reset)
    /// live in the Settings host alone.
    private let showsSettings: Bool
    private var detailIndex: Int?          // nil = list/empty mode
    private var expandedMove: Int?         // move id whose description is expanded
    private var bagExpanded = false        // bag card disclosure state
    private var expandedBagItem: GameItem?  // accordion row showing desc + use UI
    private var tmSectionExpanded = false   // 기술머신 bag entry -> owned TM list
    private var expandedTM: Int?            // TM number showing desc + use UI
    private var bagScrollView: NSScrollView?   // live bag list scroller
    private var bagScrollOffset: CGFloat = 0   // survives the rebuild (user report)
    private var rememberExpanded = false    // move-reminder disclosure (detail)
    private var starterPopup: NSPopUpButton?

    /// Called whenever a refresh may have changed the content height, so the
    /// settings window can resize to fit.
    var onContentChanged: (() -> Void)?

    /// Height the current content actually needs (top offset + stack + margin).
    var contentHeight: CGFloat {
        guard let root = subviews.first as? NSStackView else { return 0 }
        root.layoutSubtreeIfNeeded()
        return root.fittingSize.height + 22 + 24
    }

    private static let contentWidth: CGFloat = 300

    init(frame: NSRect, showsSettings: Bool = true) {
        self.showsSettings = showsSettings
        super.init(frame: frame)
        refresh()
        // Live refresh on captures, pickups, evolutions, party edits.
        NotificationCenter.default.addObserver(
            self, selector: #selector(stateChanged), name: .raisingChanged, object: nil)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func stateChanged() {
        if window != nil { refresh() }
    }

    /// Keep the panel fresh while it's open: every second during a battle
    /// (live gauge drives the potion buttons), every minute for the fainted
    /// members' revive countdown.
    private var countdownTimer: Timer?
    private var timerTicks = 0
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        countdownTimer?.invalidate()
        countdownTimer = nil
        guard window != nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.window != nil else { return }
            self.timerTicks += 1
            if BattleController.current?.isBattling == true { self.refresh(); return }
            if self.timerTicks % 60 == 0,
               RaisingState.shared.party.contains(where: { $0.isFainted }) { self.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        countdownTimer = t
    }

    func refresh() {
        RaisingState.shared.timedReviveIfNeeded()
        RaisingState.shared.dailyHealIfNeeded()
        // The rebuild recreates the bag scroller from scratch — remember how
        // far it was scrolled so expanding a row doesn't jump the list back
        // to the top (user report).
        if let sv = bagScrollView { bagScrollOffset = sv.contentView.bounds.origin.y }
        bagScrollView = nil
        subviews.forEach { $0.removeFromSuperview() }

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: topAnchor, constant: 22),
            root.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
        ])

        if !RaisingState.shared.hasActiveGame {
            buildEmpty(root)
        } else if let i = detailIndex, RaisingState.shared.party.indices.contains(i) {
            buildDetail(displayMon(RaisingState.shared.party[i], at: i), into: root)
        } else {
            buildList(root)
        }
        onContentChanged?()
    }

    // MARK: empty state (starter picker)

    private func buildEmpty(_ root: NSStackView) {
        let msg = NSTextField(wrappingLabelWithString: L("detail.empty"))
        msg.font = .rounded(14, .medium)
        msg.textColor = Palette.label
        msg.preferredMaxLayoutWidth = Self.contentWidth
        root.addArrangedSubview(msg)

        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for s in GameData.starters {
            popup.addItem(withTitle: "\(s.id) · \(Characters.displayName(s.id))")
            popup.lastItem?.tag = s.dex
        }
        popup.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        starterPopup = popup
        root.addArrangedSubview(popup)

        let start = NSButton(title: L("detail.start"), target: self, action: #selector(startTapped))
        start.bezelStyle = .rounded
        start.bezelColor = Palette.accent
        start.contentTintColor = .white
        root.addArrangedSubview(start)
    }

    @objc private func startTapped() {
        guard let dex = starterPopup?.selectedItem?.tag, dex > 0 else { return }
        // Picking a starter IS choosing raising mode: from the standalone
        // raising window the settings toggle may still be off, and a party
        // the follower never shows would read as broken. Set it before
        // startNewGame so its raisingChanged observers (follower swap,
        // settings-window sync) see the final state. UI-level on purpose —
        // selftests drive startNewGame directly and must not touch settings.
        AppSettings.shared.raisingMode = true
        RaisingState.shared.startNewGame(dex: dex)
        detailIndex = nil
        refresh()
    }

    /// The mon as it should be DISPLAYED right now: while its battle plays,
    /// the active member's HP and ailment come from the live playback gauge —
    /// the save only updates when the battle ends, so rows/detail would lag
    /// a whole fight behind otherwise.
    private func displayMon(_ mon: OwnedPokemon, at index: Int) -> OwnedPokemon {
        guard index == RaisingState.shared.save.activeIndex,
              let bc = BattleController.current,
              let frac = bc.playerGaugeFraction else { return mon }
        var live = mon
        live.currentHP = max(0, min(mon.maxHP, Int((frac * Double(mon.maxHP)).rounded())))
        live.status = bc.playerLiveStatus
        return live
    }

    // MARK: party list (mainline party-menu style)

    private func buildList(_ root: NSStackView) {
        let party = RaisingState.shared.party
        root.addArrangedSubview(sectionLabel("\(L("detail.party"))  \(party.count)/\(RaisingState.maxParty)"))

        let activeIdx = RaisingState.shared.save.activeIndex
        let recallPending = BattleController.current?.recallPending ?? false
        let switchPending = BattleController.current?.switchPendingIndex
        for (i, mon) in party.enumerated() {
            let row = PartyRowView(mon: displayMon(mon, at: i), isActive: i == activeIdx,
                                   onClick: { [weak self] in
                                       self?.detailIndex = i
                                       self?.refresh()
                                   },
                                   onSendOut: mon.isFainted || i == activeIdx ? nil : {
                                       RaisingState.shared.setActive(i)
                                   },
                                   onRecall: i == activeIdx ? {
                                       RaisingState.shared.recall()
                                   } : nil,
                                   recallPending: recallPending,
                                   switchQueued: switchPending == i)
            root.addArrangedSubview(row)
        }

        // Bag (D12): a collapsible, game-styled card. Header always visible;
        // expanding reveals a scrollable item list so a stuffed bag never
        // pushes the reset button off-panel.
        root.setCustomSpacing(16, after: root.arrangedSubviews.last ?? root)
        root.addArrangedSubview(bagHeader())
        if bagExpanded { root.addArrangedSubview(bagCard()) }

        // The standalone raising window stops here: party + bag only.
        guard showsSettings else { return }

        // Raising-only settings (moved off the general pane): encounter
        // interval + master switches for wild and item spawns.
        root.setCustomSpacing(16, after: root.arrangedSubviews.last ?? root)
        root.addArrangedSubview(sectionLabel("⚙︎ " + L("raising.settings")))
        root.addArrangedSubview(encounterRow())
        root.addArrangedSubview(fixedIntervalRow())
        let wildCB = NSButton(checkboxWithTitle: L("label.wildspawn"), target: self,
                              action: #selector(wildSpawnToggled(_:)))
        wildCB.state = AppSettings.shared.wildSpawnsEnabled ? .on : .off
        wildCB.font = .rounded(12, .medium)
        root.addArrangedSubview(wildCB)
        let itemCB = NSButton(checkboxWithTitle: L("label.itemspawn"), target: self,
                              action: #selector(itemSpawnToggled(_:)))
        itemCB.state = AppSettings.shared.itemSpawnsEnabled ? .on : .off
        itemCB.font = .rounded(12, .medium)
        root.addArrangedSubview(itemCB)
        let nameCB = NSButton(checkboxWithTitle: L("label.wildname"), target: self,
                              action: #selector(wildNameToggled(_:)))
        nameCB.state = AppSettings.shared.wildNameEnabled ? .on : .off
        nameCB.font = .rounded(12, .medium)
        root.addArrangedSubview(nameCB)
        let dmgCB = NSButton(checkboxWithTitle: L("label.damagenumbers"), target: self,
                             action: #selector(damageNumbersToggled(_:)))
        dmgCB.state = AppSettings.shared.damageNumbersEnabled ? .on : .off
        dmgCB.font = .rounded(12, .medium)
        root.addArrangedSubview(dmgCB)
        let logCB = NSButton(checkboxWithTitle: L("label.battlelog"), target: self,
                             action: #selector(battleLogToggled(_:)))
        logCB.state = AppSettings.shared.battleLogEnabled ? .on : .off
        logCB.font = .rounded(12, .medium)
        root.addArrangedSubview(logCB)

        root.setCustomSpacing(18, after: root.arrangedSubviews.last ?? root)
        let reset = NSButton(title: L("detail.reset"), target: self, action: #selector(resetTapped))
        reset.bezelStyle = .rounded
        root.addArrangedSubview(reset)
    }

    // MARK: raising settings

    private var encounterValueLabel: NSTextField?
    private weak var minuteSlider: NSSlider?
    private weak var secondsField: NSTextField?

    private func fixedIntervalRow() -> NSStackView {
        let settings = AppSettings.shared
        let toggle = NSButton(checkboxWithTitle: L("encounter.fixed"),
                              target: self, action: #selector(fixedToggled(_:)))
        toggle.state = settings.useFixedEncounters ? .on : .off
        toggle.font = .rounded(12, .medium)
        toggle.toolTip = L("encounter.fixed.tip")

        let field = NSTextField(string: String(settings.fixedEncounterSeconds))
        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        field.isEnabled = settings.useFixedEncounters
        field.target = self
        field.action = #selector(secondsChanged(_:))
        field.cell?.sendsActionOnEndEditing = true
        field.widthAnchor.constraint(equalToConstant: 60).isActive = true
        field.toolTip = L("encounter.range")
        field.setAccessibilityLabel(L("encounter.fixed") + " " + L("encounter.seconds"))
        secondsField = field
        let row = NSStackView(views: [toggle, field, monoLabel(L("encounter.seconds"), 12, .medium)])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    @objc private func fixedToggled(_ sender: NSButton) {
        let fixed = sender.state == .on
        AppSettings.shared.useFixedEncounters = fixed
        minuteSlider?.isEnabled = !fixed
        encounterValueLabel?.alphaValue = fixed ? 0.45 : 1
        secondsField?.isEnabled = fixed
        if fixed, let field = secondsField { window?.makeFirstResponder(field) }
    }

    @objc private func secondsChanged(_ sender: NSTextField) {
        if let seconds = AppSettings.parseFixedSeconds(sender.stringValue) {
            AppSettings.shared.fixedEncounterSeconds = seconds
        } else {
            NSSound.beep()
        }
        sender.stringValue = String(AppSettings.shared.fixedEncounterSeconds)
    }


    private func encounterRow() -> NSStackView {
        let label = monoLabel(L("label.encounter"), 12, .medium)
        let slider = NSSlider(value: Double(AppSettings.shared.encounterMinutes),
                              minValue: AppSettings.encounterRange.lowerBound,
                              maxValue: AppSettings.encounterRange.upperBound,
                              target: self, action: #selector(encounterChanged(_:)))
        minuteSlider = slider
        slider.isEnabled = !AppSettings.shared.useFixedEncounters
        slider.isContinuous = true
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 130).isActive = true
        let value = monoLabel(String(format: Localization.table["format.minutes"] ?? "%.0fm", AppSettings.shared.encounterMinutes), 12, .semibold)
        value.textColor = Palette.ink
        value.alphaValue = slider.isEnabled ? 1 : 0.45
        encounterValueLabel = value
        let row = NSStackView(views: [label, slider, value])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    @objc private func encounterChanged(_ sender: NSSlider) {
        AppSettings.shared.encounterMinutes = CGFloat(sender.doubleValue)
        encounterValueLabel?.stringValue = String(format: Localization.table["format.minutes"] ?? "%.0fm", sender.doubleValue)
    }

    @objc private func wildSpawnToggled(_ sender: NSButton) {
        AppSettings.shared.wildSpawnsEnabled = (sender.state == .on)
    }

    @objc private func itemSpawnToggled(_ sender: NSButton) {
        AppSettings.shared.itemSpawnsEnabled = (sender.state == .on)
    }

    @objc private func wildNameToggled(_ sender: NSButton) {
        AppSettings.shared.wildNameEnabled = (sender.state == .on)
    }

    @objc private func battleLogToggled(_ sender: NSButton) {
        AppSettings.shared.battleLogEnabled = (sender.state == .on)
    }

    @objc private func damageNumbersToggled(_ sender: NSButton) {
        AppSettings.shared.damageNumbersEnabled = (sender.state == .on)
    }

    // MARK: bag UI

    private func bagHeader() -> NSButton {
        let total = GameItem.allCases.reduce(0) { $0 + RaisingState.shared.itemCount($1) }
            + RaisingState.shared.ownedTMs.count
        let b = NSButton(title: "", target: self, action: #selector(bagToggled))
        b.isBordered = false
        b.alignment = .left
        b.attributedTitle = NSAttributedString(
            string: "\(L("detail.bag"))  ·  \(total)  \(bagExpanded ? "▾" : "▸")",
            attributes: [.font: NSFont.rounded(13, .bold), .foregroundColor: Palette.ink])
        // Bundled backpack SVG (Lucide, ISC) as a template so it tints with
        // the appearance; the old 🎒 emoji couldn't follow the palette.
        if let url = Bundle.main.url(forResource: "backpack", withExtension: "svg"),
           let icon = NSImage(contentsOf: url) {
            icon.size = NSSize(width: 15, height: 15)
            icon.isTemplate = true
            b.image = icon
            b.imagePosition = .imageLeading
            b.contentTintColor = Palette.ink
        }
        return b
    }

    @objc private func bagToggled() {
        bagExpanded.toggle()
        refresh()
    }

    /// The opened bag: capture toggle on top, then a scrollable item list.
    private func bagCard() -> NSView {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.cornerRadius = 10
        card.layer?.borderWidth = 1.5
        effectiveAppearance.performAsCurrentDrawingAppearance {
            card.layer?.backgroundColor = Palette.cardBottom.cgColor
            card.layer?.borderColor = Palette.accent.withAlphaComponent(0.45).cgColor
        }

        // Capture toggle (#2): balls only fly in battle while this is on.
        let toggle = NSButton(checkboxWithTitle: L("bag.capture"), target: self,
                              action: #selector(captureToggled(_:)))
        toggle.state = RaisingState.shared.captureEnabled ? .on : .off
        toggle.font = .rounded(12, .semibold)
        toggle.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(toggle)

        // What the toggle actually does (auto-throw rule) — one small line.
        let caption = monoLabel(L("bag.capture.caption"), 10, .regular)
        caption.textColor = .secondaryLabelColor
        caption.lineBreakMode = .byWordWrapping
        caption.maximumNumberOfLines = 2
        caption.preferredMaxLayoutWidth = Self.contentWidth - 28
        caption.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(caption)

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(divider)

        // Scrollable item list.
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let bag = GameItem.allCases.filter { RaisingState.shared.itemCount($0) > 0 }
        let tmGroups = RaisingState.shared.groupedTMs
        if bag.isEmpty && tmGroups.isEmpty {
            stack.addArrangedSubview(monoLabel("—", 12, .regular))
        }
        for item in bag {
            stack.addArrangedSubview(bagRow(item, count: RaisingState.shared.itemCount(item)))
            if expandedBagItem == item {
                stack.addArrangedSubview(bagExpansion(item))
            }
        }
        // Technical machines (user feature): one bag entry that expands into
        // the owned-TM list — each TM expands again into the move's info and
        // the teach buttons. The bag's scroll view keeps long lists in check.
        if !tmGroups.isEmpty {
            stack.addArrangedSubview(tmHeaderRow(total: RaisingState.shared.ownedTMs.count))
            if tmSectionExpanded {
                for (number, count) in tmGroups {
                    stack.addArrangedSubview(tmRow(number, count: count))
                    if expandedTM == number {
                        stack.addArrangedSubview(tmExpansion(number))
                    }
                }
            }
        }
        let doc = FlippedView()
        doc.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
        ])
        doc.layoutSubtreeIfNeeded()
        let contentH = stack.fittingSize.height
        doc.frame = NSRect(x: 0, y: 0, width: Self.contentWidth - 8, height: contentH)

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = doc
        card.addSubview(scroll)

        let expandedSomething = expandedBagItem != nil || tmSectionExpanded
        let listH = min(expandedSomething ? 230 : 150, contentH)
        // Restore the pre-rebuild scroll position (clamped to the new content).
        bagScrollView = scroll
        let offset = min(bagScrollOffset, max(0, contentH - listH))
        if offset > 0 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        NSLayoutConstraint.activate([
            card.widthAnchor.constraint(equalToConstant: Self.contentWidth),
            toggle.topAnchor.constraint(equalTo: card.topAnchor, constant: 9),
            toggle.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            caption.topAnchor.constraint(equalTo: toggle.bottomAnchor, constant: 2),
            caption.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            caption.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            divider.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 8),
            divider.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            divider.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 2),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -4),
            scroll.heightAnchor.constraint(equalToConstant: listH),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
        ])
        return card
    }

    @objc private func captureToggled(_ sender: NSButton) {
        RaisingState.shared.setCaptureEnabled(sender.state == .on)
    }

    @objc private func bagRowTapped(_ g: NSClickGestureRecognizer) {
        guard let tag = g.view?.identifier.flatMap({ Int($0.rawValue) }),
              let item = GameItem(rawValue: tag) else { return }
        expandedBagItem = expandedBagItem == item ? nil : item
        refresh()
    }

    /// Left-aligned rows of `views`, wrapping when a row would pass
    /// `maxWidth` — a long party used to run off the sideways scroller and
    /// hide its tail members (user report); now it stacks instead.
    private func wrapRows(_ views: [NSView], maxWidth: CGFloat, spacing: CGFloat = 5) -> NSStackView {
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 4
        var row: NSStackView?
        var x: CGFloat = 0
        for v in views {
            let w = v.fittingSize.width
            if row == nil || x + w > maxWidth {
                let r = NSStackView()
                r.orientation = .horizontal
                r.alignment = .centerY
                r.spacing = spacing
                col.addArrangedSubview(r)
                row = r
                x = 0
            }
            row?.addArrangedSubview(v)
            x += w + spacing
        }
        return col
    }

    /// Accordion under a tapped bag row: the item's description, then the
    /// use UI — party target buttons, or the manual throw button for balls
    /// while a battle is running.
    private func bagExpansion(_ item: GameItem) -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 5
        box.edgeInsets = NSEdgeInsets(top: 2, left: 26, bottom: 4, right: 8)

        let desc = monoLabel(item.desc, 11, .regular)
        desc.textColor = .secondaryLabelColor
        desc.lineBreakMode = .byWordWrapping
        desc.maximumNumberOfLines = 3
        desc.preferredMaxLayoutWidth = Self.contentWidth - 80
        box.addArrangedSubview(desc)

        let state = RaisingState.shared
        if item.isBall {
            // Manual throw: only meaningful while a battle is running.
            if let bc = BattleController.current, bc.playerGaugeFraction != nil {
                let queued = bc.ballPending
                let b = NSButton(title: queued ? L("bag.throw.queued") : L("bag.throw"),
                                 target: self, action: #selector(bagThrowTapped(_:)))
                b.bezelStyle = .rounded
                b.controlSize = .small
                b.font = .systemFont(ofSize: 11)
                b.tag = item.rawValue
                b.isEnabled = !queued
                box.addArrangedSubview(b)
            }
        } else {
            // Party targets — disabled where the item can't apply.
            let anyTarget = state.party.indices.contains { state.canUseItem(item, at: $0) }
            if anyTarget {
                var views: [NSView] = [monoLabel(L("bag.use"), 11, .medium)]
                for (i, mon) in state.party.enumerated() {
                    let b = NSButton(title: Characters.displayName(dex: mon.dex),
                                     target: self, action: #selector(bagUseTapped(_:)))
                    b.bezelStyle = .rounded
                    b.controlSize = .small
                    b.font = .systemFont(ofSize: 10)
                    b.tag = item.rawValue * 100 + i
                    b.isEnabled = state.canUseItem(item, at: i)
                    views.append(b)
                }
                box.addArrangedSubview(wrapRows(views, maxWidth: Self.contentWidth - 80))
            }
        }
        return box
    }

    @objc private func bagThrowTapped(_ sender: NSButton) {
        guard let item = GameItem(rawValue: sender.tag) else { return }
        _ = BattleController.current?.requestBall(item)
        refresh()
    }

    @objc private func bagUseTapped(_ sender: NSButton) {
        let item = GameItem(rawValue: sender.tag / 100)
        let idx = sender.tag % 100
        guard let item, RaisingState.shared.party.indices.contains(idx) else { return }
        if let to = RaisingState.shared.useItem(item, at: idx) {
            let a = NSAlert()
            a.messageText = Characters.displayName(dex: to)
            a.informativeText = L("evo.suffix")
            a.runModal()
        }
        refresh()
    }

    /// One bag line: pixel icon + name, count right-aligned like a game menu.
    private func bagRow(_ item: GameItem, count: Int) -> NSView {
        let icon = NSImageView()
        if let cg = item.icon {
            icon.image = NSImage(cgImage: cg, size: NSSize(width: 16, height: 16))
        }
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 18).isActive = true
        let name = monoLabel(item.displayName, 12, .medium)
        let qty = monoLabel("×\(count)", 12, .semibold)
        qty.textColor = Palette.ink
        let arrow = monoLabel(expandedBagItem == item ? "▾" : "▸", 10, .regular)
        arrow.textColor = .secondaryLabelColor
        let row = NSStackView(views: [icon, name, NSView(), qty, arrow])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: Self.contentWidth - 44).isActive = true
        row.identifier = NSUserInterfaceItemIdentifier("\(item.rawValue)")
        row.addGestureRecognizer(NSClickGestureRecognizer(target: self,
                                                          action: #selector(bagRowTapped(_:))))
        return row
    }

    // MARK: bag UI — technical machines

    /// The bag's "기술머신" line: TM icon + name, owned total, disclosure arrow.
    private func tmHeaderRow(total: Int) -> NSView {
        let icon = NSImageView()
        if let cg = GameItem.technicalMachine.icon {
            icon.image = NSImage(cgImage: cg, size: NSSize(width: 16, height: 16))
        }
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 18).isActive = true
        let name = monoLabel(GameItem.technicalMachine.displayName, 12, .medium)
        let qty = monoLabel("×\(total)", 12, .semibold)
        qty.textColor = Palette.ink
        let arrow = monoLabel(tmSectionExpanded ? "▾" : "▸", 10, .regular)
        arrow.textColor = .secondaryLabelColor
        let row = NSStackView(views: [icon, name, NSView(), qty, arrow])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: Self.contentWidth - 44).isActive = true
        row.addGestureRecognizer(NSClickGestureRecognizer(target: self,
                                                          action: #selector(tmSectionToggled)))
        return row
    }

    @objc private func tmSectionToggled() {
        tmSectionExpanded.toggle()
        refresh()
    }

    /// One owned TM: "TM26  지진", count when duplicated, disclosure arrow.
    private func tmRow(_ number: Int, count: Int) -> NSView {
        guard let tm = TMCatalog.byNumber[number] else { return NSView() }
        let name = monoLabel("\(tm.label)  \(tm.displayName)", 12, .medium)
        let qty = monoLabel(count > 1 ? "×\(count)" : "", 11, .regular)
        qty.textColor = .secondaryLabelColor
        let arrow = monoLabel(expandedTM == number ? "▾" : "▸", 10, .regular)
        arrow.textColor = .secondaryLabelColor
        let row = NSStackView(views: [name, NSView(), qty, arrow])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: 26, bottom: 0, right: 0)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: Self.contentWidth - 44).isActive = true
        row.identifier = NSUserInterfaceItemIdentifier("tm\(number)")
        row.addGestureRecognizer(NSClickGestureRecognizer(target: self,
                                                          action: #selector(tmRowTapped(_:))))
        return row
    }

    @objc private func tmRowTapped(_ g: NSClickGestureRecognizer) {
        guard let raw = g.view?.identifier?.rawValue, raw.hasPrefix("tm"),
              let number = Int(raw.dropFirst(2)) else { return }
        expandedTM = expandedTM == number ? nil : number
        refresh()
    }

    /// Accordion under a tapped TM: the move's type/stats/description, then
    /// the teach buttons (enabled only for members whose species can learn it
    /// and don't already know the move).
    private func tmExpansion(_ number: Int) -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 5
        box.edgeInsets = NSEdgeInsets(top: 2, left: 40, bottom: 4, right: 8)
        guard let tm = TMCatalog.byNumber[number], let m = tm.move else { return box }

        let meta = NSStackView(views: [TypeBadge(m.type ?? "Neutral"),
                                       monoLabel(m.localizedCategory, 11, .medium)])
        meta.orientation = .horizontal
        meta.alignment = .centerY
        meta.spacing = 8
        box.addArrangedSubview(meta)
        let stats = "\(L("move.power")) \(m.powerText)   \(L("move.accuracy")) \(m.accuracyText)"
        box.addArrangedSubview(monoLabel(stats, 11, .medium))
        if let d = m.localizedDesc, !d.isEmpty {
            let desc = NSTextField(wrappingLabelWithString: d)
            desc.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            desc.textColor = .secondaryLabelColor
            desc.preferredMaxLayoutWidth = Self.contentWidth - 96
            box.addArrangedSubview(desc)
        }

        let state = RaisingState.shared
        if state.party.indices.contains(where: { state.canUseTM(number, at: $0) }) {
            var views: [NSView] = [monoLabel(L("bag.use"), 11, .medium)]
            for (i, mon) in state.party.enumerated() {
                let b = NSButton(title: Characters.displayName(dex: mon.dex),
                                 target: self, action: #selector(tmUseTapped(_:)))
                b.bezelStyle = .rounded
                b.controlSize = .small
                b.font = .systemFont(ofSize: 10)
                b.tag = number * 100 + i
                b.isEnabled = state.canUseTM(number, at: i)
                views.append(b)
            }
            box.addArrangedSubview(wrapRows(views, maxWidth: Self.contentWidth - 96))
        } else {
            let none = monoLabel(L("tm.nobody"), 11, .regular)
            none.textColor = .tertiaryLabelColor
            box.addArrangedSubview(none)
        }
        return box
    }

    @objc private func tmUseTapped(_ sender: NSButton) {
        let number = sender.tag / 100
        let idx = sender.tag % 100
        RaisingState.shared.useTM(number, at: idx)
        refresh()
    }

    @objc private func resetTapped() {
        let alert = NSAlert()
        alert.messageText = L("detail.reset")
        alert.addButton(withTitle: Localization.table["button.confirm"] ?? "OK")
        alert.addButton(withTitle: Localization.table["button.cancel"] ?? "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            RaisingState.shared.reset()
            detailIndex = nil
            refresh()
        }
    }

    // MARK: detail (Gen 1/2 summary style)

    private func buildDetail(_ mon: OwnedPokemon, into root: NSStackView) {
        guard let s = mon.species else { return }

        let back = NSButton(title: "‹ \(L("detail.party"))", target: self, action: #selector(backToList))
        back.bezelStyle = .rounded
        back.isBordered = false
        back.contentTintColor = Palette.ink
        back.attributedTitle = NSAttributedString(string: "‹ \(L("detail.party"))",
            attributes: [.foregroundColor: Palette.ink, .font: NSFont.rounded(13, .semibold)])
        root.addArrangedSubview(back)

        // Bordered retro summary box.
        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.wantsLayer = true
        box.layer?.cornerRadius = 8
        box.layer?.borderWidth = 2
        applyBoxColors(box)
        box.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        root.addArrangedSubview(box)

        let inner = NSStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 8
        inner.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
        ])

        // Header: sprite + name/level/gender/type.
        let sprite = NSImageView()
        sprite.image = CharacterPreviewView.stillImage(s.id)
        sprite.imageScaling = .scaleProportionallyUpOrDown
        sprite.translatesAutoresizingMaskIntoConstraints = false
        sprite.widthAnchor.constraint(equalToConstant: 68).isActive = true
        sprite.heightAnchor.constraint(equalToConstant: 68).isActive = true

        let g = L("detail.gender.\(mon.gender.rawValue)")
        let typeRow = NSStackView(views: [monoLabel(Localization.level(mon.level), 12, .medium)])
        typeRow.orientation = .horizontal
        typeRow.alignment = .centerY
        typeRow.spacing = 6
        for t in [s.type1, s.type2].compactMap({ $0 }) { typeRow.addArrangedSubview(TypeBadge(t)) }
        let headText = NSStackView(views: [
            monoLabel("\(Characters.displayName(s.id))  \(g)", 15, .bold),
            typeRow,
        ])
        headText.orientation = .vertical
        headText.alignment = .leading
        headText.spacing = 6
        let header = NSStackView(views: [sprite, headText])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12
        inner.addArrangedSubview(header)

        // HP line + status badge + bar.
        let hpRow = NSStackView(views: [monoLabel("\(L("detail.hp"))  \(mon.currentHP)/\(mon.maxHP)", 12, .semibold)])
        hpRow.orientation = .horizontal
        hpRow.alignment = .centerY
        hpRow.spacing = 8
        if let badge = StatusBadge(mon: mon) { hpRow.addArrangedSubview(badge) }
        inner.addArrangedSubview(hpRow)
        inner.addArrangedSubview(HPBarView(current: mon.currentHP, max: mon.maxHP, width: Self.contentWidth - 28))
        if mon.isFainted {
            // Countdown to the timed revive (level × 2 min, capped at 1h).
            let l = monoLabel("\(L("detail.revive.in"))  \(mon.timeUntilRevive)", 11, .semibold)
            l.textColor = .systemRed
            inner.addArrangedSubview(l)
        }

        // Stats block (EoS model: no Speed stat).
        let st = GameData.stats(s, level: mon.level, ivs: mon.ivs)
        func statLine(_ key: String, _ fallback: String, _ value: Int) -> String {
            let label = Localization.table["panel." + key].map { $0 + "   " } ?? fallback
            return label + String(format: "%4d", value)
        }
        let statsText = [
            statLine("atk", "ATTACK   ", st.atk),
            statLine("def", "DEFENSE  ", st.def),
            statLine("spa", "SP.ATK   ", st.spAtk),
            statLine("spd", "SP.DEF   ", st.spDef),
            statLine("spe", "SPEED    ", st.spe),
        ].joined(separator: "\n")
        inner.addArrangedSubview(divider())
        inner.addArrangedSubview(monoLabel(statsText, 12, .medium))
        // EXP: remaining to the next level + a gauge over this level's span.
        let (expLeft, expFrac) = mon.expToNext
        inner.addArrangedSubview(monoLabel("\(L("detail.exp.next"))  \(expLeft)", 11, .regular))
        inner.addArrangedSubview(HPBarView(current: Int(expFrac * 1000), max: 1000,
                                           width: Self.contentWidth - 28, color: .systemBlue))

        // Moves (click a row to expand/collapse its type + description inline).
        // Each row carries a PMD-style ON/OFF switch: OFF moves stay known but
        // the battle AI skips them; all OFF -> the weak typeless regular attack.
        inner.addArrangedSubview(divider())
        inner.addArrangedSubview(monoLabel("▶ \(L("detail.moves"))", 12, .bold))
        for id in mon.moves {
            let enabled = mon.isMoveEnabled(id)
            let name = moveRow(id, enabled: enabled)
            name.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let toggle = NSSwitch()
            toggle.controlSize = .mini
            toggle.state = enabled ? .on : .off
            toggle.target = self
            toggle.action = #selector(moveToggled(_:))
            toggle.tag = id
            toggle.toolTip = L("detail.move.toggle.tip")
            let row = NSStackView(views: [name, toggle])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            row.widthAnchor.constraint(equalToConstant: Self.contentWidth - 28).isActive = true
            inner.addArrangedSubview(row)
            if expandedMove == id { inner.addArrangedSubview(moveDetailInline(id)) }
        }
        if !mon.moves.isEmpty, mon.moves.allSatisfy({ !mon.isMoveEnabled($0) }) {
            let hint = monoLabel(L("detail.moves.alloff"), 11, .regular)
            hint.textColor = .secondaryLabelColor
            inner.addArrangedSubview(hint)
        }

        // Move reminder (user feature): everything the species could know at
        // this level is relearnable — a caught wild regains its full
        // learnset. Same accordion pattern as the bag; a full moveset routes
        // through the level-up replace prompt.
        if let idx0 = detailIndex {
            let remember = RaisingState.shared.relearnableMoves(at: idx0)
            if !remember.isEmpty {
                let head = NSButton(title: "💭 \(L("detail.remember")) · \(remember.count)  \(rememberExpanded ? "▾" : "▸")",
                                    target: self, action: #selector(rememberToggled))
                head.isBordered = false
                head.alignment = .left
                head.font = .rounded(12, .bold)
                head.contentTintColor = Palette.ink
                inner.addArrangedSubview(head)
                if rememberExpanded {
                    // Long learnsets scroll instead of stretching the panel
                    // (user request): cap at ~6 rows, bag-list pattern.
                    let list = NSStackView()
                    list.orientation = .vertical
                    list.alignment = .leading
                    list.spacing = 4
                    list.translatesAutoresizingMaskIntoConstraints = false
                    for (moveId, lv) in remember {
                        let name = GameData.moves[moveId]?.displayName ?? "#\(moveId)"
                        let b = NSButton(title: "\(name)  ·  \(String(format: L("detail.remember.lv"), String(lv)))",
                                         target: self, action: #selector(rememberTapped(_:)))
                        b.bezelStyle = .rounded
                        b.controlSize = .small
                        b.font = .systemFont(ofSize: 11)
                        b.tag = moveId
                        list.addArrangedSubview(b)
                    }
                    let doc = FlippedView()
                    doc.addSubview(list)
                    NSLayoutConstraint.activate([
                        list.topAnchor.constraint(equalTo: doc.topAnchor),
                        list.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
                        list.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
                    ])
                    doc.layoutSubtreeIfNeeded()
                    let contentH = list.fittingSize.height
                    doc.frame = NSRect(x: 0, y: 0, width: Self.contentWidth - 40, height: contentH)
                    let scroll = NSScrollView()
                    scroll.translatesAutoresizingMaskIntoConstraints = false
                    scroll.hasVerticalScroller = true
                    scroll.drawsBackground = false
                    scroll.documentView = doc
                    scroll.heightAnchor.constraint(equalToConstant: min(150, contentH)).isActive = true
                    scroll.widthAnchor.constraint(equalToConstant: Self.contentWidth - 36).isActive = true
                    inner.addArrangedSubview(scroll)
                }
            }
        }

        // Usable items on this mon (Phase 3c): potions when hurt, a revive
        // when fainted, evolution items when they'd trigger one (C3/D8-1).
        // While its battle plays, the follower's potions stay VISIBLE even at
        // a full gauge (just disabled) — entering a fight at 100% must not
        // hide the buttons forever; the battle timer refresh enables them the
        // moment the gauge dips.
        guard let idx = detailIndex else { return }
        let state = RaisingState.shared
        let battlingActive = idx == state.save.activeIndex
            && BattleController.current?.playerGaugeFraction != nil
        let shown = GameItem.allCases.filter { item in
            if state.canUseItem(item, at: idx) { return true }
            return battlingActive && (item.healAmount > 0 || item.curesStatus) && state.itemCount(item) > 0
        }
        if !shown.isEmpty {
            let itemStack = NSStackView()
            itemStack.orientation = .vertical
            itemStack.alignment = .leading
            itemStack.spacing = 6
            for item in shown {
                let b = NSButton(title: "\(item.displayName)  ×\(state.itemCount(item))",
                                 target: self, action: #selector(useItemTapped(_:)))
                b.bezelStyle = .rounded
                b.tag = item.rawValue
                b.isEnabled = state.canUseItem(item, at: idx)
                if let cg = item.icon {
                    b.image = NSImage(cgImage: cg, size: NSSize(width: 16, height: 16))
                    b.imagePosition = .imageLeading
                }
                itemStack.addArrangedSubview(b)
            }
            root.addArrangedSubview(itemStack)
        }

        // Debug trainer (kept for PMF_FAST_BATTLE test runs only) + release.
        let actions = NSStackView(views: [])
        actions.orientation = .horizontal
        actions.spacing = 8
        if ProcessInfo.processInfo.environment["PMF_FAST_BATTLE"] != nil {
            let train = NSButton(title: L("train.button"), target: self, action: #selector(trainTapped))
            train.bezelStyle = .rounded
            actions.addArrangedSubview(train)
        }
        if idx == RaisingState.shared.save.activeIndex {
            let back = NSButton(title: L("detail.recall"), target: self, action: #selector(recallActiveTapped))
            back.bezelStyle = .rounded
            back.contentTintColor = Palette.danger
            if BattleController.current?.recallPending == true {
                back.isEnabled = false
            }
            actions.addArrangedSubview(back)
        } else if !mon.isFainted {
            let out = NSButton(title: L("detail.sendout"), target: self, action: #selector(sendOutTapped))
            out.bezelStyle = .rounded
            out.contentTintColor = .systemBlue
            // A mid-battle switch to THIS member is already queued for the
            // turn boundary — nothing more to click.
            if BattleController.current?.switchPendingIndex == idx {
                out.isEnabled = false
            }
            actions.addArrangedSubview(out)
        }
        let release = NSButton(title: L("detail.release"), target: self, action: #selector(releaseTapped))
        release.bezelStyle = .rounded
        release.contentTintColor = .systemRed
        actions.addArrangedSubview(release)
        root.addArrangedSubview(actions)
    }

    @objc private func sendOutTapped() {
        guard let i = detailIndex else { return }
        RaisingState.shared.setActive(i)
        refresh()
    }

    @objc private func recallActiveTapped() {
        RaisingState.shared.recall()
        refresh()
    }

    @objc private func useItemTapped(_ sender: NSButton) {
        guard let i = detailIndex, let item = GameItem(rawValue: sender.tag) else { return }
        let evolved = RaisingState.shared.useItem(item, at: i)
        if let to = evolved {
            let a = NSAlert()
            a.messageText = Characters.displayName(dex: to)
            a.informativeText = L("evo.suffix")
            a.runModal()
        }
        refresh()
    }

    /// Release the mon back to the wild (D14) after a confirmation.
    @objc private func releaseTapped() {
        guard let i = detailIndex, RaisingState.shared.party.indices.contains(i) else { return }
        let mon = RaisingState.shared.party[i]
        let a = NSAlert()
        a.messageText = L("detail.release")
        a.informativeText = Characters.displayName(dex: mon.dex)
        a.addButton(withTitle: Localization.table["button.confirm"] ?? "OK")
        a.addButton(withTitle: Localization.table["button.cancel"] ?? "Cancel")
        if a.runModal() == .alertFirstButtonReturn {
            RaisingState.shared.release(at: i)
            detailIndex = nil
            refresh()
        }
    }

    @objc private func trainTapped() {
        guard let i = detailIndex, RaisingState.shared.party.indices.contains(i) else { return }
        RaisingState.shared.setActive(i)
        let result = RaisingState.shared.gainExp(300)     // demo amount
        for moveId in result.pendingMoves { promptLearn(moveId) }
        if let from = result.evolvedFrom, let to = result.evolvedTo {
            let a = NSAlert()
            a.messageText = Characters.displayName(dex: from) + L("evo.suffix")
            a.informativeText = "→ \(Characters.displayName(dex: to))"
            a.runModal()
        }
        refresh()
    }

    /// Party is full (4 moves): ask which move to forget, or decline (#5).
    private func promptLearn(_ moveId: Int) {
        guard let i = detailIndex, RaisingState.shared.party.indices.contains(i) else { return }
        let mon = RaisingState.shared.party[i]
        let newName = GameData.moves[moveId]?.displayName ?? "Move \(moveId)"
        let a = NSAlert()
        a.messageText = "\(L("learn.title"))  \(newName)"
        a.accessoryView = moveAccessoryView(moveId)         // type badge + PP/power + description
        for id in mon.moves {
            a.addButton(withTitle: GameData.moves[id]?.displayName ?? "Move \(id)")
        }
        a.addButton(withTitle: L("learn.skip"))
        a.buttons.first?.keyEquivalent = ""                 // no default/highlighted button
        let slot = a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        RaisingState.shared.learnMove(moveId, replacing: slot < mon.moves.count ? slot : nil)
    }

    // A clickable move line (monospace, retro) that expands/collapses its
    // detail. A toggled-OFF move renders dimmed.
    private func moveRow(_ id: Int, enabled: Bool = true) -> NSButton {
        let m = GameData.moves[id]
        let name = m?.displayName ?? "Move \(id)"
        let arrow = expandedMove == id ? "▾" : "▸"
        let b = NSButton(title: "", target: self, action: #selector(moveTapped(_:)))
        b.isBordered = false
        b.tag = id
        b.alignment = .left
        b.attributedTitle = NSAttributedString(string: "\(arrow) \(name)", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: enabled ? Palette.label : NSColor.tertiaryLabelColor])
        return b
    }

    @objc private func moveTapped(_ sender: NSButton) {
        expandedMove = (expandedMove == sender.tag) ? nil : sender.tag
        refresh()
    }

    @objc private func rememberToggled() {
        rememberExpanded.toggle()
        refresh()
    }

    @objc private func rememberTapped(_ sender: NSButton) {
        guard let idx = detailIndex else { return }
        RaisingState.shared.relearn(sender.tag, at: idx)
        refresh()
    }

    @objc private func moveToggled(_ sender: NSSwitch) {
        guard let i = detailIndex else { return }
        RaisingState.shared.setMoveEnabled(sender.tag, sender.state == .on, at: i)
        refresh()   // re-dim the row / show or hide the all-OFF hint
    }

    // Inline expansion under a move row: type badge, category/PP/power, description.
    private func moveDetailInline(_ id: Int) -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 5
        box.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 6, right: 0)
        guard let m = GameData.moves[id] else { return box }

        // Line 1: type badge + category. Line 2: power/accuracy — kept on
        // its own row so it never overflows the card width and gets clipped.
        let meta = NSStackView(views: [TypeBadge(m.type ?? "Neutral"),
                                       monoLabel(m.localizedCategory, 11, .medium)])
        meta.orientation = .horizontal
        meta.alignment = .centerY
        meta.spacing = 8
        box.addArrangedSubview(meta)
        let stats = "\(L("move.power")) \(m.powerText)   \(L("move.accuracy")) \(m.accuracyText)"
        box.addArrangedSubview(monoLabel(stats, 11, .medium))

        if let d = m.localizedDesc, !d.isEmpty {
            let desc = NSTextField(wrappingLabelWithString: d)
            desc.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            desc.textColor = Palette.label
            desc.preferredMaxLayoutWidth = Self.contentWidth - 40
            box.addArrangedSubview(desc)
        }
        return box
    }

    /// A boxed view (type badge + category/PP/power + description) for the
    /// learn-move NSAlert accessory, so the new move's type shows as a color badge.
    private func moveAccessoryView(_ id: Int) -> NSView {
        let width: CGFloat = 260
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        if let m = GameData.moves[id] {
            let meta = NSStackView(views: [TypeBadge(m.type ?? "Neutral"),
                                           monoLabel(m.localizedCategory, 11, .medium)])
            meta.orientation = .horizontal
            meta.alignment = .centerY
            meta.spacing = 8
            stack.addArrangedSubview(meta)
            let stats = "\(L("move.power")) \(m.powerText)   \(L("move.accuracy")) \(m.accuracyText)"
            stack.addArrangedSubview(monoLabel(stats, 11, .medium))
            if let d = m.localizedDesc, !d.isEmpty {
                let desc = NSTextField(wrappingLabelWithString: d)
                desc.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                desc.textColor = Palette.label
                desc.preferredMaxLayoutWidth = width
                stack.addArrangedSubview(desc)
            }
        }
        // NSAlert lays out accessory views best by frame; size it via Auto Layout
        // then freeze the fitting height into an explicit frame.
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        container.layoutSubtreeIfNeeded()
        container.frame = NSRect(x: 0, y: 0, width: width, height: stack.fittingSize.height)
        return container
    }

    @objc private func backToList() {
        detailIndex = nil
        refresh()
    }

    // MARK: small builders

    private func sectionLabel(_ t: String) -> NSTextField {
        let l = NSTextField(labelWithString: t)
        l.font = .rounded(13, .bold)
        l.textColor = Palette.label
        return l
    }

    private func monoLabel(_ t: String, _ size: CGFloat, _ weight: NSFont.Weight) -> NSTextField {
        let l = NSTextField(labelWithString: t)
        l.font = .monospacedSystemFont(ofSize: size, weight: weight)
        l.textColor = Palette.label
        l.maximumNumberOfLines = 0
        return l
    }

    private func divider() -> NSBox {
        let b = NSBox()
        b.boxType = .separator
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: Self.contentWidth - 28).isActive = true
        return b
    }

    private func applyBoxColors(_ box: NSView) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            box.layer?.backgroundColor = Palette.cardTop.cgColor
            box.layer?.borderColor = Palette.cardBorder.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

}

// MARK: - Status badge (mainline-style PAR/SLP/BRN/PSN/FRZ chip; FNT when fainted)

final class StatusBadge: NSView {
    private static let style: [String: (String, NSColor)] = [
        "paralysis": ("PAR", .systemYellow),
        "sleep": ("SLP", .systemGray),
        "burn": ("BRN", .systemOrange),
        "poison": ("PSN", .systemPurple),
        "badPoison": ("PSN", .systemPurple),
        "freeze": ("FRZ", .systemTeal),
        "fainted": ("FNT", .systemRed),
    ]

    /// nil when the mon is healthy (no badge to show).
    init?(mon: OwnedPokemon) {
        let key = mon.isFainted ? "fainted" : (mon.status ?? "")
        guard let (abbr, color) = StatusBadge.style[key] else { return nil }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.backgroundColor = color.withAlphaComponent(0.9).cgColor
        let l = NSTextField(labelWithString: Localization.table["status." + key] ?? abbr)
        l.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
        l.textColor = .white
        l.translatesAutoresizingMaskIntoConstraints = false
        addSubview(l)
        NSLayoutConstraint.activate([
            l.centerXAnchor.constraint(equalTo: centerXAnchor),
            l.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthAnchor.constraint(equalTo: l.widthAnchor, constant: 10),
            heightAnchor.constraint(equalTo: l.heightAnchor, constant: 4),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}

// MARK: - HP bar (track + ratio-colored fill), works in both stack & frame layout

final class HPBarView: NSView {
    private let w: CGFloat
    /// Ratio-colored (green/yellow/red) by default; pass `color` for a fixed
    /// fill (e.g. the blue EXP gauge).
    init(current: Int, max: Int, width: CGFloat, color: NSColor? = nil) {
        self.w = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 8))
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor

        let ratio = max > 0 ? Swift.max(0, Swift.min(1, CGFloat(current) / CGFloat(max))) : 0
        if ratio > 0 {                       // no sliver of fill at 0 HP
            let fill = NSView(frame: NSRect(x: 0, y: 0, width: Swift.max(2, width * ratio), height: 8))
            fill.autoresizingMask = []
            fill.wantsLayer = true
            fill.layer?.cornerRadius = 4
            let auto: NSColor = ratio > 0.5 ? .systemGreen : (ratio > 0.2 ? .systemYellow : .systemRed)
            fill.layer?.backgroundColor = (color ?? auto).cgColor
            addSubview(fill)
        }
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var intrinsicContentSize: NSSize { NSSize(width: w, height: 8) }
}

// MARK: - Party row (sprite + name + Lv + HP bar), clickable

/// Frame-based container whose y grows downward (rows lay out top-down).
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class PartyRowView: NSView {
    private let onClick: () -> Void
    private let onSendOut: (() -> Void)?
    private let onRecall: (() -> Void)?
    override var isFlipped: Bool { true }

    /// `isActive` marks the mon currently out on the desktop; `onSendOut`
    /// (when non-nil) shows the swap button that makes this one the follower,
    /// `onRecall` the withdraw button that puts the active one away.
    /// `recallPending` disables the withdraw button while a mid-battle recall
    /// waits for the turn to finish; `switchQueued` dims the send-out button
    /// of the member a mid-battle switch is already queued for.
    init(mon: OwnedPokemon, isActive: Bool,
         onClick: @escaping () -> Void, onSendOut: (() -> Void)?,
         onRecall: (() -> Void)? = nil, recallPending: Bool = false,
         switchQueued: Bool = false) {
        self.onClick = onClick
        self.onSendOut = onSendOut
        self.onRecall = onRecall
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 50))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 300).isActive = true
        heightAnchor.constraint(equalToConstant: 50).isActive = true
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.backgroundColor = Palette.cardTop.cgColor
        layer?.borderWidth = isActive ? 2 : 1
        layer?.borderColor = isActive ? Palette.accent.cgColor : Palette.cardBorder.cgColor

        let folder = Characters.folder(dex: mon.dex)

        let sprite = NSImageView(frame: NSRect(x: 6, y: 5, width: 40, height: 40))
        sprite.image = CharacterPreviewView.stillImage(folder)
        sprite.imageScaling = .scaleProportionallyUpOrDown
        addSubview(sprite)

        var title = "\(Characters.displayName(folder))   \(Localization.level(mon.level))"
        if isActive { title = "▶ " + title }
        let name = NSTextField(labelWithString: title)
        name.font = .rounded(13, .semibold)
        name.textColor = mon.isFainted ? .systemRed : (isActive ? Palette.ink : Palette.label)
        name.frame = NSRect(x: 54, y: 6, width: 210, height: 18)
        addSubview(name)

        let bar = HPBarView(current: mon.currentHP, max: mon.maxHP, width: 150)
        bar.frame = NSRect(x: 54, y: 30, width: 150, height: 8)
        addSubview(bar)

        let hp = NSTextField(labelWithString: mon.isFainted
            ? "\(L("detail.revive.in")) \(mon.timeUntilRevive)"
            : "\(mon.currentHP)/\(mon.maxHP)")
        hp.font = .monospacedSystemFont(ofSize: 9, weight: .medium)
        hp.textColor = mon.isFainted ? .systemRed : Palette.label
        hp.alignment = .right
        hp.frame = NSRect(x: 152, y: 27, width: 108, height: 14)
        addSubview(hp)

        if let badge = StatusBadge(mon: mon) {
            addSubview(badge)
            NSLayoutConstraint.activate([
                badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -36),
                badge.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            ])
        }

        if onSendOut != nil {
            let b = NSButton(title: "", target: self, action: #selector(sendOutTapped))
            b.isBordered = false
            if let img = NSImage(systemSymbolName: "arrowshape.right.circle.fill",
                                 accessibilityDescription: L("detail.sendout"))?
                .withSymbolConfiguration(.init(pointSize: 19, weight: .semibold)) {
                b.image = img
                b.contentTintColor = .systemBlue
            } else {
                b.title = "▶"
            }
            b.frame = NSRect(x: 268, y: 13, width: 26, height: 24)
            b.toolTip = L("detail.sendout")
            if switchQueued { b.isEnabled = false; b.alphaValue = 0.4 }
            addSubview(b)
        }
        if onRecall != nil {
            let b = NSButton(title: "", target: self, action: #selector(recallTapped))
            b.isBordered = false
            if let img = NSImage(systemSymbolName: "arrowshape.left.circle.fill",
                                 accessibilityDescription: "recall")?
                .withSymbolConfiguration(.init(pointSize: 19, weight: .semibold)) {
                b.image = img
                b.contentTintColor = Palette.danger
            } else {
                b.title = "◀"
            }
            b.frame = NSRect(x: 268, y: 13, width: 26, height: 24)
            b.toolTip = L("detail.recall")
            if recallPending { b.isEnabled = false; b.alphaValue = 0.4 }
            addSubview(b)
        }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func sendOutTapped() { onSendOut?() }
    @objc private func recallTapped() { onRecall?() }

    override func mouseDown(with event: NSEvent) { onClick() }
}
