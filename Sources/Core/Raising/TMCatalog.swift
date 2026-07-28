// Raising mode — Gen 4 Technical Machines (user feature). Static data loaded
// from gamedata/tm.json (rom-extract/fetch_tm.py, PokeAPI Gen 4 version
// groups): TM number -> move, plus each species' machine-learnset. A TM in
// the bag teaches its move to a compatible party member and is consumed on a
// successful learn (Gen 4 rule: single use).

import Foundation

struct TechnicalMachine {
    let number: Int          // 1...92 (Gen 4 numbering)
    let moveId: Int          // EoS move id (GameData.moves key)

    /// "TM26" — the mainline label, kept locale-independent.
    var label: String { String(format: "TM%02d", number) }
    var move: MoveData? { GameData.moves[moveId] }
    var displayName: String { move?.displayName ?? "Move \(moveId)" }
}

enum TMCatalog {
    /// TM number -> machine, from tm.json (empty if the file is missing).
    static let byNumber: [Int: TechnicalMachine] = file.map { f in
        var out: [Int: TechnicalMachine] = [:]
        for (n, moveId) in f.tms {
            guard let num = Int(n), GameData.moves[moveId] != nil else { continue }
            out[num] = TechnicalMachine(number: num, moveId: moveId)
        }
        return out
    } ?? [:]

    /// dex -> TM numbers the species can learn (Gen 4 machine learnset).
    static let learnsets: [Int: Set<Int>] = file.map { f in
        var out: [Int: Set<Int>] = [:]
        for (dex, nums) in f.learnsets {
            guard let d = Int(dex) else { continue }
            out[d] = Set(nums)
        }
        return out
    } ?? [:]

    static var all: [TechnicalMachine] { byNumber.values.sorted { $0.number < $1.number } }

    static func canLearn(dex: Int, tm number: Int) -> Bool {
        learnsets[dex]?.contains(number) ?? false
    }

    /// A random TM (uniform over the catalog) — what a picked-up TM item
    /// turns into. Nil only if tm.json failed to load.
    static func randomNumber() -> Int? { byNumber.keys.randomElement() }

    // MARK: private

    private struct TMFile: Codable {
        let tms: [String: Int]
        let learnsets: [String: [Int]]
    }

    private static let file: TMFile? = {
        guard let u = Resources.url("tm", ext: "json", subdir: "gamedata"),
              let data = try? Data(contentsOf: u),
              let f = try? JSONDecoder().decode(TMFile.self, from: data)
        else {
            NSLog("[TMCatalog] failed to load tm.json")
            return nil
        }
        return f
    }()
}
