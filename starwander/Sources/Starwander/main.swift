import AppKit
import SceneKit

final class GameView: SCNView {
    weak var game: Game?
    var locked = false
    /// Share of the screen's Retina pixels the game draws (1 = full sharpness).
    var renderScale: CGFloat = 1 { didSet { applyScale() } }

    func applyScale() {
        let backing = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        layer?.contentsScale = backing * renderScale
        if let ml = layer as? CAMetalLayer {
            let sz = CGSize(width: (bounds.width * backing * renderScale).rounded(), height: (bounds.height * backing * renderScale).rounded())
            if sz.width > 0, ml.drawableSize != sz { ml.drawableSize = sz }
        }
    }
    override func layout() { super.layout(); applyScale() }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); applyScale() }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyScale()
    }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        applyScale()
        window?.makeFirstResponder(self)
    }

    func lock(_ on: Bool) {
        if on == locked { return }
        locked = on
        CGAssociateMouseAndMouseCursorPosition(on ? 0 : 1)
        if on { NSCursor.hide() } else { NSCursor.unhide() }
    }

    override func keyDown(with e: NSEvent) {
        guard let g = game else { return }
        if e.keyCode == Key.esc { lock(false) }
        g.input.keyDown(e.keyCode, repeat: e.isARepeat)
    }
    override func keyUp(with e: NSEvent) { game?.input.keyUp(e.keyCode) }
    override func flagsChanged(with e: NSEvent) { game?.input.shift = e.modifierFlags.contains(.shift) }

    override func mouseDown(with e: NSEvent) {
        guard let g = game else { return }
        if g.paused {
            lock(true)
            g.input.clear()
            g.beginPlay()
            return
        }
        if !locked { lock(true) }
        g.input.lmb = true
    }
    override func mouseUp(with e: NSEvent) { game?.input.lmb = false }
    override func rightMouseDown(with e: NSEvent) {
        guard let g = game, !g.paused else { return }
        if !locked { lock(true) }
        g.input.rmb = true
    }
    override func rightMouseUp(with e: NSEvent) { game?.input.rmb = false }
    override func mouseMoved(with e: NSEvent) { if locked { game?.input.mouse(e.deltaX, e.deltaY) } }
    override func mouseDragged(with e: NSEvent) { if locked { game?.input.mouse(e.deltaX, e.deltaY) } }
    override func rightMouseDragged(with e: NSEvent) { if locked { game?.input.mouse(e.deltaX, e.deltaY) } }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var game: Game!

    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let appMenu = NSMenu()
        let adm = NSMenuItem(title: "Admin…", action: #selector(openAdmin), keyEquivalent: ",")
        adm.target = self
        appMenu.addItem(adm)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Starwander", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        NSApp.mainMenu = menu

        let frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Starwander"
        window.delegate = self
        let view = GameView(frame: frame, options: nil)
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        game = Game(view: view)
        view.game = game
        NSApp.activate(ignoringOtherApps: true)
        if let path = ProcessInfo.processInfo.environment["SW_ADMIN_SHOT"] {
            openAdmin()
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                guard let v = self.admin?.window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                print("admin shot saved")
            }
        }
    }

    var admin: AdminWindow?

    @objc func openAdmin() {
        if admin == nil { admin = AdminWindow(game: game) }
        (window.contentView as? GameView)?.lock(false)
        admin?.show()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let v = window.contentView as? GameView else { return }
        if game.env["SW_SHOT"] != nil { return }
        v.lock(false)
        // keep the world running while the admin panel is in front, so changes can be watched live
        DispatchQueue.main.async {
            if NSApp.keyWindow === self.admin?.window { return }
            if !self.game.paused { self.game.pause() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) { game.saveAll() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
