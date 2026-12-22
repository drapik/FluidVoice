import Foundation

/// Dictation and file transcription use the full-context decoder. FluidMeet
/// independently owns its streaming workers and speaker-aware final pass.
final class GigaAMProvider: TranscriptionProvider {
    let name = "GigaAM v4"
    private var worker: GigaAMWorker?

    var isAvailable: Bool { CPUArchitecture.isAppleSilicon }
    var isReady: Bool { worker != nil }
    var shouldClearCacheAfterCancellation: Bool { false }

    func modelsExistOnDisk() -> Bool { GigaAMWorker.installed }

    func prepare(progressHandler: ((ModelPreparationProgress) -> Void)?) async throws {
        guard !isReady else { return }
        guard isAvailable, modelsExistOnDisk() else { throw GigaAMWorker.Failure.missing }
        progressHandler?(.loading)
        let candidate = GigaAMWorker(.final)
        try await candidate.start()
        try Task.checkCancellation()
        worker = candidate
    }

    func transcribe(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        #if arch(arm64)
        try await prepare(progressHandler: nil)
        guard let worker else { throw GigaAMWorker.Failure.unavailable }
        do {
            return try await GigaAMFinalSession(worker: worker).transcribeWithTimings(samples).result
        } catch {
            if self.worker === worker { self.worker = nil }
            throw error
        }
        #else
        throw GigaAMWorker.Failure.unavailable
        #endif
    }

    // The model is shared with meetings and managed by tools/gigaam/setup.sh.
    func clearCache() async throws { worker = nil }
}
