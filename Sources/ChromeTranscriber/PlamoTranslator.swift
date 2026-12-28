import AppKit
import CryptoKit
import Foundation
import llama

/// PLaMo 3 Translate (Preferred Networks) model files that the app can use.
/// The model has its own license (PLaMo Community License), so it is never bundled.
enum PlamoModel: String, Sendable {
    case translate2B
    case translate8B

    private var repo: String {
        switch self {
        case .translate2B: return "pfnet/plamo-3-translate-2b-GGUF"
        case .translate8B: return "pfnet/plamo-3-translate-8b-GGUF"
        }
    }

    /// Pinned so that the file always matches `sha256`
    private var revision: String {
        switch self {
        case .translate2B: return "784723518cc5a92bdca184a79b4b9934c9543b2d"
        case .translate8B: return "ac627e5679d01c716bddea731fa310a1b57f1d43"
        }
    }

    var fileName: String {
        switch self {
        case .translate2B: return "plamo-3-translate-2b-Q4_K_M.gguf"
        case .translate8B: return "plamo-3-translate-8b-Q4_K_M.gguf"
        }
    }

    var sha256: String {
        switch self {
        case .translate2B: return "1ffd9073afcc70e35ccc942428aa2b73d7aa2b9ea779bf504b775369e0276c13"
        case .translate8B: return "94e5d3f91b421f7c8900ddaac27b11a19f7441426c954bbb25a2fd60a1640187"
        }
    }

    var url: URL {
        URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(fileName)")!
    }
}

enum PlamoError: LocalizedError {
    case downloadFailed(Int)
    case checksumMismatch
    case loadFailed
    case textTooLong
    case generationFailed

    var errorDescription: String? {
        switch self {
        case .downloadFailed(let status): return "モデルをダウンロードできませんでした（HTTP \(status)）"
        case .checksumMismatch: return "ダウンロードしたモデルが壊れています。もう一度お試しください"
        case .loadFailed: return "PLaMo を読み込めませんでした"
        case .textTooLong: return "文が長すぎます"
        case .generationFailed: return "PLaMo の処理に失敗しました"
        }
    }
}

/// Runs PLaMo 3 Translate on this Mac through llama.cpp (Metal).
/// The only network access is the model download from Hugging Face on first use.
///
/// llama.cpp contexts are not thread-safe, so every pointer is touched only on `queue`.
final class PlamoTranslator: @unchecked Sendable {
    /// An earlier line and its translation, given to the model as context
    struct Pair: Sendable {
        let source: String
        let translation: String
    }

    private static let contextTokens: UInt32 = 4096
    private static let maxOutputTokens = 512

    private let queue = DispatchQueue(label: "ChromeTranscriber.plamo", qos: .userInitiated)
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var batch: OpaquePointer?
    private var sampler: UnsafeMutablePointer<llama_sampler>?
    private var stopTokens: Set<llama_token> = []
    private var terminationObserver: NSObjectProtocol?

    private init() {}

    deinit {
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        // The last reference may go away on `queue` itself, so do not use queue.sync here.
        // Nothing else can be using the pointers any more.
        freeAll()
    }

