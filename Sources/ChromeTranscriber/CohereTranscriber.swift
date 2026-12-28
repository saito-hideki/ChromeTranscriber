import Foundation
import FluidAudio

/// Runs Cohere Transcribe 2.0 on this Mac through FluidAudio (Core ML).
/// The only network access is the model download from Hugging Face on first use.
struct CohereTranscriber: Sendable {
    private let models: CoherePipeline.LoadedModels
    private let pipeline = CoherePipeline()

    private init(models: CoherePipeline.LoadedModels) {
        self.models = models
    }

    /// Downloads the model if it is not cached yet, then loads it.
    static func load(_ model: CohereAsrConfig.Model) async throws -> CohereTranscriber {
        let modelsDirectory = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("FluidAudio/Models", isDirectory: true)
        let repo = model.repo
        let modelDirectory = modelsDirectory.appendingPathComponent(repo.folderName, isDirectory: true)
        let requiredFiles = model == .transcribe2Nano
            ? ModelNames.CohereTranscribe.requiredModelsNanoWithWordTimestamps
            : ModelNames.CohereTranscribe.requiredModelsWithWordTimestamps

        let models = try await ModelHub.loadWithRecovery(
            repo, directory: modelsDirectory, requiredFiles: requiredFiles
        ) {
            try await CoherePipeline.loadModels(
                encoderDir: modelDirectory,
                decoderDir: modelDirectory,
                vocabDir: modelDirectory,
                model: model,
                wordTimestamps: false)
        }
        return CohereTranscriber(models: models)
    }

    /// - Parameter language: ISO code such as "ja". nil lets the model detect the language.
    func transcribe(_ samples: [Float], language: String?) async throws -> String {
        try await pipeline.transcribeLong(
            audio: samples,
            models: models,
            language: language.flatMap(CohereAsrConfig.Language.init(rawValue:))
        ).text
    }
}
