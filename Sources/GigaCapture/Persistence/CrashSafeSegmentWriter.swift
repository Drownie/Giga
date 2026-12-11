import AVFoundation
import Darwin
import Foundation

import GigaCore

public struct TrackWriteSummary: Sendable, Equatable {
    public let totalFrames: Int64
    public let segmentCount: Int
    public let droppedBuffers: Int
    public let droppedFrames: Int64
    public let writeErrors: Int
    public let durationSeconds: Double

    public init(
        totalFrames: Int64,
        segmentCount: Int,
        droppedBuffers: Int,
        droppedFrames: Int64,
        writeErrors: Int,
        durationSeconds: Double
    ) {
        self.totalFrames = totalFrames
        self.segmentCount = segmentCount
        self.droppedBuffers = droppedBuffers
        self.droppedFrames = droppedFrames
        self.writeErrors = writeErrors
        self.durationSeconds = durationSeconds
    }
}

public final class CrashSafeSegmentWriter: @unchecked Sendable {
    public typealias WriteHandler = @Sendable (_ fd: Int32, _ pointer: UnsafeRawPointer, _ byteCount: Int) -> Int

    public let track: CaptureTrackKind
    public let directory: URL
    public let sampleRate: Double
    public let channels: Int
    public let segmentDurationSeconds: Int

    public var onLevel: (@Sendable (Float) -> Void)?
    public var onHealthEvent: (@Sendable (CaptureHealthEvent) -> Void)?

    private static let maxPendingBuffers = 64
    private static let gapToleranceSystemSeconds = 0.08
    private static let unexpectedMicGapSeconds = 0.25
    private static let fsyncIntervalSeconds = 2.0

    private let writerQueue: DispatchQueue
    private let timeline: RecordingTimeline
    private let targetFloatFormat: AVAudioFormat
    private let framesPerSegment: Int64
    private let bytesPerFrame: Int
    private let writeHandler: WriteHandler

    private let stateLock = NSLock()
    private var pendingBuffers = 0
    private var droppedBuffersCount = 0
    private var droppedFramesCount: Int64 = 0
    private var writeErrorsCount = 0
    private var isAcceptingBuffers = true
    private var dropEventsEmitted = 0

    // Writer-queue-only state
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    private var writtenFrames: Int64 = 0
    private var timelineFrames: Double = 0
    private var hasReceivedAudio = false
    private var peakLevel: Float = 0
    private var currentFD: Int32 = -1
    private var currentSegmentIndex = 0
    private var framesInCurrentSegment: Int64 = 0
    private var lastFsyncHostTime: UInt64 = HostClock.now
    private var suppressionEndTimelineSeconds: Double = 0

