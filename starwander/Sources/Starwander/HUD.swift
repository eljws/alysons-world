import SpriteKit
import AppKit

final class HUD {
    let scene = SKScene(size: CGSize(width: 1280, height: 800))
    let info = SKLabelNode()
    let inv = SKLabelNode()
    let hint = SKLabelNode()
    let prompt = SKLabelNode()
    let stats = SKLabelNode()
    let perf = SKLabelNode()
    let city = SKLabelNode()
    let perfBG = SKSpriteNode(color: NSColor(white: 0, alpha: 0.45), size: CGSize(width: 10, height: 36))
    let world = SKLabelNode()
    let cross = SKShapeNode(circleOfRadius: 3)
    let card = SKNode()
    let cardBG: SKShapeNode
    let cardTitle = SKLabelNode()
    let cardBody = SKLabelNode()
    let white = SKSpriteNode(color: .white, size: CGSize(width: 10, height: 10))
    let title = SKNode()
    let titleBG = SKSpriteNode(color: NSColor(white: 0, alpha: 0.55), size: CGSize(width: 10, height: 10))
    let titleText = SKLabelNode()
    let titleSub = SKLabelNode()
    let titleHelp = SKLabelNode()
    let jetBG = SKShapeNode(rectOf: CGSize(width: 120, height: 8), cornerRadius: 4)
    let jetBar = SKSpriteNode(color: NSColor(srgbRed: 0.4, green: 0.9, blue: 1, alpha: 0.9), size: CGSize(width: 118, height: 6))
    var markers: [SKLabelNode] = []
    var markerUsed = 0
    var cardTimer: Float = 0
    var lastSize = CGSize.zero

    init() {
        scene.scaleMode = .resizeFill
        scene.backgroundColor = .clear
        cardBG = SKShapeNode(rectOf: CGSize(width: 560, height: 150), cornerRadius: 18)
        for l in [info, inv, hint, prompt, stats, cardTitle, cardBody, titleText, titleSub, titleHelp] {
            l.fontName = "AvenirNext-DemiBold"
            l.fontColor = .white
            l.numberOfLines = 0
        }
        info.fontSize = 17; info.horizontalAlignmentMode = .left; info.verticalAlignmentMode = .top
        inv.fontSize = 17; inv.horizontalAlignmentMode = .right; inv.verticalAlignmentMode = .top
        hint.fontSize = 13; hint.fontColor = NSColor(white: 1, alpha: 0.75); hint.verticalAlignmentMode = .bottom
        prompt.fontSize = 22; prompt.fontName = "AvenirNext-Bold"; prompt.verticalAlignmentMode = .center
        prompt.fontColor = NSColor(srgbRed: 1, green: 0.95, blue: 0.6, alpha: 1)
        stats.fontSize = 16; stats.verticalAlignmentMode = .bottom
        cross.strokeColor = NSColor(white: 1, alpha: 0.85); cross.lineWidth = 1.5; cross.fillColor = .clear
        for l in [perf, world] {
            l.fontName = "Menlo-Bold"; l.fontSize = 12; l.horizontalAlignmentMode = .left; l.verticalAlignmentMode = .bottom
            l.fontColor = NSColor(srgbRed: 0.7, green: 1, blue: 0.75, alpha: 0.9)
        }
        world.fontColor = NSColor(srgbRed: 0.75, green: 0.88, blue: 1, alpha: 0.9)
        perfBG.anchorPoint = .zero
        city.fontName = "AvenirNext-DemiBold"; city.fontSize = 15; city.numberOfLines = 0
        city.horizontalAlignmentMode = .left; city.verticalAlignmentMode = .top; city.fontColor = .white
        city.isHidden = true
        for n in [perfBG, info, inv, hint, prompt, stats, cross, perf, world, city] as [SKNode] { scene.addChild(n) }

        cardBG.fillColor = NSColor(srgbRed: 0.05, green: 0.08, blue: 0.16, alpha: 0.85)
        cardBG.strokeColor = NSColor(srgbRed: 0.4, green: 0.85, blue: 1, alpha: 0.9)
        cardBG.lineWidth = 2
        cardTitle.fontSize = 26; cardTitle.fontName = "AvenirNext-Heavy"; cardTitle.verticalAlignmentMode = .center
        cardTitle.fontColor = NSColor(srgbRed: 0.55, green: 0.92, blue: 1, alpha: 1)
        cardBody.fontSize = 16; cardBody.verticalAlignmentMode = .top
        card.addChild(cardBG); card.addChild(cardTitle); card.addChild(cardBody)
        card.alpha = 0
        scene.addChild(card)

        jetBG.strokeColor = NSColor(white: 1, alpha: 0.5); jetBG.fillColor = NSColor(white: 0, alpha: 0.3)
        scene.addChild(jetBG); scene.addChild(jetBar)

        white.alpha = 0
        white.anchorPoint = .zero
        white.zPosition = 50
        scene.addChild(white)

        titleBG.anchorPoint = .zero
        title.addChild(titleBG)
        titleText.fontName = "AvenirNext-Heavy"; titleText.fontSize = 84
        titleText.fontColor = NSColor(srgbRed: 0.6, green: 0.92, blue: 1, alpha: 1)
        titleSub.fontSize = 24
        titleHelp.fontSize = 17; titleHelp.fontColor = NSColor(white: 1, alpha: 0.85); titleHelp.verticalAlignmentMode = .top
        title.addChild(titleText); title.addChild(titleSub); title.addChild(titleHelp)
        title.zPosition = 60
        scene.addChild(title)
        showTitle(paused: false)
    }

