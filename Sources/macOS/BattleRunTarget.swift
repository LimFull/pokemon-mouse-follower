import AppKit

/// Coordinates are in macOS screen points, while CGImage rows start at the top.
/// Only sample a pixel if the pointer is within the rendered sprite's frame.
struct BattleHitSprite {
    let image: CGImage
    let frame: CGRect

    func contains(_ p: CGPoint) -> Bool {
        guard frame.contains(p), frame.width > 0, frame.height > 0 else { return false }
        let width = image.width, height = image.height
        let x = min(width - 1, Int((p.x - frame.minX) * CGFloat(width) / frame.width))
        let y = min(height - 1, Int((p.y - frame.minY) * CGFloat(height) / frame.height))
        // Read the tiny RGBA pixel directly from the image made by PlatformImageIO.
        guard image.bitsPerPixel == 32, image.bitsPerComponent == 8,
              image.alphaInfo == .premultipliedLast,
              let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return false }
        let offset = (height - 1 - y) * image.bytesPerRow + x * 4 + 3
        return offset < CFDataGetLength(data) && bytes[offset] >= 12
    }
}

/// Keep the screen-sized overlays click-through. Only the partner gets a local,
/// non-activating mouse target while Run is available. No global mouse monitor.
final class BattleRunTarget: NSView {
    private var panel: NSPanel?
    private var partner: BattleHitSprite?
    private var wild: BattleHitSprite?
    private var gesture = PartnerDoubleClick()
    var onRun: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func hide() {
        if panel?.isVisible == true { panel?.orderOut(nil) }
        gesture = PartnerDoubleClick()
        partner = nil
        wild = nil
    }

    private func hitsPartner(_ point: CGPoint) -> Bool {
        partner?.contains(point) == true && wild?.contains(point) != true
    }

    func track(partner: BattleHitSprite, wild: BattleHitSprite?, pointer: CGPoint) {
        let changed = self.partner?.image !== partner.image || self.partner?.frame != partner.frame
        self.partner = partner
        self.wild = wild
        let hit = hitsPartner(pointer)
        if changed { needsDisplay = true }
        if !hit {
            if panel?.isVisible == true { panel?.orderOut(nil) }
            return
        }
        if panel == nil {
            let p = NSPanel(contentRect: partner.frame.integral,
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)) + 1)
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.hasShadow = false
            p.animationBehavior = .none
            p.contentView = self
            panel = p
        }
        guard let panel else { return }
        let target = partner.frame.integral
        if panel.frame != target { panel.setFrame(target, display: false) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    // A fully clear AppKit window may not receive clicks. Paint only the
    // sprite's silhouette, at very low opacity, leaving the padding clear.
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        guard let partner else { return }
        ctx.interpolationQuality = .none
        ctx.setAlpha(0.01)
        ctx.draw(partner.image, in: partner.frame.offsetBy(dx: -partner.frame.integral.minX,
                                                        dy: -partner.frame.integral.minY))
    }

    override func mouseDown(with event: NSEvent) {
        guard let panel else { return }
        let point = panel.convertPoint(toScreen: event.locationInWindow)
        let hit = hitsPartner(point) && !event.modifierFlags.contains(.control)
        if gesture.accept(hit: hit, count: event.clickCount) { onRun?() }
    }
}

/// AppKit supplies the system double-click timing and movement threshold.
/// Require the first press to have landed on this partner as well.
struct PartnerDoubleClick {
    private var firstHit = false

    mutating func accept(hit: Bool, count: Int) -> Bool {
        defer { firstHit = hit && count == 1 }
        return firstHit && hit && count == 2
    }
}
