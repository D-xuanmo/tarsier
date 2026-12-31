import AppKit
import Testing
@testable import Tarsier

struct TextEditingShortcutTests {
    @MainActor
    @Test func launchRoutesEditingShortcutsToTheFirstResponder() throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        defer { app.mainMenu = previousMenu }
        app.mainMenu = nil

        let delegate: NSApplicationDelegate = TarsierAppDelegate()
        delegate.applicationWillFinishLaunching?(
            Notification(name: NSApplication.willFinishLaunchingNotification, object: app)
        )

        let menu = try #require(app.mainMenu)
        let items = menu.items.compactMap(\.submenu).flatMap(\.items)
        for (key, action) in [
            ("v", #selector(NSText.paste(_:))),
            ("c", #selector(NSText.copy(_:))),
            ("x", #selector(NSText.cut(_:))),
            ("a", #selector(NSText.selectAll(_:)))
        ] {
            let matches = items.filter { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == .command }
            try #require(matches.count == 1)
            #expect(matches[0].action == action)
            #expect(matches[0].target == nil)
        }
    }
}
