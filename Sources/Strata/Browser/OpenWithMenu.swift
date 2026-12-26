import AppKit
import UniformTypeIdentifiers

/// An item as Finder shows it, its name and a small icon, read where it's made: away from the main thread, since
/// both ask the disk and LaunchServices.
nonisolated struct FinderLook: Sendable {
    let name: String
    let icon: CGImage?

    init(name: String, icon: CGImage? = nil) {
        self.name = name
        self.icon = icon
    }

    init(_ url: URL) {
        name = FileManager.default.displayName(atPath: url.path)
        var rect = NSRect(x: 0, y: 0, width: 32, height: 32)
        icon = NSWorkspace.shared.icon(forFile: url.path).cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    nonisolated static func read(_ url: URL) async -> FinderLook { await OwnThread.run { FinderLook(url) } }

    var image: NSImage? { icon.map { NSImage(cgImage: $0, size: NSSize(width: 16, height: 16)) } }
}

/// Finder's looks of the folders a view shows, each read once and kept while it's shown: a view built again for the
/// same folder (the Inspector's, on each refresh) waits for the read under way instead of starting another a slow disk
/// would hold up.
@MainActor final class FinderLooks {
    private struct Read {
        let id = UUID()
        let task: Task<FinderLook, Never>
    }

    private let read: @Sendable (URL) async -> FinderLook
    private var known: [String: FinderLook] = [:]
    private var reading: [String: Read] = [:]
    private var wanted: Set<String>?

    init(read: @escaping @Sendable (URL) async -> FinderLook = FinderLook.read) {
        self.read = read
    }

    isolated deinit { for request in reading.values { request.task.cancel() } }

    func look(_ url: URL) async -> FinderLook {
        let key = url.path
        guard !Task.isCancelled else { return FinderLook(name: url.lastPathComponent) }
        if let known = known[key] { return known }
        let request = reading[key] ?? Read(task: Task { [read] in await read(url) })
        reading[key] = request
        let look = await request.task.value
        guard reading[key]?.id == request.id else { return look }
        reading[key] = nil
        if wanted?.contains(key) != false { known[key] = look }
        return look
    }

    /// Forgets all but the looks of `urls` (what's shown now), so one shown again later is read as it is then.
    func keep(only urls: [URL]) {
        let kept = Set(urls.map(\.path))
        wanted = kept
        known = known.filter { kept.contains($0.key) }
        for (key, request) in reading where !kept.contains(key) {
            reading[key] = nil
            request.task.cancel()
        }
    }
}

/// An app that can open something, with its name and a small icon, read where it's found.
nonisolated struct OpenWithApp: Sendable, Equatable {
    let url: URL
    let look: FinderLook
    /// The app the item opens with now.
    var isDefault = false

    init(_ url: URL) {
        self.url = url
        look = FinderLook(url)
    }

    var name: String { look.name }

    /// The same app, shown the same way: its icon comes with its location.
    static func == (a: OpenWithApp, b: OpenWithApp) -> Bool {
        a.url == b.url && a.name == b.name && a.isDefault == b.isDefault
    }

    /// The apps that open `file`, at most `limit`, read away from the main thread.
    @concurrent static func all(opening file: URL, limit: Int) async -> [OpenWithApp] {
        let current = NSWorkspace.shared.urlForApplication(toOpen: file)
        return NSWorkspace.shared.urlsForApplications(toOpen: file).prefix(limit).map { url in
            var app = OpenWithApp(url)
            app.isDefault = url == current
            return app
        }
    }

    var image: NSImage? { look.image }
}

/// An Open With submenu, filled the first time it opens: asking LaunchServices for every app that opens an item, with
/// their names and icons, held up every right-click.
final class OpenWithMenu: NSObject, NSMenuDelegate {
    private let menu = NSMenu()
    private let load: () async -> [OpenWithApp]
    private let chooseApplication: (() -> Void)?
    private weak var target: AnyObject?
    private let action: Selector
    private(set) var loading: Task<Void, Never>?

    init(target: AnyObject, action: Selector, chooseApplication: (() -> Void)? = nil,
         load: @escaping () async -> [OpenWithApp]) {
        self.target = target
        self.action = action
        self.chooseApplication = chooseApplication
        self.load = load
        super.init()
        configure()
    }

    private var alwaysOpen: ((URL?) -> Void)?

    init(alwaysOpen: @escaping (URL?) -> Void, load: @escaping () async -> [OpenWithApp]) {
        self.alwaysOpen = alwaysOpen
        self.load = load
        action = #selector(OpenWithMenu.setApplication(_:))
        chooseApplication = { alwaysOpen(nil) }
        super.init()
        target = self
        configure()
    }

    private func configure() {
        menu.delegate = self
        menu.addItem(withTitle: String(localized: "Loading…"), action: nil, keyEquivalent: "")
        addChooser()
    }

    @objc private func setApplication(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL else { return }
        alwaysOpen?(app)
    }

    /// The menu item that opens it, which keeps it as long as the menu it's in.
    var item: NSMenuItem {
        let item = NSMenuItem(title: String(localized: "Open With"), action: nil, keyEquivalent: "")
        if alwaysOpen != nil {
            item.title = String(localized: "Always Open With")
            item.isAlternate = true
            item.keyEquivalentModifierMask = .option
        }
        item.image = NSImage(systemSymbolName: "app.badge", accessibilityDescription: nil)
        item.submenu = menu
        item.representedObject = self
        return item
    }

    var items: [NSMenuItem] { menu.items }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard loading == nil else { return }
        let load = load
        loading = Task { [weak self] in
            let apps = await load()
            self?.show(apps)
        }
    }

    private func show(_ apps: [OpenWithApp]) {
        menu.removeAllItems()
        if apps.isEmpty {
            menu.addItem(withTitle: String(localized: "No App", comment: "Inspector Open With menu: no app can open the item"),
                         action: nil, keyEquivalent: "")
        }
        for app in apps {
            let title = app.isDefault
                ? String(localized: "\(app.name) (default)", comment: "Open With submenu: the app that opens the file by default")
                : app.name
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = app.url
            item.image = app.image
            menu.addItem(item)
        }
        addChooser()
    }

    private func addChooser() {
        guard chooseApplication != nil else { return }
        menu.addItem(.separator())
        let item = NSMenuItem(title: String(localized: "Other…"), action: #selector(chooseOtherApplication(_:)),
                              keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    @objc private func chooseOtherApplication(_ sender: NSMenuItem) {
        chooseApplication?()
    }
}

extension BrowserViewController {
    func chooseOpenWithApplication(for urls: [URL], revision: Int, mode: BrowserViewMode, always: AlwaysOpenRequest? = nil) {
        guard revision == navigationRevision, mode == effectiveMode, urls == selectedURLs, !isLoadingFolder,
              let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = applicationFolders.installed
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = always == nil ? String(localized: "Open") : String(localized: "Always Open With")
        panel.beginSheetModal(for: window) { [weak self, weak window] response in
            guard response == .OK, let app = panel.url, let self, let window, view.window === window,
                  revision == navigationRevision, mode == effectiveMode, urls == selectedURLs,
                  !isLoadingFolder else { return }
            if let always { always.choose(app) } else { open(urls, withApplicationAt: app) }
        }
    }
}

/// Keep the same file across the app list, the optional chooser and LaunchServices completion.
final class AlwaysOpenRequest {
    private weak var browser: BrowserViewController?
    private let revision: Int
    private let mode: BrowserViewMode
    private let urls: [URL]
    private var choice: Task<ChosenFile, Error>?

    init(browser: BrowserViewController, revision: Int, mode: BrowserViewMode, urls: [URL]) {
        self.browser = browser
        self.revision = revision
        self.mode = mode
        self.urls = urls
    }

    func chooseApplication(_ app: URL?) { choose(app) }

    func prepare() -> Bool {
        guard choice == nil, urls.count == 1, let file = urls.first, file.isFileURL,
              browser?.isReadOnlyCopy(file) == false else { return false }
        choice = Task { try await ChosenFile.choose(file) }
        return true
    }

    private var current: BrowserViewController? {
        guard let browser, browser.navigationRevision == revision, browser.effectiveMode == mode,
              !browser.isLoadingFolder, browser.selectedURLs == urls else { return nil }
        return browser
    }

    @discardableResult
    func choose(_ app: URL?, set: @escaping (URL, URL) async throws -> Void = { file, app in
        try await NSWorkspace.shared.setDefaultApplication(at: app, toOpenFileAt: file)
    }, open: ((URL, URL) -> Void)? = nil) -> Task<Void, Never>? {
        guard let choice, let browser = current else { return nil }
        guard let app else {
            browser.chooseOpenWithApplication(for: urls, revision: revision, mode: mode, always: self)
            return nil
        }
        return Task { [self] in
            do {
                let file = try await choice.value
                try await Self.verify(file)
                guard current != nil else { return }
                try await set(file.url, app)
                try await Self.verify(file)
                guard let pane = current else { return }
                if let open { open(file.url, app) } else { pane.open([file.url], withApplicationAt: app) }
            } catch {
                current?.presentFileError(error)
            }
        }
    }

    @concurrent private static func verify(_ file: ChosenFile) async throws {
        try file.withParent { _, _, info in
            guard info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.ESTALE) }
        }
    }
}
