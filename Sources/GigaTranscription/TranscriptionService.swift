import Foundation

import GigaCore

public enum TranscriptionJobState: Sendable, Equatable {
    case idle
    case queued
    case deferredForRecording
    case preparingAudio
    case transcribing(progress: Double)
    case completed
    case cancelled
    case failed(String)

    public var isInFlight: Bool {
        switch self {
        case .queued, .deferredForRecording, .preparingAudio, .transcribing:
            return true
        case .idle, .completed, .cancelled, .failed:
            return false
        }
    }
}

public struct TranscriptionJobRequest: Sendable, Equatable {
    public let recordingID: UUID
    public let modelID: String
    public let languageMode: TranscriptionLanguageMode
    public let strategy: TranscriptionStrategy

    public init(
        recordingID: UUID,
        modelID: String,
        languageMode: TranscriptionLanguageMode,
        strategy: TranscriptionStrategy
    ) {
        self.recordingID = recordingID
        self.modelID = modelID
        self.languageMode = languageMode
        self.strategy = strategy
    }
}

public enum TranscriptionError: LocalizedError {
    case modelNotInstalled(String)
    case vadModelNotInstalled
    case workerFailed(String)

    public var errorDescription: String? {
        switch self {
        case .modelNotInstalled(let name):
            return "Whisper model '\(name)' is not installed locally yet."
        case .vadModelNotInstalled:
            return "Silero VAD model is required for the selected transcription strategy."
        case .workerFailed(let msg):
            return msg
        }
    }
}

@MainActor
public final class TranscriptionService: ObservableObject {
    @Published public private(set) var jobStates: [UUID: TranscriptionJobState] = [:]

    public var onTranscriptSaved: ((RecordingRecord, TranscriptDocument) -> Void)?

    private let store: RecordingStore
    private let modelManager: ModelManager
    private let preprocessor: AudioPreprocessor
    private let priorityCoordinator: RecordingPriorityCoordinator
    private let workerURLProvider: @Sendable () throws -> URL

    private var queue: [TranscriptionJobRequest] = []
    private var lastRequests: [UUID: TranscriptionJobRequest] = [:]
    private var activeRequest: TranscriptionJobRequest?
    private var activeRunToken: UUID?
    private var activeTask: Task<Void, Never>?
    private var activeProcess: Process?
    private var cancelledRunTokens: Set<UUID> = []
    private var deferredRunTokens: Set<UUID> = []
    nonisolated(unsafe) private var captureObserver: NSObjectProtocol?

