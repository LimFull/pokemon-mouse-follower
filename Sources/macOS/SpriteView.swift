// Per-screen overlay view: draws the follower, wild battles, items and
// combat chrome (HP bars, tags, effects) at global positions.

import Cocoa
import QuartzCore

// MARK: - Sprite View (one per screen)
// Draws the shared character's current frame at its global position, offset by
// this screen's origin. The window (sized to one screen) clips it, so a sprite
// straddling two displays shows partially in each — seamless across monitors.
final class SpriteView: NSView {
    private let shadowLayer = CAGradientLayer()
    private let spriteLayer = CALayer()
    // Battle scene: wild sprite + an HP bar (track+fill) over each combatant,
    // plus a move-effect sprite over the hit target (D22).
    private let wildLayer = CALayer()
    private var renderedPartner: CGImage?

    // Use the actual layer rectangles, including dodge, attack pose and scale.
    var partnerHitSprite: BattleHitSprite? {
        guard !spriteLayer.isHidden, spriteLayer.opacity > 0, let image = renderedPartner else { return nil }
        return BattleHitSprite(image: image, frame: spriteLayer.frame.offsetBy(dx: screenOrigin.x, dy: screenOrigin.y))
    }

    func wildHitSprite(_ scene: BattleScene) -> BattleHitSprite? {
        guard !wildLayer.isHidden, wildLayer.opacity > 0 else { return nil }
        return BattleHitSprite(image: scene.wildFrame, frame: wildLayer.frame.offsetBy(dx: screenOrigin.x, dy: screenOrigin.y))
    }
    private let effectLayer = CALayer()
    private let itemLayer = CALayer()
    private let pHPTrack = CALayer(); private let pHPFill = CALayer()
    private let wHPTrack = CALayer(); private let wHPFill = CALayer()
    // Post-win EXP gauge: a thinner blue bar under the follower's HP bar.
    private let pExpTrack = CALayer(); private let pExpFill = CALayer()
    private let levelLabel = CATextLayer()   // "Lv.n" above the wild's head
    private let itemLabel = CATextLayer()    // TM pickup pill ("TM09 잠자기")
    private let floatLabel = CATextLayer()   // floating combat tag (Miss / effectiveness)
    private let damageLabel = CATextLayer()  // floating damage number (-23; settings-gated)
    private let screenFlashLayer = CALayer() // full-screen veil (Psychic-class moves)
    // Evolution burst: radial white glow over the follower (design D8/#9).
    private let glowLayer = CAGradientLayer()
    // PMD-style battle log: a dark rounded box + up to 4 stacked text lines.
    private let logBox = CALayer()
    private var logLabels: [CATextLayer] = []
    private var logWidthCache: [String: CGFloat] = [:]   // measured line widths
    var screenOrigin: CGPoint = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        // Ground ellipse: a solid, uniform-opacity core (matching the source's
        // flat shadow) with just the outer edge softened so it doesn't look cut out.
        shadowLayer.type = .radial
        shadowLayer.colors = [CGColor(gray: 0, alpha: 0.30),
                              CGColor(gray: 0, alpha: 0.30),
                              CGColor(gray: 0, alpha: 0)]
        shadowLayer.locations = [0.0, 0.7, 1.0]
        shadowLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        shadowLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer?.addSublayer(shadowLayer)   // behind the sprite

        spriteLayer.magnificationFilter = .nearest
        spriteLayer.contentsGravity = .resize
        layer?.addSublayer(spriteLayer)

        wildLayer.magnificationFilter = .nearest
        wildLayer.contentsGravity = .resize
        wildLayer.isHidden = true
        layer?.addSublayer(wildLayer)
        for (t, f) in [(pHPTrack, pHPFill), (wHPTrack, wHPFill)] {
            t.backgroundColor = CGColor(gray: 0.1, alpha: 0.55); t.cornerRadius = 2.5; t.isHidden = true
            f.cornerRadius = 2.5; f.isHidden = true
            layer?.addSublayer(t); layer?.addSublayer(f)
        }
        pExpTrack.backgroundColor = CGColor(gray: 0.1, alpha: 0.55)
        pExpTrack.cornerRadius = 1.5; pExpTrack.isHidden = true
        pExpFill.cornerRadius = 1.5; pExpFill.isHidden = true
        pExpFill.backgroundColor = NSColor.systemBlue.cgColor   // mainline EXP blue
        layer?.addSublayer(pExpTrack); layer?.addSublayer(pExpFill)

