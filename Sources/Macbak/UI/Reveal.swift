import AppKit
import SwiftUI

/// Shows a row's path in Finder: a folder of captures opens, so its pictures can be looked through; anything else is only
/// selected in the folder above it.
/// - Important: Finder may write `.DS_Store` into a folder it opens, which changes the folder's modification date: a row
///   whose target is that folder would then be refused at deletion and read as just used. Only the captures' rows, whose
///   judge allows `.DS_Store` and checks each file instead of the folder, may open theirs.
/// - Important: Only Finder's own calls: `NSWorkspace.open` hands a path to whatever program claims it, which on an
///   `.app` launches the app and on a file starts its default program. A folder that turned into something else after the
///   check still only shows in Finder.
enum Reveal {
    enum Action: Equatable { case open, select }

    static func action(for url: URL, opensFolder: Bool) -> Action {
        guard opensFolder else { return .select }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
        guard let values, values.isSymbolicLink != true, values.isDirectory == true, values.isPackage != true else { return .select }
        return .open
    }

    @MainActor static func perform(_ url: URL, opensFolder: Bool = false) {
        switch action(for: url, opensFolder: opensFolder) {
        case .open: NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path(percentEncoded: false))
        case .select: NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}

/// A row's detail with its path as a link to Finder: the segment that is the path becomes the link; a detail without it
/// gets the path on a line of its own.
struct DetailWithPath: View {
    let detail: String
    let location: URL?
    /// Whether the link may open the folder rather than select it (`Reveal`).
    var opensFolder = false

    /// The detail split around the path's segment, or nil when the detail does not name it.
    nonisolated static func split(_ detail: String, path: String) -> (before: String, after: String)? {
        let segments = detail.components(separatedBy: " · ")
        guard let index = segments.firstIndex(of: path) else { return nil }
        let before = segments[..<index].joined(separator: " · ")
        let after = segments[(index + 1)...].joined(separator: " · ")
        return (before.isEmpty ? "" : before + " · ", after.isEmpty ? "" : " · " + after)
    }

    var body: some View {
        if let location {
            let path = ScanSupport.display(location.path(percentEncoded: false), home: FileManager.default.homeDirectoryForCurrentUser)
            if let parts = Self.split(detail, path: path) {
                HStack(spacing: 0) {
                    if !parts.before.isEmpty { Text(parts.before).fixedSize() }
                    link(path)
                    if !parts.after.isEmpty { Text(parts.after).fixedSize() }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            } else {
                if !detail.isEmpty { Text(detail).font(.callout).foregroundStyle(.secondary) }
                link(path).font(.callout)
            }
        } else {
            Text(detail).font(.callout).foregroundStyle(.secondary)
        }
    }

    /// A button, not a link in the text: the row toggles its tick on a tap, and a button takes the click first.
    private func link(_ path: String) -> some View {
        Button { if let location { Reveal.perform(location, opensFolder: opensFolder) } } label: {
            Text(path).lineLimit(1).truncationMode(.middle)
        }
        .buttonStyle(.link)
        .help("Finder에서 보기")
        .accessibilityLabel("\(path) Finder에서 보기")
    }
}
