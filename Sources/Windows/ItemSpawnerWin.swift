// Field-item spawner, Windows edition (Phase 5b) — a line-for-line mirror of
// the macOS ItemSpawner in Sources/macOS/RaisingMode/Items.swift, kept as a
// platform copy so the macOS file stays untouched (its ItemScene/NSScreen
// types would otherwise collide). Behavior must match: one item at a time at
// a random screen spot (D12), long random cooldown, despawn when ignored,
// pickup by walking over it, float-and-fade pickup animation.

import Foundation

/// What the overlay should draw for the current item frame (nil = nothing).
struct ItemSceneWin {
    let frame: PMFImage
    let pos: CGPoint
    let alpha: Double
    // Pickup announcement pill above the icon ("TM09 잠자기", user request);
    // outlives the icon fade so the text is actually readable.
    var label: String? = nil
    var labelAlpha: Double = 0
}

final class ItemSpawnerWin {
    private let fast = ProcessInfo.processInfo.environment["PMF_FAST_BATTLE"] != nil
    private var cooldown = 0
    private var despawnTicks = 0
    private var current: GameItem?
    private var pos = CGPoint.zero
    private var pickupTicks = 0          // >0: float-and-fade pickup animation
    private var pickupTotal = 40         // TM pickups run longer for the label
    private var pickupLabel: String?     // "TM09 잠자기" while announcing a TM

    init() { cooldown = nextCooldown() }

    func update(followerPos: CGPoint, canPickup: Bool) -> ItemSceneWin? {
        if pickupTicks > 0 {
            pickupTicks -= 1
            if pickupTicks == 0 { current = nil; pickupLabel = nil; cooldown = nextCooldown() }
            guard let item = current, let icon = platformItemIcon(item) else { return nil }
            // Icon float-and-fade always runs over the first 40 ticks; the TM
            // label then holds in place and fades out over the last 30.
            let t = min(1.0, Double(pickupTotal - pickupTicks) / 40.0)
            return ItemSceneWin(frame: icon,
                                pos: CGPoint(x: pos.x, y: pos.y + CGFloat(t) * 22),
                                alpha: 1.0 - t,
                                label: pickupLabel,
                                labelAlpha: min(1.0, Double(pickupTicks) / 30.0))
        }
        guard AppSettings.shared.raisingMode, AppSettings.shared.itemSpawnsEnabled,
              RaisingState.shared.hasActiveGame else {
            current = nil
            return nil
        }
        if current == nil {
            cooldown -= 1
            if cooldown <= 0 { spawn() }
            return nil
        }
        despawnTicks -= 1
        if despawnTicks <= 0 { current = nil; cooldown = nextCooldown(); return nil }
        guard let item = current, let icon = platformItemIcon(item) else { return nil }
        let scale = AppSettings.shared.scale
        if canPickup, hypot(followerPos.x - pos.x, followerPos.y - pos.y) < 30 * scale {
            // A TM pickup announces what was inside ("TM09 잠자기", user
            // request) — battle-log style text, held long enough to read.
            let rolled = RaisingState.shared.addItem(item)
            let names = rolled.compactMap { TMCatalog.byNumber[$0] }
                .map { "\($0.label) \($0.displayName)" }
            pickupLabel = names.isEmpty ? nil : names.joined(separator: " / ")
            pickupTotal = pickupLabel == nil ? 40 : 160
            pickupTicks = pickupTotal
        }
        return ItemSceneWin(frame: icon, pos: pos, alpha: 1.0)
    }


    private func spawn() {
        current = GameItem.randomSpawn()
        // On an actual monitor — the union's gaps sit off-screen (macOS mirror).
        pos = randomOnScreenPoint(margin: 60)
        despawnTicks = (fast ? 60 : 10 * 60) * 60      // 1 min (fast) / 10 min
    }

    /// Debug: drop `item` (nil = weighted random) a short walk away from the
    /// follower, clamped on screen (macOS forceSpawn mirror).
    func forceSpawn(_ item: GameItem? = nil, near follower: CGPoint) {
        pickupTicks = 0
        pickupLabel = nil
        current = item ?? GameItem.randomSpawn()
        let angle = CGFloat.random(in: 0 ..< 2 * .pi)
        let d = 220 * AppSettings.shared.scale
        pos = clampToScreen(CGPoint(x: follower.x + cos(angle) * d,
                                    y: follower.y + sin(angle) * d), margin: 60)
        despawnTicks = (fast ? 60 : 10 * 60) * 60
    }

    private func nextCooldown() -> Int {
        fast ? 8 * 60 : Int.random(in: (10 * 60)...(20 * 60)) * 60   // 8s / 10–20 min
    }
}