        itemLayer.magnificationFilter = .nearest
        itemLayer.contentsGravity = .resize
        itemLayer.isHidden = true
        layer?.addSublayer(itemLayer)

        levelLabel.alignmentMode = .center
        levelLabel.cornerRadius = 5
        levelLabel.backgroundColor = CGColor(gray: 0.08, alpha: 0.62)
        levelLabel.foregroundColor = CGColor(gray: 1, alpha: 0.95)
        levelLabel.isHidden = true
        layer?.addSublayer(levelLabel)

        itemLabel.alignmentMode = .center
        itemLabel.cornerRadius = 5
        itemLabel.backgroundColor = CGColor(gray: 0.08, alpha: 0.62)   // levelLabel pill style
        itemLabel.foregroundColor = CGColor(gray: 1, alpha: 0.95)
        itemLabel.isHidden = true
        layer?.addSublayer(itemLabel)

        logBox.cornerRadius = 6
        logBox.backgroundColor = CGColor(gray: 0.08, alpha: 0.62)   // levelLabel pill style
        logBox.anchorPoint = CGPoint(x: 0.5, y: 1)                  // positioned by top-center
        logBox.isHidden = true
        layer?.addSublayer(logBox)
        for _ in 0..<4 {
            let l = CATextLayer()
            l.alignmentMode = .left
            l.truncationMode = .end
            l.foregroundColor = CGColor(gray: 1, alpha: 0.95)
            logBox.addSublayer(l)
            logLabels.append(l)
        }

        screenFlashLayer.isHidden = true
        layer?.addSublayer(screenFlashLayer)

        floatLabel.alignmentMode = .center
        floatLabel.shadowColor = NSColor.black.cgColor
        floatLabel.shadowOpacity = 0.9
        floatLabel.shadowRadius = 1.5
        floatLabel.shadowOffset = CGSize(width: 0, height: -1)
        floatLabel.isHidden = true
        layer?.addSublayer(floatLabel)
        damageLabel.alignmentMode = .center
        damageLabel.shadowColor = NSColor.black.cgColor
        damageLabel.shadowOpacity = 0.9
        damageLabel.shadowRadius = 1.5
        damageLabel.shadowOffset = CGSize(width: 0, height: -1)
        damageLabel.isHidden = true
        layer?.addSublayer(damageLabel)

        glowLayer.type = .radial
        glowLayer.colors = [CGColor(gray: 1, alpha: 0.95),
                            CGColor(gray: 1, alpha: 0.55),
                            CGColor(gray: 1, alpha: 0)]
        glowLayer.locations = [0.0, 0.55, 1.0]
        glowLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        glowLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        glowLayer.isHidden = true
        layer?.addSublayer(glowLayer)

