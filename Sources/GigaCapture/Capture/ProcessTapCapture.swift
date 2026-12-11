import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

public enum ProcessTapError: LocalizedError {
    case tapFormatUnavailable

    public var errorDescription: String? {
        switch self {
        case .tapFormatUnavailable:
            return "Could not read the audio format of the Core Audio process tap."
        }
    }
}

// Captures stereo system audio using macOS 14.2+ Core Audio Process Taps (no ScreenCaptureKit).
public final class ProcessTapCapture: @unchecked Sendable {
    public var onHealthEvent: (@Sendable (CaptureHealthEvent) -> Void)?

    private let ioQueue = DispatchQueue(label: "com.giga.capture.processtap", qos: .userInitiated)
    private let rebuildQueue = DispatchQueue(label: "com.giga.capture.processtap.rebuild", qos: .userInitiated)
    private let lock = NSLock()

    private var tapID = AudioObjectID.unknown
    private var aggregateID = AudioObjectID.unknown
    private var procID: AudioDeviceIOProcID?
    private var writer: CrashSafeSegmentWriter?
    private var outputListener: AudioObjectPropertyListenerBlock?
    private var lastBufferHostTime: UInt64 = 0
    private var isPaused = false

    public init() {}

    public var lastBufferTimestamp: UInt64 {
        lock.withLock { lastBufferHostTime }
    }

    public func start(writer: CrashSafeSegmentWriter) throws {
        stop()
        lock.withLock {
            self.writer = writer
            self.isPaused = false
            self.lastBufferHostTime = 0
        }
        try buildTap()
        installOutputDeviceListener()
    }

    public func setPaused(_ paused: Bool) {
        lock.withLock {
            isPaused = paused
        }
    }

    public func stop() {
        removeOutputDeviceListener()
        teardownTap()
        lock.withLock {
            writer = nil
            isPaused = false
        }
    }

    private func buildTap() throws {
        guard let writer = lock.withLock({ self.writer }) else { return }

        let excluded = AudioProcesses.ownProcessObjectID().map { [$0] } ?? []
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        description.uuid = UUID()
        description.name = "Giga System Audio Tap"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTap = AudioObjectID.unknown
        try checkCoreAudio(
            AudioHardwareCreateProcessTap(description, &newTap),
            "Creating Core Audio process tap"
        )

        do {
            var asbd = try newTap.read(kAudioTapPropertyFormat, default: AudioStreamBasicDescription())
            guard let tapFormat = AVAudioFormat(streamDescription: &asbd) else {
                throw ProcessTapError.tapFormatUnavailable
            }

            let aggregateConfig: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Giga System Audio Tap",
                kAudioAggregateDeviceUIDKey: "com.giga.tap.\(UUID().uuidString)",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]],
            ]

            var newAggregate = AudioObjectID.unknown
            try checkCoreAudio(
                AudioHardwareCreateAggregateDevice(aggregateConfig as CFDictionary, &newAggregate),
                "Creating private tap aggregate device"
            )

            let formatBox = UnsafeFormatBox(tapFormat)
            var newProc: AudioDeviceIOProcID?
            let createStatus = AudioDeviceCreateIOProcIDWithBlock(&newProc, newAggregate, ioQueue) {
                [weak self] _, input, inputTime, _, _ in
                guard let self else { return }
                let paused = self.lock.withLock { self.isPaused }
                guard !paused else { return }
                guard let buffer = AVAudioPCMBuffer(
                    pcmFormat: formatBox.format,
                    bufferListNoCopy: input,
                    deallocator: nil
                ) else {
                    return
                }
                let time = inputTime.pointee
                let hostTime = time.mFlags.contains(.hostTimeValid) ? time.mHostTime : nil
                writer.append(buffer, hostTime: hostTime)
                self.lock.withLock { self.lastBufferHostTime = hostTime ?? HostClock.now }
            }

            guard createStatus == noErr, let newProc else {
                AudioHardwareDestroyAggregateDevice(newAggregate)
                throw CoreAudioError("Creating process tap IO proc", status: createStatus)
            }

            let startStatus = AudioDeviceStart(newAggregate, newProc)
            guard startStatus == noErr else {
                AudioDeviceDestroyIOProcID(newAggregate, newProc)
                AudioHardwareDestroyAggregateDevice(newAggregate)
                throw CoreAudioError("Starting process tap aggregate device", status: startStatus)
            }

            lock.withLock {
                tapID = newTap
                aggregateID = newAggregate
                procID = newProc
            }
        } catch {
            AudioHardwareDestroyProcessTap(newTap)
            throw error
        }
    }

    private func teardownTap() {
        let (tap, aggregate, proc) = lock.withLock { () -> (AudioObjectID, AudioObjectID, AudioDeviceIOProcID?) in
            defer {
                tapID = .unknown
                aggregateID = .unknown
                procID = nil
            }
            return (tapID, aggregateID, procID)
        }
        if aggregate.isValid {
            AudioDeviceStop(aggregate, proc)
            if let proc { AudioDeviceDestroyIOProcID(aggregate, proc) }
            AudioHardwareDestroyAggregateDevice(aggregate)
        }
        if tap.isValid {
            AudioHardwareDestroyProcessTap(tap)
        }
        ioQueue.sync {}
    }

    private func installOutputDeviceListener() {
        var addr = audioPropertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.rebuildQueue.async {
                self.handleOutputDeviceChanged()
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            .system,
            &addr,
            DispatchQueue.global(qos: .utility),
            block
        )
        if status == noErr {
            lock.withLock { outputListener = block }
        }
    }

    private func handleOutputDeviceChanged() {
        let writer = lock.withLock { self.writer }
        guard let writer else { return }

        onHealthEvent?(
            CaptureHealthEvent(
                track: .systemAudio,
                kind: .sourceInterrupted(reason: "Default output audio device changed; rebuilding system audio tap.")
            )
        )
        writer.noteDeviceRecoveryWindow(gapSeconds: 1.0)
        teardownTap()
        do {
            try buildTap()
            onHealthEvent?(CaptureHealthEvent(track: .systemAudio, kind: .sourceRecovered))
        } catch {
            onHealthEvent?(
                CaptureHealthEvent(
                    track: .systemAudio,
                    kind: .sourceInterrupted(reason: "System audio tap failed to recover after output device switch: \(error.localizedDescription)")
                )
            )
        }
    }

    private func removeOutputDeviceListener() {
        guard let block = lock.withLock({ () -> AudioObjectPropertyListenerBlock? in
            defer { outputListener = nil }
            return outputListener
        }) else {
            return
        }
        var addr = audioPropertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectRemovePropertyListenerBlock(.system, &addr, DispatchQueue.global(qos: .utility), block)
    }
}

private final class UnsafeFormatBox: @unchecked Sendable {
    let format: AVAudioFormat

    init(_ format: AVAudioFormat) {
        self.format = format
    }
}
