import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

public enum MicrophoneCaptureError: LocalizedError {
    case unavailable
    case permissionDenied

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            return "No active microphone input device is available."
        case .permissionDenied:
            return "Microphone permission is denied. Enable it in System Settings -> Privacy & Security -> Microphone."
        }
    }
}

// Captures microphone audio via AVAudioEngine with automatic configuration-change and device-switch recovery.
public final class MicrophoneCapture: @unchecked Sendable {
    private static let tapBufferFrames: AVAudioFrameCount = 1024

    public var onHealthEvent: (@Sendable (CaptureHealthEvent) -> Void)?

    private let recoveryQueue = DispatchQueue(label: "com.giga.capture.mic.recovery", qos: .userInitiated)
    private let lock = NSLock()

    private var engine: AVAudioEngine?
    private var writer: CrashSafeSegmentWriter?
    private var deviceUID: String?
    private var configObserver: NSObjectProtocol?
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var lastBufferHostTime: UInt64 = 0
    private var isPaused = false
    private var isActive = false

    public init() {}

    public var lastBufferTimestamp: UInt64 {
        lock.withLock { lastBufferHostTime }
    }

    public func start(deviceUID: String?, writer: CrashSafeSegmentWriter) throws {
        stop()
        lock.withLock {
            self.deviceUID = deviceUID
            self.writer = writer
            self.isPaused = false
            self.isActive = true
            self.lastBufferHostTime = 0
        }
        try startEngine()
        installDefaultInputListener()
    }

    public func setPaused(_ paused: Bool) {
        lock.withLock {
            isPaused = paused
        }
    }

    public func stop() {
        lock.withLock {
            isActive = false
            isPaused = false
            writer = nil
        }
        removeDefaultInputListener()
        stopEngine()
    }

    private func startEngine() throws {
        let (targetUID, writer) = lock.withLock { (self.deviceUID, self.writer) }
        guard let writer else { return }

        let newEngine = AVAudioEngine()
        if let targetUID, let chosen = AudioDevices.input(uid: targetUID),
           chosen.id != AudioDevices.defaultInputID {
            try Self.assignInputDevice(chosen.id, on: newEngine)
        }

        let input = newEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw MicrophoneCaptureError.unavailable
        }

        input.installTap(onBus: 0, bufferSize: Self.tapBufferFrames, format: format) { [weak self] buffer, time in
            guard let self else { return }
            let paused = self.lock.withLock { self.isPaused }
            guard !paused else { return }
            let hostTime = time.isHostTimeValid ? time.hostTime : nil
            writer.append(buffer, hostTime: hostTime)
            self.lock.withLock { self.lastBufferHostTime = hostTime ?? HostClock.now }
        }

        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: newEngine,
            queue: nil
        ) { [weak self] _ in
            self?.scheduleRecovery(reason: "Microphone audio configuration changed; reconnecting input.")
        }

        newEngine.prepare()
        do {
            try newEngine.start()
        } catch {
            NotificationCenter.default.removeObserver(observer)
            input.removeTap(onBus: 0)
            throw error
        }

        lock.withLock {
            self.engine = newEngine
            self.configObserver = observer
        }
    }

    private func stopEngine() {
        let (oldEngine, observer) = lock.withLock { () -> (AVAudioEngine?, NSObjectProtocol?) in
            defer {
                engine = nil
                configObserver = nil
            }
            return (engine, configObserver)
        }
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        guard let oldEngine else { return }
        oldEngine.inputNode.removeTap(onBus: 0)
        oldEngine.stop()
    }

    private func scheduleRecovery(reason: String) {
        recoveryQueue.async { [weak self] in
            self?.recoverEngine(reason: reason)
        }
    }

    private func recoverEngine(reason: String) {
        let (active, writer) = lock.withLock { (self.isActive, self.writer) }
        guard active, let writer else { return }

        onHealthEvent?(CaptureHealthEvent(track: .microphone, kind: .sourceInterrupted(reason: reason)))
        writer.noteDeviceRecoveryWindow(gapSeconds: 1.5)
        stopEngine()

        do {
            try startEngine()
            onHealthEvent?(CaptureHealthEvent(track: .microphone, kind: .sourceRecovered))
        } catch {
            onHealthEvent?(
                CaptureHealthEvent(
                    track: .microphone,
                    kind: .sourceInterrupted(reason: "Microphone could not recover automatically: \(error.localizedDescription)")
                )
            )
        }
    }

    private func installDefaultInputListener() {
        var addr = audioPropertyAddress(kAudioHardwarePropertyDefaultInputDevice)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let usesDefault = self.lock.withLock { self.deviceUID == nil }
            guard usesDefault else { return }
            self.scheduleRecovery(reason: "Default microphone device changed; switching input.")
        }
        let status = AudioObjectAddPropertyListenerBlock(
            .system,
            &addr,
            DispatchQueue.global(qos: .utility),
            block
        )
        if status == noErr {
            lock.withLock { defaultInputListener = block }
        }
    }

    private func removeDefaultInputListener() {
        guard let block = lock.withLock({ () -> AudioObjectPropertyListenerBlock? in
            defer { defaultInputListener = nil }
            return defaultInputListener
        }) else {
            return
        }
        var addr = audioPropertyAddress(kAudioHardwarePropertyDefaultInputDevice)
        AudioObjectRemovePropertyListenerBlock(.system, &addr, DispatchQueue.global(qos: .utility), block)
    }

    private static func assignInputDevice(_ deviceID: AudioDeviceID, on engine: AVAudioEngine) throws {
        guard let unit = engine.inputNode.audioUnit else {
            throw MicrophoneCaptureError.unavailable
        }
        var id = deviceID
        try checkCoreAudio(
            AudioUnitSetProperty(
                unit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &id,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            ),
            "Selecting microphone input device"
        )
    }
}
