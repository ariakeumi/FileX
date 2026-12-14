import AppKit
import StrataSupport

final class FileInfoWindowController: NSWindowController, NSWindowDelegate {
    private static let initialContentSize = NSSize(width: 320, height: 640)
    let inspector: InspectorViewController
    weak var origin: Pane?
    var onClose: ((Bool) -> Void)?
    private(set) var reading: Task<Void, Never>?
    private let entries: [FileEntry]
    private let measurableFolders: Set<URL>
    private let sizer: FolderSizer
    private let fileUndoManager: UndoManager?
    private lazy var sizesArrived = LatestUpdate<Void> { [weak self] in self?.showSizes() }

    init(entries: [FileEntry], origin: Pane, services: BrowserServices, undoManager: UndoManager?) {
        self.entries = entries
        self.origin = origin
        fileUndoManager = undoManager
        measurableFolders = Set(entries.filter(origin.browser.canMeasure).map(\.url))
        inspector = InspectorViewController(services: services, previewPlacement: .afterOpenWith)
        sizer = FolderSizer(reader: services.folderSizes)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.initialContentSize),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.title = StrataCommand.getInfo.title
        window.contentViewController = inspector
        ThemeStyle.apply(to: window)
        Self.sizeWindow(window, on: origin.browser.viewIfLoaded?.window?.screen ?? window.screen)
        sizer.onUpdate = { [weak self] _ in self?.sizesArrived.send(()) }

        let copies = services.copies
        reading = Task { [weak self] in
            let identities = await Self.readIdentities(entries, copies: copies)
            guard let self, !Task.isCancelled else { return }
            reading = nil
            inspector.show(entries: entries, folder: nil, folderSize: measuredSize, canMeasure: canMeasure,
                           identities: identities)
            self.window?.title = inspector.titleLabel.stringValue
            for url in measurableFolders { sizer.request(url, askedBy: .inspector) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func sizeWindow(_ window: NSWindow, on screen: NSScreen?) {
        let visible = screen?.visibleFrame
        let available = visible.map { window.contentRect(forFrameRect: $0).size } ?? initialContentSize
        let size = NSSize(width: min(initialContentSize.width, available.width),
                          height: min(initialContentSize.height, available.height))
        window.contentMinSize = NSSize(width: min(320, size.width), height: min(460, size.height))
        window.setContentSize(size)
        if let visible {
            window.setFrameOrigin(NSPoint(x: visible.midX - window.frame.width / 2, y: visible.midY - window.frame.height / 2))
        } else {
            window.center()
        }
    }

    @concurrent private static func readIdentities(_ entries: [FileEntry], copies: CopyProviders) async -> [URL: FileIdentity] {
        var identities: [URL: FileIdentity] = [:]
        for entry in entries {
            guard !Task.isCancelled else { break }
            if !entry.isSymlink, !entry.isVolume, !ReadOnlyCopies.contains(entry.url, copies: copies) {
                identities[entry.url] = FileIdentity.read(entry.url.path)
            }
        }
        return identities
    }

    private func measuredSize(_ url: URL) -> FolderSize? {
        measurableFolders.contains(url) ? FolderSizer.cached(url, asked: true) : nil
    }

    private func canMeasure(_ entry: FileEntry) -> Bool { measurableFolders.contains(entry.url) }

    private func showSizes() {
        inspector.refreshSizes(for: entries, folderSize: measuredSize, canMeasure: canMeasure)
    }

    func dismiss() {
        onClose = nil
        close()
    }

    func windowWillClose(_ notification: Notification) {
        let returnFocus = window?.isKeyWindow == true
        reading?.cancel()
        reading = nil
        sizesArrived.cancel()
        sizer.cancelPending()
        inspector.finishEdits()
        inspector.stopPreviewing()
        let finished = onClose
        onClose = nil
        finished?(returnFocus)
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { fileUndoManager }
}
