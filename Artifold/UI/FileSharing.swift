import UIKit

/// Hands files (page downloads, sheet exports) to the system share sheet.
@MainActor
enum FileSharing {
    nonisolated private static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Shared", isDirectory: true) }

    /// A fresh folder per file, so names from pages never collide or overwrite.
    /// Earlier files go now, not when their sheet closes: Save to Files and Copy read the file lazily.
    nonisolated static func destination(for suggestedName: String) throws -> URL {
        try? FileManager.default.removeItem(at: root)
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(fileName(suggestedName))
    }

    /// The last path part only, capped at 120 UTF-8 bytes (file systems refuse names over 255) with the extension kept.
    nonisolated private static func fileName(_ suggested: String) -> String {
        let name = (suggested as NSString).lastPathComponent
        guard !["", ".", "..", "/"].contains(name) else { return "download" }
        let ext = (name as NSString).pathExtension
        let suffix = ext.isEmpty || ext.utf8.count > 16 ? "" : "." + ext
        var base = suffix.isEmpty ? name : (name as NSString).deletingPathExtension
        while base.utf8.count + suffix.utf8.count > 120 { base.removeLast() }
        return base.isEmpty ? "download" + suffix : base + suffix
    }

    /// Deletes the file's own folder, made by `destination(for:)`.
    nonisolated static func discard(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    static func share(data: Data, named name: String) throws {
        let url = try destination(for: name)
        do { try data.write(to: url) } catch { discard(url); throw error }
        share(url)
    }

    /// `onDone` runs once the sheet is gone (or could not be shown).
    static func share(_ file: URL, onDone: @escaping () -> Void = {}) {
        guard let top = topController() else { discard(file); return onDone() }
        let vc = ShareController(activityItems: [file], applicationActivities: nil)
        vc.onDismiss = onDone
        // iPad shows the share sheet as a popover, which needs an anchor.
        vc.popoverPresentationController?.sourceView = top.view
        vc.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
        vc.popoverPresentationController?.permittedArrowDirections = []
        present(vc, on: top) { discard(file); onDone() }
    }

    static func showError(_ message: String, title: String = "Couldn't save the file", onDone: @escaping () -> Void = {}) {
        guard let top = topController() else { return onDone() }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in onDone() })
        present(alert, on: top, failed: onDone)
    }

    /// UIKit drops a presentation silently (e.g. mid-transition); then its dismiss callback never comes.
    private static func present(_ vc: UIViewController, on top: UIViewController, failed: @escaping () -> Void) {
        var shown = false
        // The completion only runs if the presentation happened; it can start late (the share sheet loads first).
        top.present(vc, animated: true) { shown = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if !shown { failed() } }
    }

    private static func topController() -> UIViewController? {
        var top = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}

/// `completionWithItemsHandler` also fires for a failed or cancelled action while the sheet stays up, so watch the dismissal itself.
private final class ShareController: UIActivityViewController {
    var onDismiss: () -> Void = {}

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { onDismiss(); onDismiss = {} }
    }
}
