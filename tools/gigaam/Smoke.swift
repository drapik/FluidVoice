import AVFoundation
import Foundation

@main struct Smoke {
    nonisolated final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var partials = [String]()
        private var turns = [String]()
        func partial(_ s: String) { lock.withLock { partials.append(s) } }
        func end(_ s: String) { lock.withLock { turns.append(s) } }
        func verify(expected: String) {
            lock.withLock {
                print("Live:", partials.count, "partials,", turns)
                precondition(partials.count >= 2 && turns.count == 1 && turns[0].lowercased().contains(expected))
            }
        }
    }

    nonisolated static func live(_ samples: [Float], _ script: URL, expected: String) async throws {
        let live = GigaAMLiveRecognizer(worker: GigaAMWorker(.live, script: script))
        let log = Log()
        await live.setPartialTranscriptCallback { log.partial($0) }
        await live.setEouCallback { log.end($0) }
        try await live.prepareModels()
        await live.reset()
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let audio = samples + [Float](repeating: 0, count: 32000)
        for start in stride(from: 0, to: audio.count, by: 320) {
            let block = Array(audio[start ..< min(start + 320, audio.count)])
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320)!
            buffer.frameLength = AVAudioFrameCount(block.count)
            buffer.floatChannelData![0].update(from: block, count: block.count)
            try await live.appendAudio(buffer)
            try await live.processBufferedAudio()
        }
        log.verify(expected: expected)
    }

    static func main() async throws {
        let bytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let samples = bytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let script = URL(fileURLWithPath: CommandLine.arguments[2])
        precondition(!GigaAMWorker.selected("en") && !GigaAMWorker.selected("de"))
        UserDefaults.standard.register(defaults: [GigaAMWorker.preference: true])
        precondition(GigaAMWorker.selected("ru"))
        UserDefaults.standard.register(defaults: [GigaAMWorker.preference: false])
        precondition(!GigaAMWorker.selected("ru"))
        let remoteBytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3]))
        let remote = remoteBytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        async let mic: Void = live(samples, script, expected: "склад")
        async let app: Void = live(remote, script, expected: "клиент")
        _ = try await (mic, app)
        let provider = GigaAMProvider()
        precondition(provider.isAvailable && provider.modelsExistOnDisk() && !provider.isReady)
        try await provider.prepare(progressHandler: nil)
        precondition(provider.isReady)
        let dictated = try await provider.transcribeFinal(samples)
        print("Dictation:", dictated.text)
        precondition(dictated.text.lowercased().contains("склад"))
        try await provider.clearCache()
        precondition(!provider.isReady && provider.modelsExistOnDisk())
        let worker = GigaAMWorker(.final, script: script)
        try await worker.start()
        let long = samples + [Float](repeating: 0, count: 24 * 16000) + samples
        let output = try await GigaAMFinalSession(worker: worker).transcribeWithTimings(long)
        print("Final:", output.result.text)
        precondition(output.result.text.lowercased().components(separatedBy: "склад").count == 3)
        precondition(output.words.first!.start < 1 && output.words.last!.start > 30)
        precondition(output.words.allSatisfy { $0.start >= 0 && $0.end >= $0.start && $0.end <= Double(long.count) / 16000 })
        print("GigaAM smoke passed")
    }
}
