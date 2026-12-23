import SwiftUI
import UIKit

/// The signed shortcut file, wrapped so a sheet can present it.
struct ShortcutFile: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// Hands the shortcut file to whatever can take it — Shortcuts, then Files or AirDrop. The import
/// URL scheme takes iCloud links only and answers “invalid URL” for this iPhone's own address, so
/// the file itself is what the owner opens.
struct ShortcutHandoff: UIViewControllerRepresentable {
    let file: ShortcutFile

    func makeUIViewController(context: Context) -> UIViewController {
        Handoff(url: file.url)
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}

    private final class Handoff: UIViewController, UIDocumentInteractionControllerDelegate {
        private let url: URL
        private lazy var interaction = UIDocumentInteractionController(url: url)

        init(url: URL) {
            self.url = url
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            interaction.delegate = self
            // Shortcuts is registered for .shortcut files; nothing registered means a share sheet,
            // whose Save to Files leaves the file in Files for the owner to tap.
            if !interaction.presentOpenInMenu(from: view.bounds, in: view, animated: true) {
                let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                share.completionWithItemsHandler = { [weak self] _, _, _, _ in
                    self?.dismiss(animated: true)
                }
                present(share, animated: true)
            }
        }

        func documentInteractionControllerDidDismissOpenInMenu(_ controller: UIDocumentInteractionController) {
            dismiss(animated: true)
        }

        func documentInteractionControllerDidDismissOptionsMenu(_ controller: UIDocumentInteractionController) {
            dismiss(animated: true)
        }
    }
}
