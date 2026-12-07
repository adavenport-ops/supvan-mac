#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac

/// Offline export. Publish the whole batch together and refuse to overwrite a destination.
func exportArtwork(_ o: Options) throws {
    guard !o.paths.isEmpty, let out = o.out else { fail("prepare needs images or a folder and --out <new-folder>") }
    let modeName = (o.artworkMode ?? "illustration").lowercased()
    let mode: ArtworkMode
    if modeName == "outline" {
        mode = .silhouette
    } else if let parsed = ArtworkMode(rawValue: modeName) {
        mode = parsed
    } else {
        fail("--mode is illustration, photo or silhouette")
    }
    let height = o.artworkHeight ?? 11
    guard (1...12).contains(height) else { fail("--height-mm is 1–12") }
    let fm = FileManager.default
    let dest = URL(fileURLWithPath: (out as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
    guard !fm.fileExists(atPath: dest.path) else { fail("choose a new output folder; \(dest.path) already exists") }
    let inputs = o.paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    let files = try ArtworkFile.collect(inputs)
    let parent = dest.deletingLastPathComponent()
    let staging = parent.appendingPathComponent(".supvan-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: staging, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: staging) }
    for file in files {
        let dots = try file.prepare(heightDots: height * dotsPerMM, mode: mode, threshold: o.threshold)
        let target = staging.appendingPathComponent(file.relativePNG)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PNG.encode(dots).write(to: target, options: .withoutOverwriting)
        print("\(file.relativePNG): \(dots.width) x \(dots.height) dots, \(LabelLayout.lengthMM(forWidth: dots.width)) mm")
    }
    try fm.moveItem(at: staging, to: dest)
    print("Prepared \(files.count) image(s) in \(dest.path)")
}
#endif