    public init(
        store: RecordingStore,
        modelManager: ModelManager,
        priorityCoordinator: RecordingPriorityCoordinator = .shared,
        workerURLProvider: @escaping @Sendable () throws -> URL = { try WorkerLocator.resolveWorkerURL() }
    ) {
        self.store = store
        self.modelManager = modelManager
        self.preprocessor = AudioPreprocessor(store: store)
        self.priorityCoordinator = priorityCoordinator
        self.workerURLProvider = workerURLProvider

        captureObserver = NotificationCenter.default.addObserver(
            forName: .gigaCaptureActivityDidChange,
            object: priorityCoordinator,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleCaptureActivityChanged()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleCaptureActivityChanged()
                }
            }
        }
    }

    deinit {
        if let captureObserver {
            NotificationCenter.default.removeObserver(captureObserver)
        }
    }

    public func state(for recordingID: UUID) -> TranscriptionJobState {
        jobStates[recordingID] ?? .idle
    }

    public func enqueue(
        record: RecordingRecord,
        modelID: String,
        languageMode: TranscriptionLanguageMode,
        strategy: TranscriptionStrategy
    ) {
        let request = TranscriptionJobRequest(
            recordingID: record.id,
            modelID: modelID,
            languageMode: languageMode,
            strategy: strategy
        )
        lastRequests[record.id] = request

        // Ignore duplicate enqueue only if the active run is genuinely running (not already cancelling/deferring).
        if let active = activeRequest,
           active.recordingID == record.id,
           let token = activeRunToken,
           !cancelledRunTokens.contains(token),
           !deferredRunTokens.contains(token) {
            return
        }

        queue.removeAll { $0.recordingID == record.id }
        queue.append(request)

        if priorityCoordinator.isCaptureActive {
            jobStates[record.id] = .deferredForRecording
        } else {
            jobStates[record.id] = .queued
            processQueueIfNeeded()
        }
    }

    public func cancel(recordingID: UUID) {
        queue.removeAll { $0.recordingID == recordingID }

        if activeRequest?.recordingID == recordingID, let token = activeRunToken {
            cancelledRunTokens.insert(token)
            deferredRunTokens.remove(token)
            activeProcess?.terminate()
            activeTask?.cancel()
            jobStates[recordingID] = .cancelled
        } else if let current = jobStates[recordingID], current.isInFlight {
            jobStates[recordingID] = .cancelled
        }
    }

    public func retry(recordingID: UUID) {
        guard let previous = lastRequests[recordingID],
              let record = try? store.load(id: recordingID) else {
            return
        }
        enqueue(
            record: record,
            modelID: previous.modelID,
            languageMode: previous.languageMode,
            strategy: previous.strategy
        )
    }

    private func handleCaptureActivityChanged() {
        if priorityCoordinator.isCaptureActive {
            if let running = activeRequest,
               let token = activeRunToken,
               !cancelledRunTokens.contains(token),
               !deferredRunTokens.contains(token) {
                deferredRunTokens.insert(token)
                activeProcess?.terminate()
                activeTask?.cancel()
                queue.removeAll { $0.recordingID == running.recordingID }
                queue.insert(running, at: 0)
                jobStates[running.recordingID] = .deferredForRecording
            }
            for req in queue {
                jobStates[req.recordingID] = .deferredForRecording
            }
        } else {
            for req in queue {
                jobStates[req.recordingID] = .queued
            }
            processQueueIfNeeded()
        }
    }

    private func processQueueIfNeeded() {
        guard activeRequest == nil,
              !priorityCoordinator.isCaptureActive,
              !queue.isEmpty else {
            return
        }

        let next = queue.removeFirst()
        let token = UUID()
        activeRequest = next
        activeRunToken = token

        activeTask = Task { [weak self] in
            await self?.runJob(next, runToken: token)
        }
    }

    private func runJob(_ request: TranscriptionJobRequest, runToken: UUID) async {
        var tempWavURL: URL?
        defer {
            if let wav = tempWavURL {
                try? FileManager.default.removeItem(at: wav)
            }
            if activeRunToken == runToken {
                activeProcess = nil
                activeTask = nil
                activeRequest = nil
                activeRunToken = nil
            }
            cancelledRunTokens.remove(runToken)
            deferredRunTokens.remove(runToken)
            processQueueIfNeeded()
        }

        do {
            guard let modelSpec = ModelCatalog.spec(for: request.modelID),
                  modelManager.isInstalled(modelSpec) else {
                let name = ModelCatalog.spec(for: request.modelID)?.displayName ?? request.modelID
                throw TranscriptionError.modelNotInstalled(name)
            }

            let needsVAD = request.strategy != .standard
            let vadSpec = ModelCatalog.sileroVADv6_2_0
            if needsVAD && !modelManager.isInstalled(vadSpec) {
                throw TranscriptionError.vadModelNotInstalled
            }

            let workerURL = try workerURLProvider()
            let record = try store.load(id: request.recordingID)

            jobStates[request.recordingID] = .preparingAudio
            let wavURL = try await preprocessor.prepareWhisperWAV(for: record)
            tempWavURL = wavURL

            try Task.checkCancellation()
            if isCancelledOrDeferred(runToken: runToken) {
                return
            }
            if priorityCoordinator.isCaptureActive {
                deferredRunTokens.insert(runToken)
                requeueForCapture(request)
                return
            }

            jobStates[request.recordingID] = .transcribing(progress: 0)

            var args = [
                "--model", modelManager.localURL(for: modelSpec).path,
                "--audio", wavURL.path,
                "--language", request.languageMode.workerArgument,
                "--strategy", request.strategy.workerArgument,
            ]
            if needsVAD {
                args.append(contentsOf: ["--vad-model", modelManager.localURL(for: vadSpec).path])
            }

            let result = try await executeWorker(
                workerURL: workerURL,
                arguments: args,
                recordingID: request.recordingID,
                runToken: runToken
            )

            guard !isCancelledOrDeferred(runToken: runToken) else { return }

            let document = TranscriptDocument(
                recordingId: request.recordingID,
                modelId: request.modelID,
                languageMode: request.languageMode,
                strategy: request.strategy,
                detectedLanguages: result.detectedLanguages,
                durationMs: result.durationMs,
                processingElapsedMs: result.elapsedMs,
                segments: result.segments
            )

            let updatedRecord = try store.saveTranscript(document)
            guard !isCancelledOrDeferred(runToken: runToken) else { return }
            jobStates[request.recordingID] = .completed
            onTranscriptSaved?(updatedRecord, document)
        } catch is CancellationError {
            if !isCancelledOrDeferred(runToken: runToken),
               !queue.contains(where: { $0.recordingID == request.recordingID }) {
                jobStates[request.recordingID] = .cancelled
            }
        } catch {
            if !isCancelledOrDeferred(runToken: runToken),
               !queue.contains(where: { $0.recordingID == request.recordingID }) {
                jobStates[request.recordingID] = .failed(error.localizedDescription)
            }
        }
    }

    private func isCancelledOrDeferred(runToken: UUID) -> Bool {
        cancelledRunTokens.contains(runToken) || deferredRunTokens.contains(runToken)
    }

    private func requeueForCapture(_ request: TranscriptionJobRequest) {
        queue.removeAll { $0.recordingID == request.recordingID }
        queue.insert(request, at: 0)
        jobStates[request.recordingID] = .deferredForRecording
    }

    private func executeWorker(
        workerURL: URL,
        arguments: [String],
        recordingID: UUID,
        runToken: UUID
    ) async throws -> WorkerRunOutput {
        let process = Process()
        process.executableURL = workerURL
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        activeProcess = process

        let collector = WorkerOutputCollector()
        let lineBuffer = LineAccumulator()
        let handle = stdoutPipe.fileHandleForReading

        handle.readabilityHandler = { [weak self] fh in
            let chunk = fh.availableData
            if chunk.isEmpty {
                fh.readabilityHandler = nil
                return
            }
            let lines = lineBuffer.append(chunk)
            for line in lines {
                guard let data = line.data(using: .utf8),
                      let event = try? JSONDecoder().decode(WorkerEventLine.self, from: data) else {
                    continue
                }
                collector.ingest(event)
                if event.type == "progress", let pct = event.percent {
                    let progress = max(0.0, min(1.0, Double(pct) / 100.0))
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.activeRunToken == runToken,
                              !self.isCancelledOrDeferred(runToken: runToken) else {
                            return
                        }
                        self.jobStates[recordingID] = .transcribing(progress: progress)
                    }
                }
            }
        }

        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { proc in
                handle.readabilityHandler = nil
                let remaining = handle.readDataToEndOfFile()
                var allTrailing = remaining.isEmpty ? [] : lineBuffer.append(remaining)
                allTrailing.append(contentsOf: lineBuffer.drainRemaining())
                for line in allTrailing {
                    if let data = line.data(using: .utf8),
                       let event = try? JSONDecoder().decode(WorkerEventLine.self, from: data) {
                        collector.ingest(event)
                    }
                }

                let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let stderrText = String(data: stderrData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                let snapshot = collector.snapshot()
                if snapshot.wasCancelled || proc.terminationStatus == 130 || proc.terminationReason == .uncaughtSignal {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let workerErr = snapshot.errorMessage {
                    continuation.resume(throwing: TranscriptionError.workerFailed(workerErr))
                    return
                }
                guard proc.terminationStatus == 0 else {
                    let msg = stderrText.isEmpty
                        ? "Transcription worker exited with code \(proc.terminationStatus)."
                        : stderrText
                    continuation.resume(throwing: TranscriptionError.workerFailed(msg))
                    return
                }
                continuation.resume(returning: snapshot.output)
            }

            do {
                try process.run()
            } catch {
                handle.readabilityHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }
}

private struct WorkerRunOutput: Sendable {
    let segments: [TranscriptSegment]
    let detectedLanguages: [String]
    let durationMs: Int
    let elapsedMs: Int
}

private final class WorkerOutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var segments: [TranscriptSegment] = []
    private var detectedLanguages: [String] = []
    private var durationMs = 0
    private var elapsedMs = 0
    private var errorMessage: String?
    private var wasCancelled = false

    func ingest(_ event: WorkerEventLine) {
        lock.withLock {
            switch event.type {
            case "started":
                if let d = event.durationMs { durationMs = d }
            case "segment":
                guard let id = event.id,
                      let start = event.startMs,
                      let end = event.endMs,
                      let text = event.text else {
                    return
                }
                let lang = event.language ?? "auto"
                segments.append(
                    TranscriptSegment(
                        id: id,
                        startMs: start,
                        endMs: end,
                        language: lang,
                        text: text,
                        avgLogProb: event.avgLogProb
                    )
                )
            case "completed":
                if let langs = event.detectedLanguages { detectedLanguages = langs }
                if let d = event.durationMs { durationMs = d }
                if let e = event.elapsedMs { elapsedMs = e }
            case "cancelled":
                wasCancelled = true
            case "error":
                errorMessage = event.message ?? "Unknown worker error"
            default:
                break
            }
        }
    }

    func snapshot() -> (output: WorkerRunOutput, errorMessage: String?, wasCancelled: Bool) {
        lock.withLock {
            let output = WorkerRunOutput(
                segments: segments,
                detectedLanguages: detectedLanguages,
                durationMs: durationMs,
                elapsedMs: elapsedMs
            )
            return (output, errorMessage, wasCancelled)
        }
    }
}

private final class LineAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ data: Data) -> [String] {
        lock.withLock {
            buffer.append(data)
            var lines: [String] = []
            while let newlineIndex = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: buffer.startIndex..<newlineIndex)
                buffer.removeSubrange(buffer.startIndex...newlineIndex)
                if let text = String(data: lineData, encoding: .utf8), !text.isEmpty {
                    lines.append(text)
                }
            }
            return lines
        }
    }

    func drainRemaining() -> [String] {
        lock.withLock {
            guard !buffer.isEmpty else { return [] }
            let text = String(data: buffer, encoding: .utf8) ?? ""
            buffer.removeAll()
            return text.isEmpty ? [] : [text]
        }
    }
}