        effectLayer.magnificationFilter = .nearest
        effectLayer.contentsGravity = .resize
        effectLayer.isHidden = true
        layer?.addSublayer(effectLayer)   // above everything: the move effect
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Draw the wild encounter / battle overlay (nil hides it). Also applies the
    /// hit-flash to the player sprite drawn by `render`.
    func renderBattle(_ scene: BattleScene?) {
        guard let scene else {
            wildLayer.isHidden = true
            effectLayer.isHidden = true
            levelLabel.isHidden = true
            floatLabel.isHidden = true
            damageLabel.isHidden = true
            screenFlashLayer.isHidden = true
            [pHPTrack, pHPFill, wHPTrack, wHPFill,
             pExpTrack, pExpFill].forEach { $0.isHidden = true }
            logBox.isHidden = true
            logWidthCache.removeAll()
            spriteLayer.opacity = 1
            battleBodyScale = 1
            return
        }
        let s = AppSettings.shared.scale
        battleBodyScale = scene.playerSpriteScale   // Minimize/Growth (render() applies it)
        let wx = scene.wildPos.x - screenOrigin.x, wy = scene.wildPos.y - screenOrigin.y
        let px = scene.playerPos.x - screenOrigin.x, py = scene.playerPos.y - screenOrigin.y
        CATransaction.begin(); CATransaction.setDisableActions(true)

        wildLayer.isHidden = scene.wildVanished   // hiding mid-Dig/Fly
        let ws = s * scene.wildSpriteScale   // Minimize/Growth body scale
        wildLayer.bounds = CGRect(x: 0, y: 0, width: CGFloat(scene.wildFrame.width) * ws,
                                  height: CGFloat(scene.wildFrame.height) * ws)
        wildLayer.contents = scene.wildFrame
        wildLayer.position = CGPoint(x: wx, y: wy)
        wildLayer.opacity = scene.flashWild ? 0.25 : Float(scene.wildAlpha)
        spriteLayer.opacity = scene.flashPlayer ? 0.25 : Float(scene.playerAlpha)

        if scene.showBars {
            let top = 20 * s
            layoutHP(pHPTrack, pHPFill, center: CGPoint(x: px, y: py + top), frac: scene.playerHP)
            layoutHP(wHPTrack, wHPFill, center: CGPoint(x: wx, y: wy + top), frac: scene.wildHP)
        } else {
            [pHPTrack, pHPFill, wHPTrack, wHPFill].forEach { $0.isHidden = true }
        }
        if scene.showBars, let xp = scene.playerExpFrac {
            // Under the HP bar (fixed chrome sizes, like layoutHP's 46x5).
            layoutExp(center: CGPoint(x: px, y: py + 20 * s - 6), frac: xp)
        } else {
            [pExpTrack, pExpFill].forEach { $0.isHidden = true }
        }

        if let fx = scene.effectFrame {
            effectLayer.isHidden = false
            effectLayer.bounds = CGRect(x: 0, y: 0, width: CGFloat(fx.width) * s,
                                        height: CGFloat(fx.height) * s)
            effectLayer.contents = fx
            effectLayer.position = CGPoint(x: scene.effectPos.x - screenOrigin.x,
                                           y: scene.effectPos.y - screenOrigin.y)
        } else {
            effectLayer.isHidden = true
        }

        let bs = window?.backingScaleFactor ?? 2
        // Name + level tag above the wild's head (#1) — above the HP bar in battle.
        if let lv = scene.wildLevel {
            let fs = min(16, max(9, 6 * s))
            let font = NSFont.rounded(fs, .bold)
            let tag = scene.wildName.map { "\($0) Lv.\(lv)" } ?? "Lv.\(lv)"
            levelLabel.isHidden = false
            levelLabel.contentsScale = bs
            levelLabel.font = font
            levelLabel.fontSize = fs
            levelLabel.string = tag
            // Measured width — the count heuristic underestimates CJK names.
            let w = (tag as NSString).size(withAttributes: [.font: font]).width + 10
            levelLabel.bounds = CGRect(x: 0, y: 0, width: w, height: fs + 6)
            levelLabel.position = CGPoint(x: wx, y: wy + (scene.showBars ? 30 : 22) * s)
            levelLabel.opacity = Float(scene.wildAlpha)
        } else {
            levelLabel.isHidden = true
        }

        // Full-screen veil for Psychic-class moves (type-colored, brief).
        if scene.screenFlash > 0 {
            screenFlashLayer.isHidden = false
            screenFlashLayer.frame = bounds
            screenFlashLayer.backgroundColor = scene.screenColor.cgColor
            screenFlashLayer.opacity = Float(scene.screenFlash * 0.22)
        } else {
            screenFlashLayer.isHidden = true
        }

        // Floating combat tag over the defender: Miss / Super Effective! / ...
        if let text = scene.floatText {
            let fs = min(18, max(10, 7 * s))
            floatLabel.isHidden = false
            floatLabel.contentsScale = bs
            floatLabel.font = NSFont.rounded(fs, .heavy)
            floatLabel.fontSize = fs
            floatLabel.string = text
            floatLabel.foregroundColor = scene.floatColor.cgColor
            floatLabel.bounds = CGRect(x: 0, y: 0,
                                       width: CGFloat(text.count) * fs * 0.62 + 12,
                                       height: fs + 4)
            floatLabel.position = CGPoint(x: scene.floatPos.x - screenOrigin.x,
                                          y: scene.floatPos.y - screenOrigin.y)
            floatLabel.opacity = Float(scene.floatAlpha)
        } else {
            floatLabel.isHidden = true
        }

        // Floating damage number over the hit side (settings-gated upstream).
        if let text = scene.damageText {
            let fs = min(20, max(11, 8 * s))
            damageLabel.isHidden = false
            damageLabel.contentsScale = bs
            damageLabel.font = NSFont.rounded(fs, .heavy)
            damageLabel.fontSize = fs
            damageLabel.string = text
            damageLabel.foregroundColor = scene.damageColor.cgColor
            damageLabel.bounds = CGRect(x: 0, y: 0,
                                        width: CGFloat(text.count) * fs * 0.62 + 12,
                                        height: fs + 4)
            damageLabel.position = CGPoint(x: scene.damagePos.x - screenOrigin.x,
                                           y: scene.damagePos.y - screenOrigin.y)
            damageLabel.opacity = Float(scene.damageAlpha)
        } else {
            damageLabel.isHidden = true
        }

        layoutLog(scene, s: s, backingScale: bs)
        CATransaction.commit()
    }

