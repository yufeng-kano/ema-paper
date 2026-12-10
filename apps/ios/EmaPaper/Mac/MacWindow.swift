import SwiftUI
import UIKit

extension View {
    /// The Mac window's own settings (docs/mac.md § The Mac shell): its minimum size and the
    /// unified toolbar. Nothing on an iPhone or an iPad.
    func macWindow(minWidth: CGFloat = 900, minHeight: CGFloat = 600) -> some View {
        #if targetEnvironment(macCatalyst)
        frame(minWidth: minWidth, minHeight: minHeight)
            .background(WindowConfigurator(minimumSize: CGSize(width: minWidth, height: minHeight)))
        #else
        self
        #endif
    }
}

#if targetEnvironment(macCatalyst)
/// Reaches the window scene once the view is in a window: the scene's size restriction is
/// what keeps the window from shrinking past its minimum, and its titlebar is where
/// Catalyst sets the toolbar's style (SwiftUI's `windowToolbarStyle` is the Mac's alone).
private struct WindowConfigurator: UIViewRepresentable {
    let minimumSize: CGSize

    func makeUIView(context: Context) -> ConfiguringView {
        let view = ConfiguringView()
        view.minimumSize = minimumSize
        return view
    }

    func updateUIView(_ view: ConfiguringView, context: Context) {
        view.minimumSize = minimumSize
        view.configure()
    }

    final class ConfiguringView: UIView {
        var minimumSize: CGSize = .zero

        override func didMoveToWindow() {
            super.didMoveToWindow()
            configure()
        }

        func configure() {
            guard let scene = window?.windowScene else { return }
            scene.sizeRestrictions?.minimumSize = minimumSize
            if let titlebar = scene.titlebar {
                titlebar.toolbarStyle = .unified
                titlebar.titleVisibility = .visible
            }
        }
    }
}
#endif

#if targetEnvironment(macCatalyst)
/// Takes Catalyst's document items (Duplicate, Move, Rename, Export As) out of the File
/// menu: the library has no open document for them, and Edit holds the library's own
/// Rename and Duplicate (docs/mac.md § The Mac shell).
final class MacAppDelegate: UIResponder, UIApplicationDelegate {
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        builder.remove(menu: .document)
    }
}
#endif
