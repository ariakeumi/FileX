import AppKit
import Testing
@testable import Strata
@testable import StrataAI
@testable import StrataConnections
@testable import StrataDev
@testable import StrataFiles
@testable import StrataQueue
@testable import StrataModel
@testable import StrataSearch

/// Open With is filled the first time it opens, away from the main thread, not on every right-click.
@MainActor struct OpenWithMenuTests {
    private final class Target: NSObject {
        @objc func open(_ sender: Any?) {}
    }

    @Test func openWithFillsItselfWhenItFirstOpens() async throws {
        let target = Target()
        var loads = 0
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        let menu = OpenWithMenu(target: target, action: #selector(Target.open(_:))) {
            loads += 1
            var app = OpenWithApp(textEdit)
            app.isDefault = true
            return [app]
        }
        let item = menu.item
        #expect(item.representedObject as? OpenWithMenu === menu)
        #expect(menu.items.map(\.title) == [String(localized: "Loading…")] && loads == 0)
        let submenu = try #require(item.submenu)
        menu.menuNeedsUpdate(submenu)
        menu.menuNeedsUpdate(submenu)
        await menu.loading?.value
        #expect(loads == 1)
        let name = FileManager.default.displayName(atPath: textEdit.path)
        #expect(menu.items.map(\.title) == [String(localized: "\(name) (default)",
                                                   comment: "Open With submenu: the app that opens the file by default")])
        #expect(menu.items.first?.representedObject as? URL == textEdit && menu.items.first?.target === target)
    }

    @Test func openWithSaysSoWhenNoAppOpensIt() async throws {
        let menu = OpenWithMenu(target: Target(), action: #selector(Target.open(_:))) { [] }
        menu.menuNeedsUpdate(try #require(menu.item.submenu))
        await menu.loading?.value
        #expect(menu.items.map(\.title) == [String(localized: "No App", comment: "Inspector Open With menu: no app can open the item")])
    }

    @Test func canChooseAnApplicationWithoutAnyRegisteredHandler() async throws {
        let target = Target()
        var choices = 0
        let menu = OpenWithMenu(target: target, action: #selector(Target.open(_:)),
                                chooseApplication: { choices += 1 }) { [] }
        let item = menu.item
        let submenu = try #require(item.submenu)
        let title = String(localized: "Other…")
        #expect(submenu.item(withTitle: title)?.action != nil)

        menu.menuNeedsUpdate(submenu)
        await menu.loading?.value
        let choice = try #require(submenu.item(withTitle: title))
        let action = try #require(choice.action)
        #expect(choices == 0)
        #expect(NSApplication.shared.sendAction(action, to: choice.target, from: choice))
        #expect(choices == 1)
        withExtendedLifetime(item) {}
    }

    @Test func alwaysOpenOnlyChangesTheChosenFile() async throws {
        let tree = try TestTree("a.txt", "ab.txt", "other/a.txt", "link -> a.txt")
        let env = try IndependentEnvironment()
        let browser = BrowserViewController(services: env.services)
        browser.view.frame = NSRect(x: 0, y: 0, width: 900, height: 650)
        defer { browser.stopBackgroundWork() }
        browser.setMode(.list, remember: false)
        browser.load(tree.root)
        await browser.directoryReads.task?.value
        let file = tree.url("a.txt"), sibling = tree.url("ab.txt"), app = tree.url("Editor.app")
        browser.select([file])
        let menu = browser.contextMenu()
        let index = try #require(menu.items.firstIndex { $0.title == String(localized: "Open With") })
        let alternate = try #require(menu.items.dropFirst(index + 1).first)
        #expect(alternate.isAlternate && alternate.keyEquivalentModifierMask == .option)
        #expect(alternate.title == String(localized: "Always Open With"))
        #expect(alternate.submenu?.item(withTitle: String(localized: "Other…")) != nil)

        let request = AlwaysOpenRequest(browser: browser, revision: browser.navigationRevision,
                                        mode: browser.effectiveMode, urls: [file])
        #expect(request.prepare())
        var changed: [URL] = [], opened: [URL] = []
        func run() async {
            await request.choose(app, set: { url, application in
                #expect(application == app)
                changed.append(url)
            }, open: { url, application in
                #expect(application == app)
                opened.append(url)
            })?.value
        }
        await run()
        #expect(changed == [file] && opened == [file])
        await request.choose(app, set: { _, _ in throw POSIXError(.EPERM) },
                             open: { _, _ in Issue.record("Opened after refusal") })?.value
        browser.select([sibling])
        await run()
        for selection in [[file, sibling], [tree.url("link")], [tree.url("other")]] {
            browser.select(selection)
            #expect(!browser.contextMenu().items.contains { $0.isAlternate })
        }
        browser.select([file])
        try FileManager.default.moveItem(at: file, to: tree.url("original"))
        try Data().write(to: file)
        await run()
        #expect(changed == [file] && opened == [file])
    }
}