    /// PMD-style battle log: up to 4 lines in a dark rounded box anchored by
    /// its top-center at scene.logAnchor (global coords). Oldest line on top,
    /// new lines enter at the bottom; each carries its own fade alpha.
    private func layoutLog(_ scene: BattleScene, s: CGFloat, backingScale: CGFloat) {
        let lines = scene.logLines.filter { $0.1 > 0 }
        guard !lines.isEmpty else { logBox.isHidden = true; return }
        let fs = min(14, max(9, 5 * s))
        let font = NSFont.rounded(fs, .semibold)
        let lineH = fs + 4
        // Measured widths — the count*0.62 heuristic underestimates CJK badly.
        // A line repeats across hundreds of frames, so cache per text+size.
        var maxW: CGFloat = 0
        for (text, _) in lines {
            let key = "\(Int(fs * 10))|\(text)"
            let w = logWidthCache[key]
                ?? (text as NSString).size(withAttributes: [.font: font]).width
            logWidthCache[key] = w
            maxW = max(maxW, w)
        }
        if logWidthCache.count > 256 { logWidthCache.removeAll() }   // bound the cache
        let boxW = min(340, maxW + 16)
        let boxH = CGFloat(lines.count) * lineH + 10
        logBox.isHidden = false
        logBox.bounds = CGRect(x: 0, y: 0, width: boxW, height: boxH)
        logBox.position = CGPoint(x: scene.logAnchor.x - screenOrigin.x,
                                  y: scene.logAnchor.y - screenOrigin.y)
        for (i, label) in logLabels.enumerated() {
            guard i < lines.count else { label.isHidden = true; continue }
            let (text, alpha) = lines[i]
            label.isHidden = false
            label.contentsScale = backingScale
            label.font = font
            label.fontSize = fs
            label.string = text
            label.opacity = Float(alpha)
            // Oldest (i=0) on top; layer coords are y-up, so top = larger y.
            label.frame = CGRect(x: 8, y: boxH - 5 - CGFloat(i + 1) * lineH,
                                 width: boxW - 16, height: lineH)
        }
    }

    /// The post-win EXP bar: thinner than the HP bar, always blue, same
    /// left-anchored fill behavior.
    private func layoutExp(center: CGPoint, frac: Double) {
        let w: CGFloat = 46, h: CGFloat = 3
        pExpTrack.isHidden = false
        pExpTrack.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        pExpTrack.position = center
        guard frac > 0 else { pExpFill.isHidden = true; return }
        pExpFill.isHidden = false
        let fw = max(1, w * CGFloat(min(1, frac)))
        pExpFill.bounds = CGRect(x: 0, y: 0, width: fw, height: h)
        pExpFill.position = CGPoint(x: center.x - (w - fw) / 2, y: center.y)
    }

    private func layoutHP(_ track: CALayer, _ fill: CALayer, center: CGPoint, frac: Double) {
        let w: CGFloat = 46, h: CGFloat = 5
        track.isHidden = false
        track.bounds = CGRect(x: 0, y: 0, width: w, height: h); track.position = center
        guard frac > 0 else { fill.isHidden = true; return }   // empty at 0 HP
        fill.isHidden = false
        let fw = max(1, w * CGFloat(min(1, frac)))
        fill.bounds = CGRect(x: 0, y: 0, width: fw, height: h)
        fill.position = CGPoint(x: center.x - (w - fw) / 2, y: center.y)   // left-anchored
        fill.backgroundColor = (frac > 0.5 ? NSColor.systemGreen
                                : frac > 0.2 ? NSColor.systemYellow : NSColor.systemRed).cgColor
    }

