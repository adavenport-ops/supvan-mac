// Where SupvanLabels finds its fonts, templates and icons.
//
// SwiftPM's generated Bundle.module looks only at the main bundle's root and the
// build directory, and calls fatalError when neither exists. In a signed .app the
// root can't hold extra files (codesign rejects them), so the app ships the
// resource bundle in Contents/Resources. Look there first, then beside the
// executable (a CLI copied with its bundle), then fall back to Bundle.module.

import Foundation

enum LabelResources {
    static let bundle: Bundle = {
        let names = ["SupvanMac_SupvanLabels.bundle", "SupvanMac_SupvanLabels.resources"]
        let executableDirectory = Bundle.main.executableURL?.deletingLastPathComponent()
        let appResources = executableDirectory.flatMap { directory in
            directory.lastPathComponent == "MacOS" ? directory.deletingLastPathComponent().appendingPathComponent("Resources") : nil
        }
        let dirs = [Bundle.main.resourceURL, appResources, Bundle.main.executableURL?.deletingLastPathComponent(), Bundle.main.bundleURL].compactMap { $0 }
        for d in dirs {
            for n in names {
                let u = d.appendingPathComponent(n)
                if FileManager.default.fileExists(atPath: u.path), let b = Bundle(url: u) { return b }
            }
        }
        return Bundle.module
    }()

    static func url(_ name: String, _ ext: String?, in subdirectory: String) -> URL? {
        bundle.url(forResource: name, withExtension: ext, subdirectory: subdirectory)
    }
}
