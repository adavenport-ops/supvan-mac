#if os(macOS)
import Foundation
import SupvanCore

/// An original file and its relative PNG destination when exporting a folder.
public struct ArtworkFile: Hashable, Sendable {
    public let url: URL
    public let relativePNG: String

    public static let extensions = ImageLoader.imageExtensions.union(["jpg", "jpeg", "heic", "heif"])
    public static func collect(_ inputs: [URL]) throws -> [Self] {
        let fm = FileManager.default
        var files: [Self] = []
        for input in inputs {
            try Task.checkCancellation()
            let root = input.standardizedFileURL
            let values = try root.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true {
                var readError: Error?
                guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                errorHandler: { _, error in readError = error; return false }) else {
                    throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: root.path])
                }
                var children: [Self] = []
                for case let child as URL in walker where extensions.contains(child.pathExtension.lowercased()) {
                    try Task.checkCancellation()
                    guard try child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                    let parts = child.standardizedFileURL.pathComponents.dropFirst(root.pathComponents.count)
                    children.append(Self(url: child, relativePNG: pngName(parts.joined(separator: "/"))))
                }
                if let readError { throw readError }
                files += children.sorted { $0.relativePNG.localizedStandardCompare($1.relativePNG) == .orderedAscending }
            } else {
                guard extensions.contains(root.pathExtension.lowercased()) else {
                    throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSLocalizedDescriptionKey: "Unsupported artwork file: \(root.lastPathComponent)"])
                }
                files.append(Self(url: root, relativePNG: pngName(root.lastPathComponent)))
            }
        }
        guard !files.isEmpty else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "No supported images in the selection."])
        }
        return files
    }

    private static func pngName(_ path: String) -> String { (path as NSString).deletingPathExtension + ".png" }

    /// Narrow artwork is centred on a label at least 5 mm long (room for both profiles' end margins).
    public func prepare(heightDots: Int, mode: ArtworkMode, threshold: UInt8) throws -> Bitmap {
        let b = try ArtworkPreparer.prepare(url, heightDots: heightDots, mode: mode, threshold: threshold)
        return b.width < 5 * dotsPerMM ? b.centred(onWidth: 5 * dotsPerMM, height: b.height) : b
    }
}
#endif
