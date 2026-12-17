// Debug hook: `--selftest-core` exercises the platform-neutral core (game
// data, growth/evolution, one battle, battle-log composition, save write)
// against the bundled resources, prints a PASS/FAIL report, and exits. Runs
// identically on macOS and Windows — the parity gate for CI (W15/W18).

import Foundation

func runCoreSelftestsIfRequested() {
    runParityDumpIfRequested()   // --dump-parity <seed> (exits in here)
    guard CommandLine.arguments.contains("--selftest-core") else { return }
    // The selftest RESETS the party. Refuse to touch the real save: it only
    // runs against a scratch directory (PMF_SAVE_DIR redirects persistence).
    guard let saveDir = ProcessInfo.processInfo.environment["PMF_SAVE_DIR"] else {
        print("refusing --selftest-core: it resets the save. Set PMF_SAVE_DIR to a scratch directory first.")
        exit(2)
    }

    var failures = 0
    func check(_ cond: Bool, _ label: String) {
        print("\(cond ? "PASS" : "FAIL")  \(label)")
        if !cond { failures += 1 }
    }

    print("=== core selftest ===")
    print("resources: \(Resources.root.path)")
    print("language: \(Localization.pickLanguage())")

    // Localization: the shared .strings parser resolves keys.
    check(L("log.crit") != "log.crit", "strings table resolves (log.crit = \(L("log.crit")))")

    for locale in ["zh-Hans-CN", "zh_CN", "zh-SG", "zh_CN.UTF-8", "zh-CN-u-nu-hanidec"] {
        check(Localization.pickLanguage(override: "auto", preferred: [locale]) == "zh-Hans",
              "Simplified Chinese locale " + locale)
    }
    check(Localization.pickLanguage(override: "auto", preferred: ["zh-Hant-TW", "ja-JP"]) == "ja",
          "Traditional Chinese falls through to the next preference")
    check(Localization.pickLanguage(override: "ko", preferred: ["zh-CN"]) == "ko", "language override wins")
    let zh = Localization.load("zh-Hans") ?? [:]
    check(zh["pokemon.004"] == "小火龙" && zh["move.name.217"] == "叫声", "Chinese species and move names")
    check((1...251).allSatisfy { zh["pokemon." + Characters.folder(dex: $0)] != nil }, "Chinese Pokédex")
    let en = Localization.load("en") ?? [:]
    check(!en.isEmpty && en.keys.allSatisfy { zh[$0] != nil }, "Chinese UI covers English keys")

    // A simulated clock keeps the test deterministic and independent of frame rate.
    var clock = FixedEncounterTimer()
    check(!clock.due(at: 0, seconds: 45) && !clock.due(at: 44.99, seconds: 45)
          && clock.due(at: 45, seconds: 45) && clock.due(at: 90, seconds: 45), "fixed cadence")
    check(!clock.due(at: 100, seconds: 10) && clock.due(at: 110, seconds: 10), "edited interval restarts")
    check(clock.due(at: 200, seconds: 10) && !clock.due(at: 200, seconds: 10), "no catch-up burst")
    clock.reset()
    check(!clock.isArmed && !clock.due(at: 300, seconds: 10), "resume waits a full interval")
    check(["", "0", "-1", "3.5", "86401", "99999999999999999999999"].allSatisfy {
        AppSettings.parseFixedSeconds($0) == nil
    }, "reject invalid seconds")
    check(AppSettings.parseFixedSeconds(" 45 ") == 45 && AppSettings.parseFixedSeconds("1") == 1
          && AppSettings.parseFixedSeconds("86400") == 86400, "accept valid seconds")

    // Game data from the bundle.
    print("GameData: species=\(GameData.species.count) moves=\(GameData.moves.count) starters=\(GameData.starters.count) typechart=\(TypeChart.chart.count)")
    check(GameData.species.count == 251, "species.json loaded (251)")
    check(GameData.moves.count > 500, "moves.json loaded")
    check(TypeChart.chart.count >= 17, "typechart.json loaded")

    // TM catalog (Gen 4 machines, tm.json).
    print("TMCatalog: tms=\(TMCatalog.byNumber.count) learnsets=\(TMCatalog.learnsets.count)")
    check(TMCatalog.byNumber.count == 92, "tm.json TM list loaded (92)")
    check(TMCatalog.all.allSatisfy { GameData.moves[$0.moveId] != nil },
          "every TM maps to a known move")
    check(TMCatalog.learnsets.count == 251, "tm.json learnsets loaded (251)")
    check(TMCatalog.canLearn(dex: 25, tm: 24), "Pikachu learns TM24 Thunderbolt")
    check(TMCatalog.learnsets[129]?.isEmpty == true, "Magikarp learns no TMs")

    // Battle text localization (user report): the fixed engine tags and the
    // float labels must resolve to strings, and a "self "-prefixed stat tag
    // must parse instead of falling through to the raw-English generic line.
    check(L("log.tag.taunt") != "log.tag.taunt", "log.tag strings present")
    check(L("float.tag.taunt") != "float.tag.taunt", "float.tag strings present")
    check(L("float.super") != "float.super", "float strings present")
    let selfDrop = BattleController.floatLabel(for: "self SP.ATK -2")
    check(selfDrop != "self SP.ATK -2", "self stat tag localizes (\(selfDrop))")

    // Raising state: new game, growth, L16 evolution.
    let st = RaisingState.shared
    st.reset()
    st.startNewGame(dex: 1)
    check(st.active != nil, "startNewGame -> active mon")
    st.setActive(0)
    let g = st.gainExp(50000)
    if let m = st.active {
        let evo = (g.evolvedFrom != nil) ? "\(g.evolvedFrom!)->\(g.evolvedTo!)" : "none"
        print("train: Lv\(m.level) dex=\(m.dex) \(Characters.displayName(dex: m.dex)) evolved=\(evo)")
        check(m.level > 5, "gainExp levels up")
        check(g.evolvedTo != nil, "L16 evolution fired")
    }

    // One battle + battle-log composition (no unresolved localization keys).
    if let p = Battler(mon: st.active!), let w = Battler(wildDex: 16, level: 12) {
        let r = BattleEngine.run(player: p, wild: w)
        print("battle: \(p.name) L\(p.level) vs wild \(w.name) L\(w.level) -> \(r.playerWon ? "WIN" : "LOSE") in \(r.events.count) events, exp=\(r.expGained)")
        check(!r.events.isEmpty, "battle produced events")
        let turns = r.events.map(\.turn)
        check(zip(turns, turns.dropFirst()).allSatisfy { $0 <= $1 }, "turn stamps monotonic")
        var logs = [BattleLog.battleStart(wildName: w.name)]
        logs += r.events.flatMap { BattleLog.lines(for: $0, playerName: p.name, wildName: w.name) }
                        .map { $0.text }
        let unresolved = logs.filter { $0.contains("log.") }
        check(unresolved.isEmpty, "battle log resolves all keys (\(logs.count) lines)")
    } else {
        check(false, "battlers construct")
    }

    // TM teach flow: a granted TM06 (Toxic) replaces a move through the same
    // learnMove path the prompt buttons use, and is consumed on the learn.
    if let tm6 = TMCatalog.byNumber[6], let mon = st.active {
        st.addTM(6)
        check(st.ownedTMs == [6], "addTM grants TM06")
        check(st.canUseTM(6, at: 0) == (TMCatalog.canLearn(dex: mon.dex, tm: 6)
                                        && !mon.moves.contains(tm6.moveId)),
              "canUseTM gates on species learnset + known moves")
        st.learnMove(tm6.moveId, replacing: 0, at: 0, consumingTM: 6)
        check(st.party[0].moves.first == tm6.moveId, "TM06 taught via replace")
        check(st.ownedTMs.isEmpty, "TM06 consumed on learn")
    } else {
        check(false, "TM06 present in catalog")
    }

    // TM pickup announcement (user request): the surprise-bag grant reports
    // which TMs it rolled so the pickup site can label them ("TM09 잠자기").
    let rolled = st.addItem(.technicalMachine, 2)
    check(rolled.count == 2 && rolled.allSatisfy { TMCatalog.byNumber[$0] != nil },
          "addItem(.technicalMachine) reports rolled TM numbers (\(rolled))")
    check(Array(st.ownedTMs.suffix(2)) == rolled, "rolled TMs landed in the bag")
    check(st.addItem(.potion).isEmpty, "non-TM addItem reports no TMs")

    // Save landed in the scratch directory.
    let saveFile = URL(fileURLWithPath: saveDir, isDirectory: true).appendingPathComponent("raising.json")
    check(FileManager.default.fileExists(atPath: saveFile.path), "save file written")

    // Move-effect sprites (rom-extract output, gitignored): informational
    // only — absent on CI runners and fresh clones, where battles fall back
    // to bursts/lunges. Present -> the three staple clips must decode.
    print("move effects mapped=\(MoveEffects.map.count)")
    for (label, id) in [("Tackle", 154), ("Ember", 262), ("Thunderbolt", 129)] {
        if let c = EffectPlayer.clip(forMove: id) {
            print("  effect \(label): steps=\(c.steps.count) ticks=\(c.totalTicks) loop=\(c.loop)")
        } else {
            print("  effect \(label): absent (gamedata/effects not bundled — see rom-extract/README.md)")
        }
    }

    print(failures == 0 ? "=== core selftest: ALL PASS ===" : "=== core selftest: \(failures) FAILURES ===")
    exit(failures == 0 ? 0 : 1)
}

