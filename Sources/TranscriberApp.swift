import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class Editor: ObservableObject {
    @Published var text = ""
    @Published var filename = ""
    @Published var busy = false
    @Published var percent: Int?
    @Published var message = ""
    @Published var copied = false
    @Published var boostQuiet = false
    @Published var model: WhisperModel {
        didSet { UserDefaults.standard.set(model.rawValue, forKey: Self.modelKey) }
    }
    private static let modelKey = "whisperModel"

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.modelKey)
        model = saved.flatMap(WhisperModel.init(rawValue:)) ?? .defaultModel
    }

    private var replyToTermination = false
    private var pipeline: Pipeline?

    func open() {
        let panel = NSOpenPanel()
        panel.title = "Открыть голосовое сообщение"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { start(ImportedFile(url: url)) }
    }

    func start(_ file: ImportedFile) {
        guard !busy, let resources = Bundle.main.resourceURL else { file.cleanUp(); return }
        busy = true
        percent = nil
        message = ""
        copied = false
        let job = Pipeline()
        pipeline = job
        let selectedModel = model
        let boost = boostQuiet
        Task { [self] in
            let securityAccess = file.url.startAccessingSecurityScopedResource()
            defer {
                if securityAccess { file.url.stopAccessingSecurityScopedResource() }
                file.cleanUp()
                busy = false
                pipeline = nil
                if replyToTermination { NSApp.reply(toApplicationShouldTerminate: true) }
            }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try job.run(file: file.url, resources: resources, model: selectedModel, boostQuiet: boost) { value in
                        DispatchQueue.main.async { [weak self] in
                            if self?.pipeline === job { self?.percent = value }
                        }
                    }
                }.value
                text = result.formatted
                filename = file.url.lastPathComponent
            } catch is CancellationError {
                message = "Распознавание отменено."
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func cancel() { pipeline?.cancel() }
    func prepareToQuit() -> NSApplication.TerminateReply {
        guard busy else { return .terminateNow }
        replyToTermination = true
        cancel()
        return .terminateLater
    }

    func copy() {
        let board = NSPasteboard.general
        board.clearContents()
        copied = board.setString(text, forType: .string)
    }
}

struct WorkspaceView: View {
    @ObservedObject var editor: Editor
    @State private var hovering = false
    private let accent = Color(red: 0.13, green: 0.48, blue: 0.43)

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: "waveform").font(.title2).foregroundStyle(accent)
                Text("Расшифровка").font(.title.bold())
                Spacer()
                Label("Локально · Русский", systemImage: "lock").font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                HStack(spacing: 16) {
                    Image(systemName: editor.busy ? "waveform" : "arrow.down.doc").font(.system(size: 28)).foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(editor.busy ? progressTitle : "Перетащите голосовое сообщение").font(.headline)
                        if editor.busy {
                            if let percent = editor.percent { ProgressView(value: Double(percent), total: 100).tint(accent) }
                            else { Text("Подготовка аудио…").foregroundStyle(.secondary) }
                        } else {
                            Text("Из Telegram или Finder").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .overlay(DropArea(enabled: !editor.busy, hover: { hovering = $0 }, receive: editor.start, fail: { editor.message = $0 }))
                if editor.busy { Button("Отменить") { editor.cancel() } }
                else { Button("Выбрать файл…") { editor.open() }.keyboardShortcut("o") }
            }
            .frame(height: 44)
            .padding(18)
            .background(accent.opacity(hovering ? 0.15 : 0.055), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(accent.opacity(hovering ? 1 : 0.35), style: StrokeStyle(lineWidth: 1.3, dash: [5,4])))
            HStack(spacing: 20) {
                Picker("Модель", selection: $editor.model) {
                    ForEach(WhisperModel.allCases, id: \.self) { model in
                        Text(model.title).tag(model)
                    }
                }
                .fixedSize()
                Toggle("Усилить тихую речь", isOn: $editor.boostQuiet)
                    .toggleStyle(.checkbox)
                    .help("Умеренно повысить громкость тихих участков при следующем распознавании.")
            }
            .disabled(editor.busy)
            if !editor.message.isEmpty { Text(editor.message).foregroundStyle(.secondary).textSelection(.enabled) }
            HStack {
                Text("Текст").font(.headline)
                if !editor.filename.isEmpty { Text(editor.filename).font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary) }
                Spacer()
                Button { editor.copy() } label: {
                    Label(editor.copied ? "Скопировано" : "Скопировать", systemImage: editor.copied ? "checkmark" : "doc.on.doc")
                }.disabled(editor.text.isEmpty).keyboardShortcut("c", modifiers: [.command, .shift])
            }
            TextEditor(text: $editor.text)
                .font(.system(size: 16)).lineSpacing(4).scrollContentBackground(.hidden)
                .padding(10).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(.quaternary))
                .disabled(editor.busy)
                .accessibilityLabel("Текст расшифровки")
                .onChange(of: editor.text) { _, _ in editor.copied = false }
        }
        .padding(24).frame(minWidth: 560, minHeight: 420)

    }

    private var progressTitle: String {
        if let percent = editor.percent { return "Распознавание · \(percent) %" }
        return "Чтение файла"
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let editor = Editor()
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { editor.prepareToQuit() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct TranscriberApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Расшифровка", id: "main") {
            WorkspaceView(editor: delegate.editor)
                .onOpenURL { url in if url.isFileURL { delegate.editor.start(ImportedFile(url: url)) } }
        }
        .defaultSize(width: 720, height: 560)
    }
}