    /// Downloads the model if it is not on disk yet, then loads it.
    /// - Parameter progress: download progress from 0 to 1. Not called when the file is already on disk.
    static func load(_ model: PlamoModel, progress: @escaping @Sendable (Double) -> Void) async throws -> PlamoTranslator {
        let file = try await PlamoModelStore.file(for: model, progress: progress)
        try Task.checkCancellation()
        let translator = PlamoTranslator()
        // llama.cpp aborts the process if Metal resources are still alive when it exits.
        // Registered before loading, so that quitting while the model loads is covered too.
        translator.terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [weak translator] _ in
            guard let translator else { return }
            translator.queue.sync { translator.freeAll() }
        }
        try await translator.run { try translator.open(file) }
        return translator
    }

    /// - Parameters:
    ///   - source: language code such as "en". nil lets the model detect the language.
    ///   - target: language code such as "ja" or "zh-Hans".
    ///   - history: earlier lines in order, so that wording stays consistent.
    func translate(_ text: String, from source: String?, to target: String, history: [Pair]) async throws -> String {
        try await run { [self] in
            try generate(prompt: promptTokens(text, from: source, to: target, history: history))
        }
    }

    // MARK: - On `queue`

    private func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: body)) }
        }
    }

    private func open(_ file: URL) throws {
        llama_log_set({ _, _, _ in }, nil)
        llama_backend_init()

        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = -1
        model = llama_model_load_from_file(file.path, modelParams)
        guard let model else { throw PlamoError.loadFailed }

        var contextParams = llama_context_default_params()
        contextParams.n_ctx = Self.contextTokens
        contextParams.n_batch = Self.contextTokens
        // With everything on the GPU, more polling CPU threads only slow decoding down
        contextParams.n_threads = 2
        contextParams.n_threads_batch = 2
        context = llama_init_from_model(model, contextParams)
        guard let context else { throw PlamoError.loadFailed }

        batch = llama_batch_ext_init(context)
        sampler = llama_sampler_init_greedy()
        guard batch != nil, sampler != nil else { throw PlamoError.loadFailed }
        stopTokens = Set(tokenize("<|plamo:tag|><|plamo:bos|>", special: true))
    }

    private func freeAll() {
        if let sampler { llama_sampler_free(sampler) }
        if let batch { llama_batch_ext_free(batch) }
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        sampler = nil
        batch = nil
        context = nil
        model = nil
    }

    /// Builds the PFML3 prompt described in the model card. The transcript is tokenized
    /// separately from the control tokens, so text that looks like a control token stays plain text.
    private func promptTokens(_ text: String, from source: String?, to target: String, history: [Pair]) -> [llama_token] {
        let sourceTag = source.map { "<|plamo:key|>lang<|plamo:val|>\($0.lowercased())" } ?? ""
        let input = "<|plamo:tag|>input\(sourceTag)<|plamo:msg|>"
        let output = "<|plamo:tag|>output<|plamo:key|>lang<|plamo:val|>\(target.lowercased())<|plamo:msg|>"

        var tokens = tokenize("<|plamo:tag|>dataset<|plamo:msg|>translation", special: true, addBOS: true)
        for pair in history {
            tokens += tokenize(input, special: true) + tokenize(pair.source, special: false)
            tokens += tokenize(output, special: true) + tokenize(pair.translation, special: false)
        }
        tokens += tokenize(input, special: true) + tokenize(text, special: false)
        tokens += tokenize(output, special: true)
        return tokens
    }

    private func tokenize(_ text: String, special: Bool, addBOS: Bool = false) -> [llama_token] {
        guard let model else { return [] }
        let vocab = llama_model_get_vocab(model)
        let length = Int32(text.utf8.count)
        // A token never covers less than one byte; the extra room is for BOS
        var tokens = [llama_token](repeating: 0, count: text.utf8.count + 8)
        let count = llama_tokenize(vocab, text, length, &tokens, Int32(tokens.count), addBOS, special)
        return count > 0 ? Array(tokens.prefix(Int(count))) : []
    }

    private func generate(prompt: [llama_token]) throws -> String {
        guard let model, let context, let sampler else { throw PlamoError.generationFailed }
        guard prompt.count + Self.maxOutputTokens <= Int(Self.contextTokens) else { throw PlamoError.textTooLong }
        let vocab = llama_model_get_vocab(model)
        llama_memory_clear(llama_get_memory(context), true)

        try decode(prompt, at: 0)
        var position = prompt.count
        var bytes: [UInt8] = []
        for _ in 0..<Self.maxOutputTokens {
            let token = llama_sampler_sample(sampler, context, -1)
            if stopTokens.contains(token) || llama_vocab_is_eog(vocab, token) { break }
            // Characters can be split across tokens, so collect bytes and decode them at the end
            bytes += piece(of: token, in: vocab)
            try decode([token], at: position)
            position += 1
        }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func decode(_ tokens: [llama_token], at start: Int) throws {
        guard let context, let batch else { throw PlamoError.generationFailed }
        llama_batch_ext_clear(batch)
        for (offset, token) in tokens.enumerated() {
            let index = llama_batch_ext_add_token(batch, 0, token)
            guard index >= 0 else { throw PlamoError.generationFailed }
            var position = llama_pos(start + offset)
            _ = llama_batch_ext_set_pos(batch, index, &position)
        }
        _ = llama_batch_ext_set_output_logits(batch, Int32(tokens.count - 1), true)
        guard llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else { throw PlamoError.generationFailed }
    }

    private func piece(of token: llama_token, in vocab: OpaquePointer?) -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 256)
        var length = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if length < 0 {
            buffer = [CChar](repeating: 0, count: Int(-length))
            length = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        }
        return buffer.prefix(max(0, Int(length))).map { UInt8(bitPattern: $0) }
    }
}

/// Keeps downloaded PLaMo files in Application Support.
private enum PlamoModelStore {
    static func file(for model: PlamoModel, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let directory = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("ChromeTranscriber/Models", isDirectory: true)
        let destination = directory.appendingPathComponent(model.fileName)
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        progress(0)
        let (temporary, response) = try await URLSession.shared.download(
            for: URLRequest(url: model.url), delegate: ProgressObserver(progress))
        defer { try? FileManager.default.removeItem(at: temporary) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw PlamoError.downloadFailed(status) }
        guard try await sha256(of: temporary) == model.sha256 else { throw PlamoError.checksumMismatch }
        // A task that was cancelled during its checksum may have put the same file there meanwhile
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }

    private static func sha256(of file: URL) async throws -> String {
        try await Task.detached {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hasher = SHA256()
            while try autoreleasepool(invoking: {
                guard let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty else { return false }
                hasher.update(data: chunk)
                return true
            }) {}
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    private final class ProgressObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let onChange: @Sendable (Double) -> Void
        private var observation: NSKeyValueObservation?

        init(_ onChange: @escaping @Sendable (Double) -> Void) {
            self.onChange = onChange
        }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            observation = task.progress.observe(\.fractionCompleted) { [onChange] progress, _ in
                onChange(progress.fractionCompleted)
            }
        }
    }
}