// MARK: - Cross-OS parity fixture (design/windows-port.md W18-②)

/// `--dump-parity <seed>`: run a fixed set of seeded battles and print one
/// normalized line per event. CI runs this on macOS and Windows with the same
/// seed and diffs the outputs — the engine is shared code, so any divergence
/// (Foundation numerics, RNG, dictionary ordering) fails the build. Output is
/// locale-independent by construction: dex numbers, enum case names and
/// fixed-format floats only. Touches no save state.
func runParityDumpIfRequested() {
    guard let i = CommandLine.arguments.firstIndex(of: "--dump-parity"),
          CommandLine.arguments.count > i + 1,
          let seed = UInt64(CommandLine.arguments[i + 1]) else { return }

    // (player dex, level) vs (wild dex, level), plus the follower's ball
    // stock — statused kinds, Transform, Sketch, captures and level spreads.
    let matchups: [(p: Int, pl: Int, w: Int, wl: Int, balls: [GameItem])] = [
        (1, 5, 16, 4, []),
        (4, 8, 19, 7, []),
        (7, 10, 10, 5, []),
        (25, 20, 16, 18, []),     // paralysis kit
        (96, 22, 25, 20, []),     // hypnosis
        (37, 18, 152, 16, []),    // burn
        (132, 25, 16, 20, []),    // Transform
        (235, 12, 19, 10, []),    // Smeargle -> Struggle
        (2, 20, 5, 20, []),
        (3, 40, 6, 40, []),
        (9, 45, 34, 42, []),
        (150, 70, 149, 65, []),
        (94, 35, 65, 33, []),
        (130, 30, 59, 28, []),
        (143, 40, 68, 38, []),
        (23, 14, 43, 12, []),     // poison
        (124, 28, 126, 26, []),   // ice + infatuation
        (120, 15, 54, 14, []),
        (25, 30, 16, 5, [.pokeBall, .pokeBall, .pokeBall, .greatBall]),   // capture
        (6, 50, 147, 20, [.greatBall, .greatBall]),                       // capture
    ]

    guard GameData.species.count > 0 else {
        print("PARITY ERROR: game data missing")
        exit(2)
    }
    print("PARITY v1 seed=\(seed) species=\(GameData.species.count) moves=\(GameData.moves.count)")

    for (n, m) in matchups.enumerated() {
        // Reseed per battle so one battle's roll count can't shift the rest.
        BattleRNG.reseed(seed &+ UInt64(n))
        guard let p = Battler(wildDex: m.p, level: m.pl),
              let w = Battler(wildDex: m.w, level: m.wl) else {
            print("B\(n)|SKIP p\(m.p)@\(m.pl) w\(m.w)@\(m.wl)")
            continue
        }
        print("B\(n)|p\(m.p)@\(m.pl)|w\(m.w)@\(m.wl)|balls=\(m.balls.map { String($0.rawValue) }.joined(separator: ","))")
        let r = BattleEngine.run(player: p, wild: w, balls: m.balls)
        for e in r.events {
            let eff = String(format: "%.4f", e.effectiveness)
            print("E|t\(e.turn)|\(e.kind)|a\(e.actorIsPlayer ? 1 : 0)|m\(e.moveId)|d\(e.damage)|x\(eff)"
                + "|tg\(e.targetIsPlayer ? 1 : 0)|hp\(e.targetHP)/\(e.targetMaxHP)|f\(e.fainted ? 1 : 0)"
                + "|s\(e.statusApplied ?? "-")|c\(e.crit ? 1 : 0)|sh\(e.shakes)|ct\(e.caught ? 1 : 0)|b\(e.ballId)")
        }
        print("R|won\(r.playerWon ? 1 : 0)|exp\(r.expGained)|cap\(r.captured ? 1 : 0)"
            + "|pf\(r.playerFled ? 1 : 0)|wf\(r.wildFled ? 1 : 0)|wk\(r.wildFainted ? 1 : 0)"
            + "|hp\(r.playerEndHP)/\(r.playerMaxHP)|s\(r.playerEndStatus ?? "-")"
            + "|balls\(r.ballsUsed.map { String($0.rawValue) }.joined(separator: ","))")
    }
    print("PARITY END")
    exit(0)
}
