#if os(macOS)
import SwiftUI

struct SupvanPrintApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Supvan Print") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Add Images…") { model.openPanel() }.keyboardShortcut("o")
            }
        }
    }
}

SupvanPrintApp.main()
#else
print("SupvanPrintApp needs macOS.")
#endif