    func showTitle(paused: Bool) {
        title.isHidden = false
        titleText.text = paused ? "PAUSED" : "STARWANDER"
        titleSub.text = paused ? "Click or press ✕ to keep exploring" : "A whole universe to explore — click or press ✕ to start!"
        titleHelp.text = """
        ON FOOT:  WASD walk · Mouse look · Shift run · Space jump / jetpack
        Hold Click mine rocks, pods and 💎 star crystals · F discover creatures · C scan
        E get in your ship (when you are close to it) · B robots build a snowflake city in front of you

        IN THE SHIP:  Mouse steer · W / S faster / slower · A / D roll · Shift boost
        E land · J warp to a new star system (uses 1 💎)

        🎮 PS4 CONTROLLER:  L-stick move/steer · R-stick look/roll · ✕ jump · R2 mine / faster · L2 slower
        R1 run / boost · □ discover · △ scan / warp · ○ ship / land · OPTIONS pause

        Esc pause · Cmd+Q quit
        """
    }

    func hideTitle() { title.isHidden = true }

    func layout() {
        let s = scene.size
        if s == lastSize { return }
        lastSize = s
        info.position = CGPoint(x: 22, y: s.height - 18)
        inv.position = CGPoint(x: s.width - 22, y: s.height - 18)
        hint.position = CGPoint(x: s.width / 2, y: 14)
        perf.position = CGPoint(x: 14, y: 54)
        world.position = CGPoint(x: 14, y: 36)
        perfBG.position = CGPoint(x: 6, y: 32)
        city.position = CGPoint(x: 22, y: s.height - 110)
        prompt.position = CGPoint(x: s.width / 2, y: s.height * 0.3)
        stats.position = CGPoint(x: s.width / 2, y: 44)
        cross.position = CGPoint(x: s.width / 2, y: s.height / 2)
        card.position = CGPoint(x: s.width / 2, y: s.height - 130)
        cardTitle.position = CGPoint(x: 0, y: 42)
        cardBody.position = CGPoint(x: 0, y: 18)
        white.size = s
        titleBG.size = s
        titleText.position = CGPoint(x: s.width / 2, y: s.height * 0.68)
        titleSub.position = CGPoint(x: s.width / 2, y: s.height * 0.68 - 46)
        titleHelp.position = CGPoint(x: s.width / 2, y: s.height * 0.68 - 80)
        jetBG.position = CGPoint(x: s.width / 2, y: 76)
        jetBar.position = CGPoint(x: s.width / 2, y: 76)
    }

    func showCard(_ t: String, _ body: String, time: Float = 5) {
        cardTitle.text = t
        cardBody.text = body
        let lines = CGFloat(body.split(separator: "\n").count)
        let h = 80 + lines * 22
        cardBG.path = CGPath(roundedRect: CGRect(x: -300, y: -h + 70, width: 600, height: h), cornerWidth: 18, cornerHeight: 18, transform: nil)
        cardTimer = time
    }

    func update(_ dt: Float) {
        layout()
        perfBG.isHidden = perf.isHidden
        perfBG.size = CGSize(width: max(perf.frame.width, world.isHidden ? 0 : world.frame.width) + 16, height: world.isHidden ? 20 : 38)
        if cardTimer > 0 {
            cardTimer -= dt
            card.alpha = CGFloat(min(1, cardTimer * 2, (5 - cardTimer) * 4 + 0.3))
        } else {
            card.alpha = 0
        }
        for i in markerUsed..<markers.count { markers[i].isHidden = true }
        markerUsed = 0
    }

    func marker(_ text: String, at p: CGPoint, color: NSColor) {
        if markerUsed >= markers.count {
            let l = SKLabelNode()
            l.fontName = "AvenirNext-Bold"
            l.fontSize = 15
            l.verticalAlignmentMode = .center
            scene.addChild(l)
            markers.append(l)
        }
        let l = markers[markerUsed]
        markerUsed += 1
        l.isHidden = false
        l.text = text
        l.fontColor = color
        l.position = p
    }
}
