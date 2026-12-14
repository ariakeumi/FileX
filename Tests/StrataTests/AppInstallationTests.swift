import AppKit
import Testing
@testable import Strata
@testable import StrataFiles
@testable import StrataQueue
@testable import StrataSupport

struct AppInstallationTests {
    private final class UndoWindow: NSWindow {
        let fileUndo = UndoManager()
        override var undoManager: UndoManager? { fileUndo }
    }

    private let action = #selector(BrowserViewController.installApp(_:))

    private func browser(_ tree: TestTree, services: BrowserServices) async -> BrowserViewController {
        let browser = BrowserViewController(services: services)
        browser.view.frame = NSRect(x: 0, y: 0, width: 900, height: 650)
        browser.setMode(.list, remember: false)
        browser.applicationFolders = ApplicationsFolders(installed: tree.url("Applications"),
                                                         system: tree.url("System/Applications"))
        browser.load(tree.url("Downloads"))
        await browser.directoryReads.task?.value
        return browser
    }

    private func installItem(_ browser: BrowserViewController) -> NSMenuItem? {
        browser.contextMenu().items.first { $0.action == action }
    }

    @Test(arguments: [BrowserViewMode.list, .grid, .columns, .gallery, .treemap], [false, true])
    func installsOnlyTheChosenBundleAndSupportsUndo(mode: BrowserViewMode, fromHistory: Bool) async throws {
        let tree = try TestTree("Downloads/Chosen.APP/Contents/MacOS/run", "Downloads/ChosenExtra.app/Contents/Info.plist",
                                "Other/Chosen.APP/Contents/Info.plist", "Applications/Keep.app/Contents/Info.plist")
        let before = tree.snapshot()
        let env = try IndependentEnvironment(), peer = try IndependentEnvironment()
        let browser = await browser(tree, services: env.services)
        let window = UndoWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650), styleMask: [.titled],
                                backing: .buffered, defer: true)
        window.contentViewController = browser
        defer { browser.stopBackgroundWork(); window.contentViewController = nil }
        let undo = window.fileUndo
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        browser.setMode(mode, remember: false)
        browser.select([tree.url("Downloads/Chosen.APP")])
        let item = try #require(installItem(browser))
        #expect(browser.validateMenuItem(item))
        #expect(NSApplication.shared.sendAction(action, to: item.target, from: item))
        await browser.fetches.action?.value
        let job = try #require(env.services.transfers.jobs.first as? TransferJob)
        await job.finished()
        undo.endUndoGrouping()

        let installed = tree.url("Applications/Chosen.APP")
        let identity = try #require(FileIdentity.read(installed.path))
        defer { withExtendedLifetime(tree) { TestTree.removeFromTrash(matching: [identity]) } }
        #expect(job.state == .finished && job.mode == .copy)
        #expect(job.createdItems.map { $0.lexicallyStandardized.path } == [installed.lexicallyStandardized.path])
        #expect(tree.text("Applications/Chosen.APP/Contents/MacOS/run") == "Downloads/Chosen.APP/Contents/MacOS/run")
        #expect(tree.snapshot() == (before + ["Applications/Chosen.APP/", "Applications/Chosen.APP/Contents/",
            "Applications/Chosen.APP/Contents/MacOS/", "Applications/Chosen.APP/Contents/MacOS/run"]).sorted())
        let history = env.services.transfers.history
        let record = try #require(history.entries.first)
        #expect(peer.services.transfers.history.entries.isEmpty && undo.canUndo)
        if fromHistory {
            try await history.undo(record, undoManager: nil)
        } else {
            undo.undo()
            await FileOps.undoWork?.value
        }
        #expect(tree.snapshot() == before)
    }

    @Test func onlyOneAppCanBeInstalledAndAnOldMenuCannotActInAnotherVisit() async throws {
        let tree = try TestTree("Downloads/Chosen.app/Contents/Info.plist", "Downloads/Other.app/Contents/Info.plist",
                                "Downloads/Alias.app -> ./Chosen.app", "Downloads/file.app", "Downloads/folder/",
                                "Applications/Installed.app/Contents/Info.plist",
                                "System/Applications/BuiltIn.app/Contents/Info.plist")
        let before = tree.snapshot()
        let env = try IndependentEnvironment()
        let browser = await browser(tree, services: env.services)
        defer { browser.stopBackgroundWork() }
        for name in ["Alias.app", "file.app", "folder"] {
            browser.select([tree.url("Downloads/\(name)")])
            #expect(browser.selectedEntries.count == 1)
            #expect(installItem(browser) == nil)
        }

        let chosen = tree.url("Downloads/Chosen.app")
        let other = tree.url("Downloads/Other.app")
        browser.select([chosen, other])
        #expect(browser.selectedEntries.count == 2)
        #expect(installItem(browser) == nil)
        browser.select([chosen])
        let old = try #require(installItem(browser))
        browser.select([other])
        #expect(!browser.validateMenuItem(old))
        browser.installApp(old)

        browser.load(tree.url("Applications"))
        await browser.directoryReads.task?.value
        for path in ["Applications/Installed.app", "System/Applications/BuiltIn.app"] {
            browser.select([tree.url(path)])
            #expect(browser.selectedEntries.count == 1)
            #expect(installItem(browser) == nil)
        }
        browser.load(tree.url("Downloads"))
        await browser.directoryReads.task?.value
        browser.select([chosen])
        #expect(installItem(browser) != nil)
        #expect(!browser.validateMenuItem(old))
        browser.installApp(old)
        await browser.fetches.action?.value
        #expect(env.services.transfers.jobs.isEmpty)
        #expect(tree.snapshot() == before)
    }

    @Test func existingAppsStayInPlaceWithoutAnAnswerToTheConflict() async throws {
        let tree = try TestTree("Downloads/Same.app/Contents/new", "Applications/Same.app/Contents/old",
                                "Applications/SameExtra.app/Contents/keep")
        let before = tree.snapshot()
        let env = try IndependentEnvironment()
        let browser = await browser(tree, services: env.services)
        defer { browser.stopBackgroundWork() }
        browser.select([tree.url("Downloads/Same.app")])
        browser.installApp(try #require(installItem(browser)))
        await browser.fetches.action?.value
        let job = try #require(env.services.transfers.jobs.first as? TransferJob)
        await job.finished()
        #expect(job.state == .cancelled)
        #expect(env.services.transfers.history.entries.isEmpty)
        #expect(tree.snapshot() == before)
    }
}
