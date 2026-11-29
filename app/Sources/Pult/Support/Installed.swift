import AppKit

enum InstalledError: Error {
    case notApplication
}

/// The applications on this Mac, with their icons.
///
/// Reading the disk and every Info.plist is not something a view body can do,
/// so the list is built once on demand and held.
@MainActor
final class Installed: ObservableObject {
    static let shared = Installed()
    private static let additionalAppsKey = "applicationPicker.additionalApps"

    struct App: Identifiable, Hashable {
        let name: String
        let bundleID: String
        let url: URL
        var id: String { bundleID }
    }

    @Published private(set) var apps: [App] = []
    private var loading = false

    /// Where key icons taken from application bundles are kept, so the daemon
    /// can read them back as ordinary image files.
    static var iconDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appending(path: ".config/pult/icons", directoryHint: .isDirectory)
    }

    func load() {
        guard apps.isEmpty, !loading else { return }
        loading = true
        let additionalAppsKey = Self.additionalAppsKey

        Task.detached(priority: .userInitiated) {
            let paths = UserDefaults.standard.stringArray(forKey: additionalAppsKey) ?? []
            let found = Installed.scan(additionalPaths: paths)
            await MainActor.run {
                self.apps = Self.sorted(Array(Dictionary(
                    (self.apps + found).map { ($0.bundleID, $0) },
                    uniquingKeysWith: { _, latest in latest }
                ).values))
                self.loading = false
            }
        }
    }

    private nonisolated static func scan(additionalPaths: [String]) -> [App] {
        var roots = [
            "/Applications",
            "/System/Applications",
            "/System/Library/CoreServices/Applications",
            NSHomeDirectory() + "/Applications",
        ].map { URL(fileURLWithPath: $0, isDirectory: true) }
        roots.append(contentsOf: steamLibraryRoots())

        var found: [String: App] = [:]
        let manager = FileManager.default

        for root in roots {
            guard let enumerator = manager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isAliasFileKey],
                options: [.skipsPackageDescendants]
            ) else { continue }

            for case let candidate as URL in enumerator {
                if isApplicationCandidate(candidate) {
                    if let app = try? read(candidate) { found[app.bundleID] = app }
                    enumerator.skipDescendants()
                }
            }
        }

        for path in additionalPaths {
            if let app = try? read(URL(fileURLWithPath: path)) {
                found[app.bundleID] = app
            }
        }

        return sorted(Array(found.values))
    }

    private nonisolated static func steamLibraryRoots() -> [URL] {
        let steam = URL(fileURLWithPath: NSHomeDirectory())
            .appending(
                path: "Library/Application Support/Steam",
                directoryHint: .isDirectory
            )
        let steamApps = steam.appending(path: "steamapps", directoryHint: .isDirectory)
        var roots = [steamApps.appending(path: "common", directoryHint: .isDirectory)]
        let libraryFolders = steamApps.appending(path: "libraryfolders.vdf")

        guard let contents = try? String(contentsOf: libraryFolders, encoding: .utf8),
              let expression = try? NSRegularExpression(pattern: #""path"\s+"([^"]+)""#)
        else { return roots }

        let fullRange = NSRange(contents.startIndex..., in: contents)
        for match in expression.matches(in: contents, range: fullRange) {
            guard let range = Range(match.range(at: 1), in: contents) else { continue }
            let path = contents[range].replacingOccurrences(of: "\\\\", with: "\\")
            roots.append(
                URL(fileURLWithPath: path, isDirectory: true)
                    .appending(path: "steamapps/common", directoryHint: .isDirectory)
            )
        }
        return roots
    }

    private nonisolated static func isApplicationCandidate(_ url: URL) -> Bool {
        if url.pathExtension == "app" { return true }
        return (try? url.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile) == true
    }

    private nonisolated static func read(_ url: URL) throws -> App {
        let alias = try url.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile ?? false
        let resolvedURL = alias
            ? try URL(resolvingAliasFileAt: url, options: [.withoutUI])
            : url.resolvingSymlinksInPath()

        guard let bundle = Bundle(url: resolvedURL),
              let id = bundle.bundleIdentifier
        else { throw InstalledError.notApplication }

        let localizedName = bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String
        let displayName = bundle.infoDictionary?["CFBundleDisplayName"] as? String
        let bundleName = bundle.infoDictionary?["CFBundleName"] as? String
        let fallbackName = resolvedURL.deletingPathExtension().lastPathComponent
        let name = localizedName ?? displayName ?? bundleName ?? fallbackName

        return App(name: name, bundleID: id, url: resolvedURL)
    }

    private nonisolated static func sorted(_ apps: [App]) -> [App] {
        apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    @discardableResult
    func add(_ url: URL) throws -> App {
        let app = try Self.read(url)
        var paths = UserDefaults.standard.stringArray(forKey: Self.additionalAppsKey) ?? []
        paths.removeAll { $0 == app.url.path }
        paths.append(app.url.path)
        UserDefaults.standard.set(paths, forKey: Self.additionalAppsKey)

        apps = Self.sorted(
            Array(Dictionary(
                (apps + [app]).map { ($0.bundleID, $0) },
                uniquingKeysWith: { _, latest in latest }
            ).values)
        )
        return app
    }

    func icon(for app: App) -> NSImage {
        NSWorkspace.shared.icon(forFile: app.url.path)
    }

    /// Writes an application's icon out as a PNG the daemon can draw on a key,
    /// and returns the path to put in the key's `icon`.
    func exportIcon(for app: App) -> String? {
        let directory = Self.iconDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let destination = directory.appending(path: "\(app.bundleID).png")
        let image = icon(for: app)

        // 256 is plenty: the key is 60 px, and the daemon scales it down.
        let side = 256
        guard let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }

        representation.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: representation)
        image.draw(
            in: NSRect(x: 0, y: 0, width: side, height: side),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
        NSGraphicsContext.restoreGraphicsState()

        guard let data = representation.representation(using: .png, properties: [:]) else {
            return nil
        }
        do {
            try data.write(to: destination)
        } catch {
            return nil
        }
        return destination.path
    }
}