    public init(
        track: CaptureTrackKind,
        directory: URL,
        sampleRate: Double = 48_000,
        channels: Int,
        segmentDurationSeconds: Int = 60,
        timeline: RecordingTimeline,
        writeHandler: @escaping WriteHandler = CrashSafeSegmentWriter.posixWrite
    ) throws {
        self.track = track
        self.directory = directory
        self.sampleRate = sampleRate
        self.channels = channels
        self.segmentDurationSeconds = max(1, segmentDurationSeconds)
        self.timeline = timeline
        self.bytesPerFrame = channels * MemoryLayout<Int16>.size
        self.framesPerSegment = Int64(sampleRate) * Int64(max(1, segmentDurationSeconds))
        self.writeHandler = writeHandler
        self.writerQueue = DispatchQueue(label: "com.giga.writer.\(track.rawValue)", qos: .userInitiated)

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(channels),
            interleaved: false
        ) else {
            throw NSError(domain: "GigaCapture", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Failed to create 48 kHz target audio format.",
            ])
        }
        self.targetFloatFormat = format
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        if currentFD >= 0 {
            Darwin.fsync(currentFD)
            Darwin.close(currentFD)
            currentFD = -1
        }
    }

    public static func posixWrite(fd: Int32, pointer: UnsafeRawPointer, byteCount: Int) -> Int {
        Darwin.write(fd, pointer, byteCount)
    }

    public var currentWrittenFrames: Int64 {
        writerQueue.sync { writtenFrames }
    }

    public func takePeakLevel() -> Float {
        stateLock.withLock {
            defer { peakLevel = 0 }
            return peakLevel
        }
    }

    public func append(_ buffer: AVAudioPCMBuffer, hostTime: UInt64?) {
        guard buffer.frameLength > 0 else { return }

        let shouldDrop = stateLock.withLock { () -> Bool in
            if !isAcceptingBuffers { return true }
            if pendingBuffers >= Self.maxPendingBuffers {
                droppedBuffersCount += 1
                droppedFramesCount += Int64(buffer.frameLength)
                return true
            }
            pendingBuffers += 1
            return false
        }

        if shouldDrop {
            let accepting = stateLock.withLock { isAcceptingBuffers }
            if accepting {
                emitThrottledDropWarning(
                    count: 1,
                    frames: Int64(buffer.frameLength),
                    reason: "Disk write queue saturated; dropped \(track.rawValue) buffer."
                )
            }
            return
        }

        let level = AudioLevel.normalized(buffer)
        stateLock.withLock { peakLevel = max(peakLevel, level) }
        onLevel?(level)

        guard let copied = Self.copyBuffer(buffer) else {
            stateLock.withLock {
                pendingBuffers = max(0, pendingBuffers - 1)
                droppedBuffersCount += 1
                droppedFramesCount += Int64(buffer.frameLength)
            }
            emitThrottledDropWarning(
                count: 1,
                frames: Int64(buffer.frameLength),
                reason: "Failed to allocate PCM buffer copy for \(track.rawValue)."
            )
            return
        }

        let boxed = SendablePCMBuffer(copied)
        writerQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.withLock { self.pendingBuffers = max(0, self.pendingBuffers - 1) }
            }
            self.processOnQueue(boxed.buffer, hostTime: hostTime)
        }
    }

    // Fast path for deterministic soak and unit tests feeding preformatted 48 kHz Int16 PCM bytes.
    public func appendPreformattedInt16(_ data: Data, frameCount: Int64) {
        guard frameCount > 0 else { return }
        writerQueue.sync {
            writePCMBytes(data, frameCount: frameCount)
            hasReceivedAudio = true
            timelineFrames = Double(writtenFrames)
        }
    }

    public func pause(atTimelineSeconds seconds: Double) {
        stateLock.withLock { isAcceptingBuffers = false }
        writerQueue.sync {
            drainConverter()
            let targetFrames = Int64((seconds * sampleRate).rounded())
            if targetFrames > writtenFrames {
                writeSilenceFrames(targetFrames - writtenFrames)
            }
            suppressionEndTimelineSeconds = seconds
            syncActiveSegment()
        }
    }

    public func resume(atTimelineSeconds seconds: Double) {
        writerQueue.sync {
            converter?.reset()
            suppressionEndTimelineSeconds = seconds
            timelineFrames = Double(writtenFrames)
        }
        stateLock.withLock { isAcceptingBuffers = true }
    }

    public func noteDeviceRecoveryWindow(gapSeconds: Double) {
        writerQueue.async { [weak self] in
            self?.suppressionEndTimelineSeconds = max(
                self?.suppressionEndTimelineSeconds ?? 0,
                (self?.timelineFrames ?? 0) / (self?.sampleRate ?? 48_000) + gapSeconds
            )
        }
    }

    public func flushSync() {
        writerQueue.sync {
            syncActiveSegment()
        }
    }

    public func finish(atTimelineSeconds seconds: Double) -> TrackWriteSummary {
        stateLock.withLock { isAcceptingBuffers = false }
        return writerQueue.sync {
            drainConverter()
            let targetFrames = Int64((seconds * sampleRate).rounded())
            if targetFrames > writtenFrames {
                writeSilenceFrames(targetFrames - writtenFrames)
            }
            closeActiveSegment()

            let (drops, droppedFrames, writeErrors) = stateLock.withLock {
                (droppedBuffersCount, droppedFramesCount, writeErrorsCount)
            }
            return TrackWriteSummary(
                totalFrames: writtenFrames,
                segmentCount: currentSegmentIndex,
                droppedBuffers: drops,
                droppedFrames: droppedFrames,
                writeErrors: writeErrors,
                durationSeconds: Double(writtenFrames) / sampleRate
            )
        }
    }

    private func processOnQueue(_ buffer: AVAudioPCMBuffer, hostTime: UInt64?) {
        if let hostTime {
            handleTimelineGap(atHostTime: hostTime)
        }

        let reduced = Self.reduceChannels(buffer, to: targetFloatFormat.channelCount)
        timelineFrames += Double(reduced.frameLength) * sampleRate / reduced.format.sampleRate
        hasReceivedAudio = true

        guard let converted = convertToTargetFloat(reduced) else {
            let frames = Int64(reduced.frameLength)
            stateLock.withLock {
                droppedBuffersCount += 1
                droppedFramesCount += frames
            }
            emitThrottledDropWarning(
                count: 1,
                frames: frames,
                reason: "Audio format conversion failed on \(track.rawValue) track."
            )
            return
        }

        writeConvertedFloatBuffer(converted)
    }

    private func handleTimelineGap(atHostTime hostTime: UInt64) {
        let effectiveSeconds = timeline.effectiveSeconds(at: hostTime)
        let expectedFrames = effectiveSeconds * sampleRate
        let gapFramesDouble = expectedFrames - timelineFrames
        let gapSeconds = gapFramesDouble / sampleRate

        let threshold = track == .microphone
            ? Self.unexpectedMicGapSeconds
            : Self.gapToleranceSystemSeconds

        guard gapSeconds > threshold else { return }

        let gapFrames = Int64(gapFramesDouble.rounded())
        guard gapFrames > 0 else { return }

        let inExpectedSuppression = effectiveSeconds <= suppressionEndTimelineSeconds + 0.5
        if track == .microphone && hasReceivedAudio && !inExpectedSuppression {
            stateLock.withLock {
                droppedBuffersCount += 1
                droppedFramesCount += gapFrames
            }
            let ms = Int((gapSeconds * 1000).rounded())
            emitThrottledDropWarning(
                count: 1,
                frames: gapFrames,
                reason: "Microphone input stalled for \(ms) ms; padded silence to preserve track alignment."
            )
        }

        drainConverter()
        let padCount = Int64(expectedFrames.rounded()) - writtenFrames
        if padCount > 0 {
            writeSilenceFrames(padCount)
        }
    }

    private func convertToTargetFloat(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if input.format == targetFloatFormat {
            return input
        }
        if converter == nil || converterInputFormat != input.format {
            drainConverter()
            converter = AVAudioConverter(from: input.format, to: targetFloatFormat)
            converterInputFormat = input.format
        }
        guard let converter else { return nil }

        let ratio = targetFloatFormat.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFloatFormat, frameCapacity: capacity) else {
            return nil
        }

        let feed = ConverterInputHolder(input)
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            guard let next = feed.take() else {
                status.pointee = .noDataNow
                return nil
            }
            status.pointee = .haveData
            return next
        }
        guard error == nil, output.frameLength > 0 else { return nil }
        return output
    }

    private func drainConverter() {
        guard let converter else { return }
        let capacity: AVAudioFrameCount = 4096
        while let output = AVAudioPCMBuffer(pcmFormat: targetFloatFormat, frameCapacity: capacity) {
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                inputStatus.pointee = .endOfStream
                return nil
            }
            if output.frameLength > 0 {
                writeConvertedFloatBuffer(output)
            }
            if error != nil || status != .haveData || output.frameLength < capacity {
                break
            }
        }
        converter.reset()
        timelineFrames = Double(writtenFrames)
    }

    private func writeConvertedFloatBuffer(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let channelData = buffer.floatChannelData else { return }

        var samples = [Int16](repeating: 0, count: frames * channels)
        for frame in 0..<frames {
            for ch in 0..<channels {
                let sourceCh = min(ch, Int(buffer.format.channelCount) - 1)
                let clamped = max(-1.0, min(1.0, channelData[sourceCh][frame]))
                samples[frame * channels + ch] = Int16((clamped * 32767.0).rounded())
            }
        }

        let byteCount = samples.count * MemoryLayout<Int16>.size
        samples.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            writeRawPointer(base, byteCount: byteCount, frameCount: Int64(frames))
        }
    }

    private func writeSilenceFrames(_ frameCount: Int64) {
        var remaining = frameCount
        let chunkFrames = 16_384
        let zeroChunk = Data(count: chunkFrames * bytesPerFrame)

        while remaining > 0 {
            let batch = Int(min(Int64(chunkFrames), remaining))
            let byteCount = batch * bytesPerFrame
            zeroChunk.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                writeRawPointer(base, byteCount: byteCount, frameCount: Int64(batch))
            }
            remaining -= Int64(batch)
        }
        timelineFrames = Double(writtenFrames)
    }

    private func writePCMBytes(_ data: Data, frameCount: Int64) {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            writeRawPointer(base, byteCount: data.count, frameCount: frameCount)
        }
    }

    private func writeRawPointer(_ base: UnsafeRawPointer, byteCount: Int, frameCount: Int64) {
        var offsetBytes = 0
        var remainingFrames = frameCount

        while remainingFrames > 0 {
            if currentFD < 0 || framesInCurrentSegment >= framesPerSegment {
                rotateSegment()
            }
            guard currentFD >= 0 else {
                recordWriteFailure(
                    frames: remainingFrames,
                    message: "Unable to open staging segment for \(track.rawValue)."
                )
                return
            }

            let availableInSeg = framesPerSegment - framesInCurrentSegment
            let batchFrames = min(remainingFrames, availableInSeg)
            let batchBytes = Int(batchFrames) * bytesPerFrame

            let wroteOK = writeFully(
                fd: currentFD,
                pointer: base.advanced(by: offsetBytes),
                byteCount: batchBytes
            )
            guard wroteOK else {
                recordWriteFailure(
                    frames: remainingFrames,
                    message: "Disk write failed on \(track.rawValue) segment (errno \(errno))."
                )
                return
            }

            writtenFrames += batchFrames
            framesInCurrentSegment += batchFrames
            offsetBytes += batchBytes
            remainingFrames -= batchFrames
        }

        if HostClock.seconds(from: lastFsyncHostTime, to: HostClock.now) >= Self.fsyncIntervalSeconds {
            syncActiveSegment()
        }
    }

    private func writeFully(fd: Int32, pointer: UnsafeRawPointer, byteCount: Int) -> Bool {
        var written = 0
        while written < byteCount {
            let result = writeHandler(fd, pointer.advanced(by: written), byteCount - written)
            if result > 0 {
                written += result
            } else if result < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }

    private func rotateSegment() {
        closeActiveSegment()
        currentSegmentIndex += 1
        framesInCurrentSegment = 0
        let name = String(format: "seg_%04d.pcm", currentSegmentIndex)
        let url = directory.appendingPathComponent(name)
        let fd = Darwin.open(url.path, O_CREAT | O_WRONLY | O_TRUNC, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        currentFD = fd
        lastFsyncHostTime = HostClock.now
    }

    private func syncActiveSegment() {
        guard currentFD >= 0 else { return }
        Darwin.fsync(currentFD)
        lastFsyncHostTime = HostClock.now
    }

    private func closeActiveSegment() {
        guard currentFD >= 0 else { return }
        Darwin.fsync(currentFD)
        Darwin.close(currentFD)
        currentFD = -1
    }

    private func recordWriteFailure(frames: Int64, message: String) {
        stateLock.withLock {
            writeErrorsCount += 1
            droppedBuffersCount += 1
            droppedFramesCount += frames
        }
        onHealthEvent?(CaptureHealthEvent(track: track, kind: .writeError(message: message)))
    }

    private func emitThrottledDropWarning(count: Int, frames: Int64, reason: String) {
        let shouldEmit = stateLock.withLock { () -> Bool in
            dropEventsEmitted += 1
            return dropEventsEmitted <= 5 || dropEventsEmitted % 25 == 0
        }
        guard shouldEmit else { return }
        onHealthEvent?(
            CaptureHealthEvent(
                track: track,
                kind: .droppedBuffers(count: count, frames: frames, reason: reason)
            )
        )
    }

    private static func copyBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
            return nil
        }
        copy.frameLength = source.frameLength
        let frames = Int(source.frameLength)
        let channelCount = Int(source.format.channelCount)

        if let src = source.floatChannelData, let dst = copy.floatChannelData {
            if source.format.isInterleaved {
                memcpy(dst[0], src[0], frames * channelCount * MemoryLayout<Float>.size)
            } else {
                for ch in 0..<channelCount {
                    memcpy(dst[ch], src[ch], frames * MemoryLayout<Float>.size)
                }
            }
            return copy
        }
        if let src = source.int16ChannelData, let dst = copy.int16ChannelData {
            if source.format.isInterleaved {
                memcpy(dst[0], src[0], frames * channelCount * MemoryLayout<Int16>.size)
            } else {
                for ch in 0..<channelCount {
                    memcpy(dst[ch], src[ch], frames * MemoryLayout<Int16>.size)
                }
            }
            return copy
        }
        return nil
    }

    private static func reduceChannels(_ buffer: AVAudioPCMBuffer, to targetChannels: AVAudioChannelCount) -> AVAudioPCMBuffer {
        let source = buffer.format
        guard source.channelCount > 2,
              targetChannels <= 2,
              !source.isInterleaved,
              let data = buffer.floatChannelData,
              let mono = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: source.sampleRate,
                channels: 1,
                interleaved: false
              ),
              let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength) else {
            return buffer
        }
        out.frameLength = buffer.frameLength
        out.floatChannelData?[0].update(from: data[0], count: Int(buffer.frameLength))
        return out
    }
}

private final class ConverterInputHolder: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}

private final class SendablePCMBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }
}
