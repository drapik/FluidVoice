import Foundation

/// A local, per-track worker. Its blocking pipe I/O never runs on the capture
/// callback, main actor or Swift cooperative executor. Only the serial queue
/// touches the handles. EOF shuts the child down even if the app crashes.
nonisolated final class GigaAMWorker: @unchecked Sendable {
    static let modelID = "gigaam-v4-rnnt"
    static let preference = "UseGigaAMForRussianMeetings"
    static func selected(_ language: String) -> Bool {
        language == "ru" && (UserDefaults.standard.object(forKey: preference) as? Bool ?? true)
    }

    enum Mode: String { case live, final }
    enum Operation: UInt8 { case partial = 80, finish = 70, reset = 82, transcribe = 84 }
    struct Response: Decodable {
        struct Word: Decodable {
            let text: String
            let start: Double
            let end: Double
        }
        let ready: Bool?
        let text: String?
        let end: Bool?
        let words: [Word]?
    }
    enum Failure: LocalizedError {
        case missing, unavailable
        var errorDescription: String? {
            switch self {
            case .missing: "GigaAM v4 missing. Run tools/gigaam/setup.sh and rebuild the fork."
            case .unavailable: "GigaAM v4 stopped responding. Check setup or disable GigaAM in Recording settings."
            }
        }
    }

    private let queue = DispatchQueue(label: "tech.litec.GigaAM.pipe", qos: .userInitiated)
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let mode: Mode
    private let script: URL?

    init(_ mode: Mode, script: URL? = Bundle.main.url(forResource: "gigaam_worker", withExtension: "py")) {
        self.mode = mode
        self.script = script
    }

    static var python: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/FluidVoice-GigaAM/venv/bin/python")
    }

    static var installed: Bool {
        let fm = FileManager.default
        return fm.isExecutableFile(atPath: python.path) &&
            [".ckpt", "_raw_tokenizer.model", "_e2e_tokenizer.model"].allSatisfy {
                fm.isReadableFile(atPath: fm.homeDirectoryForCurrentUser
                    .appendingPathComponent(".cache/gigaam/v4_rnnt" + $0).path)
            }
    }

    func start() async throws {
        let response = try await perform {
            guard let script = self.script, Self.installed else { throw Failure.missing }
            self.process.executableURL = Self.python
            self.process.arguments = ["-I", script.path, self.mode.rawValue]
            self.process.standardInput = self.input
            self.process.standardOutput = self.output
            self.process.standardError = FileHandle.nullDevice
            _ = fcntl(self.input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try self.process.run()
        }
        guard response.ready == true else { throw Failure.unavailable }
    }

    func send(_ op: Operation, samples: [Float] = []) async throws -> Response {
        try await perform {
            guard self.process.isRunning, samples.count <= 480_000 else { throw Failure.unavailable }
            var packet = Data([op.rawValue])
            withUnsafeBytes(of: UInt32(samples.count * 4).littleEndian) { packet.append(contentsOf: $0) }
            samples.withUnsafeBytes { packet.append(contentsOf: $0) }
            try self.input.fileHandleForWriting.write(contentsOf: packet)
        }
    }

    private func perform(_ write: @escaping @Sendable () throws -> Void) async throws -> Response {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                let timeout = DispatchWorkItem { [weak self] in
                    guard let self, self.process.isRunning else { return }
                    self.process.terminate()
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
                defer { timeout.cancel() }
                do {
                    try write()
                    let count = try self.read(4).withUnsafeBytes {
                        Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)))
                    }
                    guard count > 0, count <= 1_048_576 else { throw Failure.unavailable }
                    let response = try JSONDecoder().decode(Response.self, from: self.read(count))
                    continuation.resume(returning: response)
                } catch {
                    self.close()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func read(_ count: Int) throws -> Data {
        var result = Data()
        while result.count < count {
            guard let chunk = try output.fileHandleForReading.read(upToCount: count - result.count),
                  !chunk.isEmpty else { throw Failure.unavailable }
            result.append(chunk)
        }
        return result
    }

    private func close() {
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        if process.isRunning { process.terminate() }
    }

    deinit { close() }
}
