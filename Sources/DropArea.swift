import AppKit
import SwiftUI

struct ImportedFile {
    let url: URL
    var temporaryDirectory: URL?
    func cleanUp() {
        if let temporaryDirectory { try? FileManager.default.removeItem(at: temporaryDirectory) }
    }
}

// AppKit handles both Finder URLs and files a messenger materializes only after the drop.
struct DropArea: NSViewRepresentable {
    var enabled: Bool
    var hover: (Bool) -> Void
    var receive: (ImportedFile) -> Void
    var fail: (String) -> Void

    func makeNSView(context: Context) -> Destination { Destination() }
    func updateNSView(_ view: Destination, context: Context) { view.configuration = self }

    final class Destination: NSView {
        var configuration: DropArea?
        override init(frame: NSRect) {
            super.init(frame: frame)
            registerForDraggedTypes([.fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType")] +
                                    NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        }
        required init?(coder: NSCoder) { fatalError() }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard configuration?.enabled == true else { return [] }
            configuration?.hover(true)
            return .copy
        }
        override func draggingExited(_ sender: NSDraggingInfo?) { configuration?.hover(false) }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            configuration?.hover(false)
            return receiveDrop(from: sender.draggingPasteboard)
        }
        func receiveDrop(from board: NSPasteboard) -> Bool {
            guard let config = configuration, config.enabled else { return false }
            if let url = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first {
                config.receive(ImportedFile(url: url))
                return true
            }
            if let path = (board.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String])?.first {
                config.receive(ImportedFile(url: URL(fileURLWithPath: path)))
                return true
            }
            guard let promise = board.readObjects(forClasses: [NSFilePromiseReceiver.self])?.first as? NSFilePromiseReceiver else {
                return false
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("VoiceDrop-" + UUID().uuidString)
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
            catch { config.fail(error.localizedDescription); return false }
            promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { url, error in
                if let error {
                    try? FileManager.default.removeItem(at: folder)
                    config.fail(error.localizedDescription)
                } else {
                    config.receive(ImportedFile(url: url, temporaryDirectory: folder))
                }
            }
            return true
        }
    }
}
