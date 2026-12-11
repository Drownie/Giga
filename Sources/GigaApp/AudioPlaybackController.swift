import AVFoundation
import Foundation

import GigaCore

public enum PlaybackTrackSelection: String, CaseIterable, Identifiable {
    case mixed = "Mixed"
    case microphone = "Microphone"
    case system = "System Audio"
    case original = "Original"

    public var id: String { rawValue }
}

@MainActor
public final class AudioPlaybackController: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published public private(set) var loadedRecordingID: UUID?
    @Published public private(set) var selectedTrack: PlaybackTrackSelection = .mixed
    @Published public private(set) var availableTracks: [PlaybackTrackSelection] = []
    @Published public private(set) var isPlaying = false
    @Published public private(set) var currentTime: TimeInterval = 0
    @Published public private(set) var duration: TimeInterval = 0
    @Published public var playbackRate: Float = 1.0 {
        didSet {
            player?.rate = playbackRate
        }
    }
    @Published public var playbackError: String?

    private let store: RecordingStore
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var currentRecord: RecordingRecord?

    public init(store: RecordingStore) {
        self.store = store
        super.init()
    }

    public func load(record: RecordingRecord?) {
        guard let record else {
            stop()
            loadedRecordingID = nil
            currentRecord = nil
            availableTracks = []
            duration = 0
            currentTime = 0
            return
        }

        if loadedRecordingID == record.id && currentRecord?.tracks == record.tracks {
            currentRecord = record
            return
        }

        stop()
        currentRecord = record
        loadedRecordingID = record.id
        playbackError = nil

        let tracks = computeAvailableTracks(for: record)
        availableTracks = tracks
        let initial = tracks.first ?? .mixed
        selectedTrack = initial
        preparePlayer(for: record, track: initial, startTime: 0, autoPlay: false)
    }

    public func selectTrack(_ track: PlaybackTrackSelection) {
        guard let record = currentRecord, availableTracks.contains(track), track != selectedTrack else {
            return
        }
        let resumeTime = currentTime
        let wasPlaying = isPlaying
        selectedTrack = track
        preparePlayer(for: record, track: track, startTime: resumeTime, autoPlay: wasPlaying)
    }

    public func togglePlayPause() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            isPlaying = false
            stopTimer()
        } else {
            player.enableRate = true
            player.rate = playbackRate
            player.play()
            isPlaying = true
            startTimer()
        }
    }

    public func seek(to time: TimeInterval) {
        guard let player else { return }
        let clamped = max(0, min(time, duration))
        player.currentTime = clamped
        currentTime = clamped
    }

    public func stop() {
        stopTimer()
        player?.stop()
        player = nil
        isPlaying = false
        currentTime = 0
    }

    public nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isPlaying = false
            self.currentTime = 0
            self.player?.currentTime = 0
            self.stopTimer()
        }
    }

    private func computeAvailableTracks(for record: RecordingRecord) -> [PlaybackTrackSelection] {
        var result: [PlaybackTrackSelection] = []
        if store.fileURL(for: record.id, relativePath: record.tracks.mixedRelativePath) != nil {
            result.append(.mixed)
        }
        if store.fileURL(for: record.id, relativePath: record.tracks.microphoneRelativePath) != nil {
            result.append(.microphone)
        }
        if store.fileURL(for: record.id, relativePath: record.tracks.systemRelativePath) != nil {
            result.append(.system)
        }
        if store.fileURL(for: record.id, relativePath: record.tracks.originalRelativePath) != nil {
            result.append(.original)
        }
        return result
    }

    private func preparePlayer(
        for record: RecordingRecord,
        track: PlaybackTrackSelection,
        startTime: TimeInterval,
        autoPlay: Bool
    ) {
        let relPath: String?
        switch track {
        case .mixed: relPath = record.tracks.mixedRelativePath
        case .microphone: relPath = record.tracks.microphoneRelativePath
        case .system: relPath = record.tracks.systemRelativePath
        case .original: relPath = record.tracks.originalRelativePath
        }

        guard let url = store.fileURL(for: record.id, relativePath: relPath) else {
            player = nil
            duration = record.durationSeconds
            currentTime = 0
            isPlaying = false
            return
        }

        do {
            let newPlayer = try AVAudioPlayer(contentsOf: url)
            newPlayer.delegate = self
            newPlayer.enableRate = true
            newPlayer.rate = playbackRate
            newPlayer.prepareToPlay()

            let clampedStart = max(0, min(startTime, newPlayer.duration))
            newPlayer.currentTime = clampedStart

            player = newPlayer
            duration = newPlayer.duration
            currentTime = clampedStart
            playbackError = nil

            if autoPlay {
                newPlayer.play()
                isPlaying = true
                startTimer()
            } else {
                isPlaying = false
                stopTimer()
            }
        } catch {
            player = nil
            isPlaying = false
            playbackError = "Cannot play audio track: \(error.localizedDescription)"
        }
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
