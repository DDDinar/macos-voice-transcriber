import Foundation

struct TranscriptionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum WhisperModel: String, CaseIterable {
    case small, medium

    static let defaultModel: Self = .medium
    var filename: String { "ggml-\(rawValue)-q8_0.bin" }
    var title: String { "\(rawValue) Q8_0" }
}

struct Segment {
    let start: Int
    let end: Int
    let text: String
}

struct Transcript {
    var segments: [Segment] = []

    var formatted: String {
        var paragraphs: [String] = []
        var line = ""
        var lastEnd = 0
        for segment in segments {
            let pause = segment.start - lastEnd
            if !line.isEmpty && (pause >= 150 || (line.count >= 460 && ".!?…".contains(line.last!))) {
                paragraphs.append(line)
                line = ""
            }
            if !line.isEmpty { line += " " }
            line += segment.text
            lastEnd = segment.end
        }
        if !line.isEmpty { paragraphs.append(line) }
        return paragraphs.joined(separator: "\n\n")
    }

    mutating func receive(_ line: Substring) {
        let fields = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
        guard fields.count == 4, fields[0] == "S", let start = Int(fields[1]), let end = Int(fields[2]) else { return }
        let text = fields[3].trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { segments.append(Segment(start: start, end: end, text: text)) }
    }
}

final class Pipeline: @unchecked Sendable {
    private let lock = NSLock()
    private var child: Process?
    private var cancelled = false

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        if let child, child.isRunning { child.terminate() }
    }

    private func launch(_ process: Process) throws {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { throw CancellationError() }
        try process.run()
        child = process
    }

    private func finish(_ process: Process, failure: String) throws {
        process.waitUntilExit()
        lock.lock()
        defer { lock.unlock() }
        child = nil
        if cancelled { throw CancellationError() }
        if process.terminationStatus != 0 { throw TranscriptionError(failure) }
    }

    func run(file: URL, resources: URL, model: WhisperModel = .defaultModel, boostQuiet: Bool = false, progress: @escaping (Int) -> Void) throws -> Transcript {
        let fm = FileManager.default
        let modelURL = resources.appendingPathComponent(model.filename)
        guard fm.isReadableFile(atPath: modelURL.path) else {
            throw TranscriptionError("В приложении отсутствует модель \(model.title).")
        }
        let work = fm.temporaryDirectory.appendingPathComponent("Transcriber-" + UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        let pcm = work.appendingPathComponent("audio.f32")
        let decoder = Process()
        decoder.executableURL = resources.appendingPathComponent("decoder")
        decoder.arguments = ["-nostdin", "-v", "error", "-i", file.path, "-map", "0:a:0", "-vn",
                             "-ac", "1", "-ar", "16000", "-c:a", "pcm_f32le", "-f", "f32le", pcm.path]
        decoder.standardError = FileHandle.nullDevice
        try launch(decoder)
        try finish(decoder, failure: "Не удалось прочитать аудиодорожку. Проверьте файл и свободное место на диске.")
        do {
            return try recognize(pcm: pcm, resources: resources, modelURL: modelURL, cpu: false, boostQuiet: boostQuiet, progress: progress)
        } catch EngineFailure.retryOnCPU {
            return try recognize(pcm: pcm, resources: resources, modelURL: modelURL, cpu: true, boostQuiet: boostQuiet, progress: progress)
        }
    }

    private enum EngineFailure: Error { case retryOnCPU }

    private func recognize(pcm: URL, resources: URL, modelURL: URL, cpu: Bool, boostQuiet: Bool, progress: (Int) -> Void) throws -> Transcript {
        let engine = Process()
        engine.executableURL = resources.appendingPathComponent("recognize")
        engine.arguments = [modelURL.path, pcm.path]
        if cpu { engine.arguments?.append("--cpu") }
        if boostQuiet { engine.arguments?.append("--boost-quiet") }
        let pipe = Pipe()
        engine.standardOutput = pipe
        engine.standardError = FileHandle.nullDevice
        try launch(engine)
        progress(0)
        var pending = Data()
        var transcript = Transcript()
        let input = pipe.fileHandleForReading
        while true {
            let part = input.availableData
            if part.isEmpty { break }
            pending.append(part)
            while let newline = pending.firstIndex(of: 10) {
                let line = String(decoding: pending[..<newline], as: UTF8.self)
                pending.removeSubrange(...newline)
                if line.hasPrefix("P\t"), let percent = Int(line.dropFirst(2)) {
                    progress(min(100, max(0, percent)))
                } else {
                    transcript.receive(line[...])
                }
            }
        }
        do {
            try finish(engine, failure: "Не удалось распознать аудио с выбранной моделью.")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if !cpu && (engine.terminationReason == .uncaughtSignal || engine.terminationStatus == 5) {
                throw EngineFailure.retryOnCPU
            }
            throw error
        }
        guard !transcript.segments.isEmpty else { throw TranscriptionError("Не удалось разобрать речь в этой записи.") }
        return transcript
    }
}
