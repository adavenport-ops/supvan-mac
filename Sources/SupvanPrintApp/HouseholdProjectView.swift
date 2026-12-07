#if os(macOS)
import SupvanLabels
import SwiftUI

struct HouseholdProjectView: View {
    @EnvironmentObject var app: AppModel
    @State private var project = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("What are you organising? Try desk cables or moving boxes", text: $project)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("What are you organising?")
            let empty = project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let choices = empty ? Array(ProjectSuggestion.catalogue.prefix(3)) : ProjectSuggestion.matching(project)
            ForEach(choices) { choice in
                Button { app.openFormStation(template: choice.id) } label: {
                    HStack(spacing: 10) {
                        if let icon = iconBitmap(choice.iconID, size: 24) {
                            Image(nsImage: nsImage(icon)).renderingMode(.template).accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(choice.title).font(.body.weight(.medium))
                            Text(choice.use).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
                    }.padding(.vertical, 4).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if choices.isEmpty {
                Button("Browse all label forms…") { app.openFormStation() }
            }
        }.frame(maxWidth: 560, alignment: .leading)
    }
}
#endif
