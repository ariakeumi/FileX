import AppKit
import Testing
@testable import Strata
@testable import StrataModel

@MainActor struct GetInfoTests {
    private func window(_ tree: TestTree, _ environment: IndependentEnvironment) throws -> BrowserWindowController {
        let controller = BrowserWindowController(location: tree.url("left"), secondPane: tree.url("right"), services: environment.services)
        controller.split.splitView.autosaveName = nil
        let window = try #require(controller.window)
        window.setFrameAutosaveName("")
        return controller
    }

    private func item(_ browser: BrowserViewController) throws -> NSMenuItem {
        try #require(browser.contextMenu().items.first { $0.action == StrataCommand.getInfo.action })
    }

    private func select(_ url: URL, in browser: BrowserViewController) async throws {
        browser.select([url])
        let deadline = ContinuousClock.now + .seconds(20)
        while browser.selectedURLs.map(\.fileViewKey) != [url.fileViewKey], ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(browser.selectedURLs.map(\.fileViewKey) == [url.fileViewKey])
    }

    @Test func getInfoOpensASeparateWindowForFilesAndFoldersInEveryViewAndBothPanes() async throws {
        let tree = try TestTree("left/chosen.txt", "left/folder/child.txt", "right/chosen.txt", "right/folder/child.txt")
        let env = try IndependentEnvironment()
        let controller = try window(tree, env)
        defer { controller.infoWindow?.dismiss(); controller.panes.forEach { $0.stopBackgroundWork() }; controller.window?.contentViewController = nil }
        for pane in controller.panes { await pane.browser.directoryReads.task?.value }
        for (index, base) in ["left", "right"].enumerated() {
            let pane = controller.panes[index], other = controller.panes[1 - index]
            for mode in BrowserViewMode.ordered {
                let browser = pane.browser
                browser.setMode(mode, remember: false)
                for name in ["chosen.txt", "folder"] {
                    try await select(tree.url(base + "/" + name), in: browser)
                    let command = try item(browser)
                    try #require(browser.validateMenuItem(command))
                    controller.activate(other)
                    controller.split.inspectorItem.isCollapsed = true
                    browser.getInfo(command)
                    let info = try #require(controller.infoWindow)
                    await info.reading?.value
                    #expect(info.window !== controller.window && info.origin === pane)
                    #expect(info.window?.contentViewController === info.inspector)
                    #expect(info.inspector.services === env.services)
                    #expect(info.inspector.shownURLs.map(\.fileViewKey) == [tree.url(base + "/" + name).fileViewKey])
                    #expect(info.window?.title == name)
                    #expect(controller.browser === other.browser && controller.split.inspectorItem.isCollapsed)
                    info.close()
                    #expect(controller.infoWindow == nil)
                }
            }
        }
        #expect(controller.window?.isVisible == false)
        #expect(StrataCommand.toggleInspector.key.isEmpty)
        let browser = controller.browser
        try await select(tree.url("left/chosen.txt"), in: browser)
        let menu = NSMenu()
        menu.addItem(StrataCommand.getInfo.menuItem(target: browser))
        let window = try #require(controller.window)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "i", charactersIgnoringModifiers: "i",
            isARepeat: false, keyCode: 34))
        #expect(menu.performKeyEquivalent(with: event))
        let info = try #require(controller.infoWindow)
        await info.reading?.value
        #expect(info.inspector.shownURLs.map(\.fileViewKey) == [tree.url("left/chosen.txt").fileViewKey])
        #expect(tree.snapshot() == ["left/", "left/chosen.txt", "left/folder/", "left/folder/child.txt", "right/", "right/chosen.txt", "right/folder/", "right/folder/child.txt"])
    }

    @Test func theInfoWindowKeepsItsContentSizeAndStartsWithPreviewCollapsedBelowOpenWith() async throws {
        let tree = try TestTree("left/report.txt", "right/")
        let environment = try IndependentEnvironment()
        let controller = try window(tree, environment)
        defer { controller.infoWindow?.dismiss(); controller.panes.forEach { $0.stopBackgroundWork() }; controller.window?.contentViewController = nil }
        let browser = controller.browser
        await browser.directoryReads.task?.value
        try await select(tree.url("left/report.txt"), in: browser)
        browser.getInfo(try item(browser))
        let info = try #require(controller.infoWindow)
        await info.reading?.value
        let window = try #require(info.window)
        window.layoutIfNeeded()
        let visible = (controller.window?.screen ?? window.screen)?.visibleFrame
        let available = visible.map { window.contentRect(forFrameRect: $0).size } ?? NSSize(width: 320, height: 640)
        let size = window.contentRect(forFrameRect: window.frame).size
        #expect(size == NSSize(width: min(320, available.width), height: min(640, available.height)))
        #expect(window.contentMinSize == NSSize(width: min(320, size.width), height: min(460, size.height)))

        let preview = try #require(info.inspector.previewCard)
        let stack = try #require(preview.superview as? NSStackView)
        let openWith = try #require(stack.arrangedSubviews.firstIndex { $0 === info.inspector.openWithCard })
        let next = openWith + 1
        try #require(stack.arrangedSubviews.indices.contains(next))
        #expect(stack.arrangedSubviews[next] === preview && !preview.isHidden)
        #expect(preview.isCollapsed && preview.content.isHidden)
        preview.isCollapsed = false
        browser.getInfo(try item(browser))
        let reopened = try #require(controller.infoWindow)
        await reopened.reading?.value
        #expect(reopened.inspector.previewCard?.isCollapsed == true)
        #expect(tree.snapshot() == ["left/", "left/report.txt", "right/"])
    }

    @Test func oldInfoMenusRefuseChangedSelectionNavigationPresentationAndClosedOwners() async throws {
        let tree = try TestTree("left/a.txt", "left/b.txt", "right/c.txt")
        let env = try IndependentEnvironment()
        let controller = try window(tree, env)
        defer { controller.infoWindow?.dismiss(); controller.panes.forEach { $0.stopBackgroundWork() }; controller.window?.contentViewController = nil }
        let browser = controller.browser
        await browser.directoryReads.task?.value
        browser.setMode(.list, remember: false)
        browser.select([tree.url("left/a.txt")])
        let old = try item(browser)
        browser.select([tree.url("left/b.txt")])
        controller.split.inspectorItem.isCollapsed = true
        #expect(!browser.validateMenuItem(old))
        browser.getInfo(old)
        #expect(controller.infoWindow == nil)
        browser.select([tree.url("left/a.txt")])
        browser.setMode(.grid, remember: false)
        #expect(!browser.validateMenuItem(old))
        browser.getInfo(old)
        #expect(controller.infoWindow == nil)
        browser.setMode(.list, remember: false)
        browser.load(tree.url("right"))
        await browser.directoryReads.task?.value
        browser.load(tree.url("left"))
        await browser.directoryReads.task?.value
        browser.select([tree.url("left/a.txt")])
        #expect(!browser.validateMenuItem(old))
        browser.getInfo(old)
        #expect(controller.infoWindow == nil)
        let current = try item(browser)
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: controller.window))
        browser.getInfo(current)
        #expect(controller.infoWindow == nil)
        #expect(tree.snapshot() == ["left/", "left/a.txt", "left/b.txt", "right/", "right/c.txt"])
    }

    @Test func aRemovedPanesMenuDoesNotOpenAnInfoWindow() async throws {
        let tree = try TestTree("left/a.txt", "right/b.txt")
        let env = try IndependentEnvironment()
        let controller = try window(tree, env)
        defer { controller.infoWindow?.dismiss(); controller.panes.forEach { $0.stopBackgroundWork() }; controller.window?.contentViewController = nil }
        let left = controller.panes[0], right = controller.panes[1]
        await right.browser.directoryReads.task?.value
        right.browser.select([tree.url("right/b.txt")])
        let old = try item(right.browser)
        controller.activate(left)
        controller.toggleDualPane(nil)
        try #require(controller.panes.count == 1)
        controller.split.inspectorItem.isCollapsed = true
        right.browser.getInfo(old)
        #expect(controller.split.inspectorItem.isCollapsed && controller.browser === left.browser)
        #expect(tree.snapshot() == ["left/", "left/a.txt", "right/", "right/b.txt"])
    }

    @Test func infoUsesDeeperColumnsAndResultSelectionsAndDoesNotOfferAnEmptySelection() async throws {
        let tree = try TestTree("left/deeper/a.txt", "left/deeper/b.txt", "right/other.txt")
        let env = try IndependentEnvironment()
        let controller = try window(tree, env)
        defer { controller.infoWindow?.dismiss(); controller.panes.forEach { $0.stopBackgroundWork() }; controller.window?.contentViewController = nil }
        let browser = controller.browser
        await browser.directoryReads.task?.value
        browser.setMode(.columns, remember: false)
        browser.select([tree.url("left/deeper/a.txt")])
        let deadline = ContinuousClock.now + .seconds(20)
        while browser.selectedURLs != [tree.url("left/deeper/a.txt")], ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(browser.selectedURLs == [tree.url("left/deeper/a.txt")])
        browser.getInfo(try item(browser))
        let first = try #require(controller.infoWindow)
        await first.reading?.value
        #expect(first.inspector.titleLabel.stringValue == "a.txt")
        let entries = try ["left/deeper/a.txt", "left/deeper/b.txt"].map { try #require(FileEntry(url: tree.url($0))) }
        browser.showResults(entries, total: 2)
        browser.select(entries.map(\.url))
        browser.getInfo(try item(browser))
        let multiple = try #require(controller.infoWindow)
        await multiple.reading?.value
        #expect(first !== multiple)
        #expect(Set(multiple.inspector.shownURLs) == Set(entries.map(\.url)))
        #expect(multiple.inspector.titleLabel.stringValue == String(localized: "\(2) items", comment: "plural"))
        browser.select([])
        #expect(Set(multiple.inspector.shownURLs) == Set(entries.map(\.url)))
        #expect(!browser.validateMenuItem(StrataCommand.getInfo.menuItem()))
        #expect(!browser.contextMenu().items.contains { $0.action == StrataCommand.getInfo.action })
        #expect(tree.snapshot() == ["left/", "left/deeper/", "left/deeper/a.txt", "left/deeper/b.txt", "right/", "right/other.txt"])
    }

    @Test func infoCommentsStayBoundToTheShownItemAfterSelectionAndPathChanges() async throws {
        let tree = try TestTree("left/a.txt", "left/ab.txt", "right/a.txt")
        let env = try IndependentEnvironment()
        let controller = try window(tree, env)
        defer { controller.infoWindow?.dismiss(); controller.panes.forEach { $0.stopBackgroundWork() }; controller.window?.contentViewController = nil }
        let browser = controller.browser
        await browser.directoryReads.task?.value
        let chosen = tree.url("left/a.txt")
        try await select(chosen, in: browser)
        browser.getInfo(try item(browser))
        let info = try #require(controller.infoWindow)
        await info.reading?.value
        let editor = info.inspector.infoEditor
        await editor.factsTask?.value
        try #require(editor.comments.isEditable)
        try await select(tree.url("left/ab.txt"), in: browser)
        let begin = Notification(name: NSControl.textDidBeginEditingNotification, object: editor.comments)
        let end = Notification(name: NSControl.textDidEndEditingNotification, object: editor.comments)
        func writeComment(_ text: String) {
            editor.controlTextDidBeginEditing(begin)
            editor.comments.stringValue = text
            editor.controlTextDidEndEditing(end)
        }
        writeComment("Chosen")
        #expect(FileInfoEditing.comment(at: chosen.path) == "Chosen")
        let identity = try #require(FileIdentity.read(chosen.path))

        try FileManager.default.moveItem(at: chosen, to: tree.url("left/parked.txt"))
        try tree.add(["left/a.txt"])
        writeComment("First stale edit")
        writeComment("Second stale edit")
        #expect(FileInfoEditing.comment(at: chosen.path).isEmpty)
        #expect(FileInfoEditing.comment(at: tree.url("left/parked.txt").path) == "Chosen")
        #expect(FileInfoEditing.comment(at: tree.url("left/ab.txt").path).isEmpty)
        #expect(FileInfoEditing.comment(at: tree.url("right/a.txt").path).isEmpty)

        editor.show(try #require(FileEntry(url: chosen)), identity: identity)
        await editor.factsTask?.value
        #expect(!editor.comments.isEditable)
        #expect(tree.snapshot() == ["left/", "left/a.txt", "left/ab.txt", "left/parked.txt", "right/", "right/a.txt"])
    }

    @Test func infoTagsRefuseABatchWithAReplacedItemBeforeTaggingAnyItem() async throws {
        let tree = try TestTree("a.txt", "ab.txt", "other/a.txt")
        let env = try IndependentEnvironment()
        let item = tree.url("a.txt"), sibling = tree.url("ab.txt")
        let selection = [sibling, item]
        let identities = try Dictionary(uniqueKeysWithValues: selection.map {
            ($0, try #require(FileIdentity.read($0.path)))
        })
        try FileManager.default.moveItem(at: item, to: tree.url("parked.txt"))
        try tree.add(["a.txt"])
        await #expect(throws: TagStore.Failure.self) {
            try await env.services.tags.update(selection, adding: ["Get Info"], removing: [], undo: nil,
                                               identities: identities)
        }
        for path in ["a.txt", "ab.txt", "other/a.txt", "parked.txt"] {
            #expect(try tree.url(path).resourceValues(forKeys: [.tagNamesKey]).tagNames?.isEmpty != false)
        }
        #expect(tree.snapshot() == ["a.txt", "ab.txt", "other/", "other/a.txt", "parked.txt"])
    }

    @Test func temporaryCopiesShowInformationWithTheirEditingCardsHidden() async throws {
        let tree = try TestTree("left/", "right/")
        let env = try IndependentEnvironment()
        try env.state.add(["cache/Clipboard.noindex/staged.txt"])
        let url = env.services.copies.clipboardRoot.appending(path: "staged.txt")
        let controller = try window(tree, env)
        defer { controller.infoWindow?.dismiss(); controller.panes.forEach { $0.stopBackgroundWork() }; controller.window?.contentViewController = nil }
        let browser = controller.browser
        browser.showResults([try #require(FileEntry(url: url))], total: 1)
        try await select(url, in: browser)
        browser.getInfo(try item(browser))
        let info = try #require(controller.infoWindow)
        await info.reading?.value
        #expect(info.inspector.shownURLs == [url])
        #expect(info.inspector.tagsCard.isHidden && info.inspector.commentsCard.isHidden)
        #expect(info.inspector.openWithCard.isHidden && info.inspector.permissionsCard.isHidden)
        #expect(controller.split.inspector !== info.inspector)
    }
}
