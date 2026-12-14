import AppKit

extension BrowserViewController {
    private struct InstallTarget {
        let source: URL
        let revision: Int
        let mode: BrowserViewMode
    }

    func addAppInstallation(to menu: NSMenu, selection: [FileEntry]) {
        guard let source = installableApp(in: selection) else { return }
        let item = NSMenuItem(title: String(localized: "Install App", comment: "File context menu: copy an app bundle to /Applications"),
                              action: #selector(installApp(_:)), keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: "arrow.down.app", accessibilityDescription: nil)
        item.representedObject = InstallTarget(source: source, revision: navigationRevision, mode: effectiveMode)
        menu.insertItem(item, at: 1)
    }

    private func installableApp(in selection: [FileEntry]) -> URL? {
        guard selection.count == 1, let entry = selection.first, entry.url.isFileURL,
              entry.isDirectory, entry.isPackage, !entry.isSymlink, !entry.isVolume,
              entry.url.pathExtension.lowercased() == "app", !isReadOnlyCopy(entry.url),
              !Trash.isInTrash(entry.url) else { return nil }
        let installed = applicationFolders.installed.lexicallyStandardized.path
        let system = applicationFolders.system.lexicallyStandardized.path
        guard !entry.locationKey.hasPrefix(installed + "/"), !entry.locationKey.hasPrefix(system + "/") else { return nil }
        return entry.url
    }

    func canInstallApp(_ item: NSMenuItem) -> Bool {
        guard item.target === self, let target = item.representedObject as? InstallTarget else { return false }
        return canInstallApp(target)
    }

    private func canInstallApp(_ target: InstallTarget) -> Bool {
        target.revision == navigationRevision && target.mode == effectiveMode && !isEditingText && !isLoadingFolder
            && installableApp(in: selectedEntries) == target.source
    }

    @objc func installApp(_ sender: NSMenuItem) {
        guard canInstallApp(sender), let target = sender.representedObject as? InstallTarget else { return }
        let folder = applicationFolders.installed.lexicallyStandardized
        let source = target.source.lexicallyStandardized
        fetches.afterReading({ Self.installationIdentity(of: source, into: folder) }) { [weak self] identity in
            guard let self, canInstallApp(target) else { return }
            guard let identity else { return Sounds.beep() }
            let destination = folder.appending(path: source.lastPathComponent)
            services.files.transfers.enqueue(moves: [TransferMove(from: source, to: destination)], destination: folder,
                mode: .copy, undo: undoManager, conflicts: .sheet(for: view.window, requiresWindow: true),
                expected: [source.path: identity])
        }
    }

    private nonisolated static func installationIdentity(of source: URL, into folder: URL) -> FileIdentity? {
        var sourceInfo = stat(), folderInfo = stat()
        guard lstat(source.path, &sourceInfo) == 0, sourceInfo.st_mode & S_IFMT == S_IFDIR,
              lstat(folder.path, &folderInfo) == 0, folderInfo.st_mode & S_IFMT == S_IFDIR,
              !TransferJob.isInside(source.path, folder.path) else { return nil }
        return FileIdentity.from(sourceInfo)
    }
}
