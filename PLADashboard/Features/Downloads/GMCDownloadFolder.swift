import AppKit

@MainActor
enum GMCDownloadFolder {
    private static let bookmarkKey = "gmcSafariDownloadFolder"

    struct Access {
        let url: URL
        let isSecurityScoped: Bool

        func stop() {
            if isSecurityScoped { url.stopAccessingSecurityScopedResource() }
        }
    }

    static func access() async throws -> Access {
        if let folder = try? savedFolder() {
            let scoped = folder.startAccessingSecurityScopedResource()
            if scoped, (try? checkReadable(folder)) != nil {
                return Access(url: folder, isSecurityScoped: true)
            }
            if scoped { folder.stopAccessingSecurityScopedResource() }
        } else if let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first,
                  (try? checkReadable(folder)) != nil {
            return Access(url: folder, isSecurityScoped: false)
        }

        let folder = try await choose()
        let scoped = folder.startAccessingSecurityScopedResource()
        do {
            try checkReadable(folder)
            return Access(url: folder, isSecurityScoped: scoped)
        } catch {
            if scoped { folder.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    @discardableResult
    static func choose() async throws -> URL {
        let panel = NSOpenPanel()
        panel.title = "授权访问 Safari 下载文件夹"
        panel.message = "请选择 Safari → 设置 → 通用中设置的文件下载位置。应用会读取并清理成功导入的 GMC 文件。"
        panel.prompt = "授权访问"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = (try? savedFolder()) ?? NSHomeDirectoryForUser(NSUserName()).map {
            URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("Downloads", isDirectory: true)
        }

        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        try Task.checkCancellation()
        guard response == .OK, let folder = panel.url else { throw CancellationError() }

        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        try checkReadable(folder)
        do {
            let bookmark = try folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
            return try savedFolder() ?? folder
        } catch {
            throw GMCProductSyncError.unavailable("无法保存 Safari 下载文件夹的授权。请重新选择文件夹。")
        }
    }

    private static func savedFolder() throws -> URL? {
        guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        let folder = try URL(
            resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
            relativeTo: nil, bookmarkDataIsStale: &stale
        )
        return stale ? nil : folder
    }

    private static func checkReadable(_ folder: URL) throws {
        do {
            _ = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        } catch {
            throw GMCProductSyncError.unavailable("无法读取「\(folder.lastPathComponent)」。请选择 Safari 当前使用的下载文件夹并授权访问。")
        }
    }
}
