import AppKit
import SceneKit

final class GameView: SCNView {
    weak var game: Game?
    var locked = false

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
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
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let v = window.contentView as? GameView else { return }
        if game.env["SW_SHOT"] != nil { return }
        v.lock(false)
        if !game.paused { game.pause() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
