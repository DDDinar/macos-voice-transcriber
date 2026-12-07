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
        let modelFilename = "ggml-large-v3-turbo-q8_0.bin"
        let bundledModels = try FileManager.default.contentsOfDirectory(atPath: resources.path)
            .filter { $0.hasPrefix("ggml-") && $0.hasSuffix(".bin") }
        precondition(bundledModels == [modelFilename])
        do {
            _ = try pipeline.run(file: file, resources: resources, progress: { _ in })
            fatalError("Empty file accepted")
        } catch is TranscriptionError { }
        pipeline.cancel()
        do {
            _ = try pipeline.run(file: file, resources: resources, progress: { _ in })
            fatalError("Cancelled job started")
        } catch is CancellationError { }

        // Exercise the file passed to the worker in both GPU and CPU attempts.
        try Data().write(to: directory.appendingPathComponent(modelFilename))
        let decoder = directory.appendingPathComponent("decoder")
        let worker = directory.appendingPathComponent("recognize")
        try "#!/bin/sh\nexit 0\n".write(to: decoder, atomically: true, encoding: .utf8)
        let workerScript = """
        #!/bin/sh
        if [ "$3" != "--cpu" ]; then
            echo "$1" > "$2.model"
            exit 5
        fi
        [ "$(cat "$2.model")" = "$1" ] || exit 4
        printf 'S\\t0\\t1\\t%s\\n' "${1##*/}"
        """
        try workerScript.write(to: worker, atomically: true, encoding: .utf8)
        for tool in [decoder, worker] {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        }
        let turbo = try Pipeline().run(file: file, resources: directory) { _ in }
        precondition(turbo.formatted == modelFilename)

        var transcript = Transcript()
        transcript.receive("S\t0\t50\t Одна фраза.")
        transcript.receive("S\t60\t100\t Продолжение.")
        transcript.receive("S\t360\t400\t После паузы.")
        precondition(transcript.formatted == "Одна фраза. Продолжение.\n\nПосле паузы.")
        print("OK: Finder drop, busy drop, invalid audio, cancellation, Turbo-only bundle and CPU fallback, paragraph formatting")
    }
}
