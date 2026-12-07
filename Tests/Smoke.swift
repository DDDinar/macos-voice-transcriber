import AppKit
import Foundation

// Run on macOS with a signed local build. Fixtures stay in the temporary directory.
@main
struct Smoke {
    @MainActor static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Тест с пробелами.ogg")
        try Data().write(to: file)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        precondition(board.writeObjects([file as NSURL]))
        let destination = DropArea.Destination()
        var received: URL?
        destination.configuration = DropArea(enabled: true, hover: { _ in },
                                              receive: { received = $0.url }, fail: { fatalError($0) })
        precondition(destination.receiveDrop(from: board))
        precondition(received?.standardizedFileURL == file.standardizedFileURL)
        destination.configuration?.enabled = false
        precondition(!destination.receiveDrop(from: board))

        let pipeline = Pipeline()
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let resources = root.appendingPathComponent("dist/Transcriber.app/Contents/Resources")
        do {
            _ = try pipeline.run(file: file, resources: resources, progress: { _ in })
            fatalError("Empty file accepted")
        } catch is TranscriptionError { }
        pipeline.cancel()
        do {
            _ = try pipeline.run(file: file, resources: resources, progress: { _ in })
            fatalError("Cancelled job started")
        } catch is CancellationError { }

        var transcript = Transcript()
        transcript.receive("S\t0\t50\t Одна фраза.")
        transcript.receive("S\t60\t100\t Продолжение.")
        transcript.receive("S\t360\t400\t После паузы.")
        precondition(transcript.formatted == "Одна фраза. Продолжение.\n\nПосле паузы.")
        print("OK: Finder drop, busy drop, invalid audio, cancellation, paragraph formatting")
    }
}
