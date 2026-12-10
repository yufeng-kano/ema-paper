import SwiftUI

/// The document's Original view (docs/ios-originals.md). Its views live in `Originals/`; the
/// controller is the document's own unless the host passes one, so the Editor's *Show in
/// original* reaches the same one through `OriginalController.of(model)`.
struct OriginalView: View {
    let model: DocumentModel
    var controller: OriginalController?

    var body: some View {
        OriginalPane(model: model, controller: controller ?? .of(model))
    }
}
