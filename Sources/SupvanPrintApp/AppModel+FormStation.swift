#if os(macOS)
import Foundation

extension AppModel {
    /// Open the locked Fill and Print Form, optionally on one template (`my:<slug>` or an example id).
    func openFormStation(template reference: String? = nil) {
        formStationRoute = FormStationRoute(kind: .fill(reference: reference))
        showWorkspace(workspacePage)
    }

    func openPatchPanelStrip() {
        formStationRoute = FormStationRoute(kind: .patchStrip)
        showWorkspace(workspacePage)
    }

    /// The route to change a template's layout: the Designer, never the form.
    func editFormStationOriginal(_ reference: String) {
        formStationRoute = nil
        pendingTemplate = reference
        showWorkspace(.designer)
    }
}
#endif