    /// Draw the spawned item (nil hides it). Pixel-art icon, scale-following.
    func renderItem(_ scene: ItemScene?) {
        guard let scene else { itemLayer.isHidden = true; itemLabel.isHidden = true; return }
        let s = AppSettings.shared.scale
        CATransaction.begin(); CATransaction.setDisableActions(true)
        itemLayer.isHidden = false
        itemLayer.contents = scene.frame
        itemLayer.bounds = CGRect(x: 0, y: 0, width: CGFloat(scene.frame.width) * s,
                                  height: CGFloat(scene.frame.height) * s)
        itemLayer.position = CGPoint(x: scene.pos.x - screenOrigin.x,
                                     y: scene.pos.y - screenOrigin.y)
        itemLayer.opacity = Float(scene.alpha)

        // TM pickup announcement above the icon ("TM09 잠자기") — the
        // levelLabel pill style, riding the float then holding after the
        // icon has faded.
        if let text = scene.label, scene.labelAlpha > 0.01 {
            let fs = min(16, max(9, 6 * s))
            let font = NSFont.rounded(fs, .bold)
            itemLabel.isHidden = false
            itemLabel.contentsScale = window?.backingScaleFactor ?? 2
            itemLabel.font = font
            itemLabel.fontSize = fs
            itemLabel.string = text
            // Measured width — the count heuristic underestimates CJK names.
            let w = (text as NSString).size(withAttributes: [.font: font]).width + 10
            itemLabel.bounds = CGRect(x: 0, y: 0, width: w, height: fs + 6)
            itemLabel.position = CGPoint(x: scene.pos.x - screenOrigin.x,
                                         y: scene.pos.y - screenOrigin.y + 18 * s)
            itemLabel.opacity = Float(scene.labelAlpha)
        } else {
            itemLabel.isHidden = true
        }
        CATransaction.commit()
    }

    /// Minimize/Growth body scale from the battle scene — multiplies the
    /// follower sprite (and its shadow) drawn by render().
    private var battleBodyScale: CGFloat = 1

    func render(_ frame: CGImage?, globalPos: CGPoint, shadow: ShadowAnchor,
                rotation: CGFloat = 0, glow: CGFloat = 0) {
        renderedPartner = frame
        guard let frame else {
            spriteLayer.isHidden = true; shadowLayer.isHidden = true; glowLayer.isHidden = true
            return
        }
        let s = AppSettings.shared.scale * battleBodyScale
        let x = globalPos.x - screenOrigin.x
        let y = globalPos.y - screenOrigin.y
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // Shadow: an ellipse at the sprite's ground contact. Both the position
        // (offset from tile center, y-up) and the footprint size come from the
        // character's -Shadow marker sheet, so each pokemon/animation gets the
        // exact anchor and size the source art specifies.
        if AppSettings.shared.showShadow {
            shadowLayer.isHidden = false
            shadowLayer.bounds = CGRect(x: 0, y: 0,
                                        width: max(shadow.size.width * s, 1),
                                        height: max(shadow.size.height * s, 1))
            shadowLayer.position = CGPoint(x: x + shadow.offset.x * s,
                                           y: y + shadow.offset.y * s)
        } else {
            shadowLayer.isHidden = true
        }

        spriteLayer.isHidden = false
        spriteLayer.bounds = CGRect(x: 0, y: 0,
                                    width: CGFloat(frame.width) * s,
                                    height: CGFloat(frame.height) * s)
        spriteLayer.contents = frame
        spriteLayer.position = CGPoint(x: x, y: y)
        spriteLayer.transform = rotation == 0 ? CATransform3DIdentity
                                              : CATransform3DMakeRotation(rotation, 0, 0, 1)

        // Evolution burst: a white radial glow swelling over the sprite.
        if glow > 0 {
            let d = max(CGFloat(frame.width), CGFloat(frame.height)) * s * (1.1 + 0.5 * glow)
            glowLayer.isHidden = false
            glowLayer.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            glowLayer.position = CGPoint(x: x, y: y)
            glowLayer.opacity = Float(glow)
        } else {
            glowLayer.isHidden = true
        }
        CATransaction.commit()
    }
}
