#if arch(arm64)
import AVFoundation
import Foundation

/// MeetingLiveTrackEngine has already converted the audio to 16 kHz mono.
actor GigaAMLiveRecognizer: MeetingLiveRecognizer {
    private let worker: GigaAMWorker
    private var pending = [Float]()
    private var partial: (@Sendable (String) -> Void)?
    private var endpoint: (@Sendable (String) -> Void)?
    private var previous = ""

    init(worker: GigaAMWorker = GigaAMWorker(.live)) { self.worker = worker }

    func prepareModels() async throws { try await worker.start() }
    func setEouCallback(_ callback: @escaping @Sendable (String) -> Void) { endpoint = callback }
    func setPartialTranscriptCallback(_ callback: @escaping @Sendable (String) -> Void) { partial = callback }

    func appendAudio(_ buffer: AVAudioPCMBuffer) throws {
        guard let channel = buffer.floatChannelData?[0] else { throw GigaAMWorker.Failure.unavailable }
        pending.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    func processBufferedAudio() async throws {
        guard pending.count >= 5120 else { return }
        try await decode()
    }

    private func decode() async throws {
        let packet = pending
        pending.removeAll(keepingCapacity: true)
        let response = try await worker.send(.partial, samples: packet)
        let text = response.text ?? ""
        // Even a short, flushed-only utterance needs a turn ID before EOU.
        if !text.isEmpty, text != previous {
            previous = text
            partial?(text)
        }
        if response.end == true, !text.isEmpty { endpoint?(text) }
    }

    func finish() async throws -> String {
        if !pending.isEmpty { try await decode() }
        return try await worker.send(.finish).text ?? previous
    }

    func reset() async {
        previous = ""
        pending.removeAll(keepingCapacity: true)
        _ = try? await worker.send(.reset)
    }
}

nonisolated struct GigaAMFinalSession: MeetingParakeetASRSession {
    let worker: GigaAMWorker

    /// Stay below GigaAM's 30 s limit. Prefer a pause in the last four seconds
    /// of the window, retaining every sample exactly once and the epoch clock.
    static func nextCut(_ samples: [Float], from start: Int) -> Int {
        let rate = 16_000
        guard samples.count - start > 29 * rate else { return samples.count }
        let candidates = stride(from: start + 25 * rate, to: start + 29 * rate, by: 640)
        var cut = start + 25 * rate
        var best = Float.infinity
        for index in candidates {
            let energy = samples[index - 320 ..< index + 320].reduce(Float.zero) { $0 + $1 * $1 }
            if energy < best {
                best = energy
                cut = index
            }
        }
        return cut
    }

    func transcribeWithTimings(
        _ samples: [Float]
    ) async throws -> (result: ASRTranscriptionResult, words: [ASRWordTiming]) {
        var start = 0
        var parts = [String]()
        var words = [ASRWordTiming]()
        while start < samples.count {
            try Task.checkCancellation()
            let end = Self.nextCut(samples, from: start)
            var packet = Array(samples[start ..< end])
            if packet.count < 16_000 { packet += Array(repeating: 0, count: 16_000 - packet.count) }
            let response = try await worker.send(.transcribe, samples: packet)
            guard let text = response.text, let timings = response.words else { throw GigaAMWorker.Failure.unavailable }
            let offset = Double(start) / 16_000
            let limit = Double(end) / 16_000
            if !text.isEmpty { parts.append(text) }
            for word in timings where offset + word.start < limit {
                words.append(ASRWordTiming(text: word.text, start: offset + word.start, end: min(limit, offset + word.end)))
            }
            start = end
        }
        let text = parts.joined(separator: " ")
        return (await MainActor.run { ASRTranscriptionResult(text: text) }, words)
    }
}
#endif
