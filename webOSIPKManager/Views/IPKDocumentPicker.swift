import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Native UIKit document picker wrapper using `asCopy: true`.
/// Copies picked files into a private staging directory synchronously inside the delegate
/// callback so iOS cannot delete them before async processing finishes, and lets SwiftUI
/// dismiss the sheet cleanly with zero stall.
struct IPKDocumentPicker: UIViewControllerRepresentable {
    var allowsMultipleSelection: Bool = true
    var onPick: ([URL]) -> Void
    var onCancel: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // Use `.item` so `.ipk` and extensionless key files like `webos_rsa` are never grayed out.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        let onCancel: () -> Void

        init(onPick: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            let fm = FileManager.default
            let stagingDir = fm.temporaryDirectory.appendingPathComponent("ipk-staging", isDirectory: true)
            try? fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

            var staged: [URL] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }

                let safeName = url.lastPathComponent
                    .replacingOccurrences(of: "/", with: "_")
                let dest = stagingDir.appendingPathComponent("\(UUID().uuidString)__\(safeName)")
                try? fm.removeItem(at: dest)
                if (try? fm.copyItem(at: url, to: dest)) != nil {
                    staged.append(dest)
                } else {
                    staged.append(url)
                }
            }

            DispatchQueue.main.async {
                self.onPick(staged)
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            DispatchQueue.main.async {
                self.onCancel()
            }
        }
    }
}
