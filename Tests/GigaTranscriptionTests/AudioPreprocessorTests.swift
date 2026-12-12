import AVFoundation
import CryptoKit
import Foundation
import XCTest

@testable import GigaCore
@testable import GigaTranscription

final class AudioPreprocessorTests: XCTestCase {
    private var tempRoot: URL!
    private var store: RecordingStore!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("GigaPreprocTests-\(UUID().uuidString)", isDirectory: true)
        store = RecordingStore(rootDirectory: tempRoot)
        try store.ensureRootDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testConverts48kStereoM4AAnd44kWAVWithoutMutatingOriginals() async throws {
        let preprocessor = AudioPreprocessor(store: store)

        // 1. Simulated Giga 48 kHz stereo M4A recording
        let recID = UUID()
        let playbackDir = store.directory(for: recID).appendingPathComponent("playback", isDirectory: true)
        try FileManager.default.createDirectory(at: playbackDir, withIntermediateDirectories: true)
        let mixedURL = playbackDir.appendingPathComponent("mixed.m4a")
        try writeAudioFixture(url: mixedURL, sampleRate: 48_000, channels: 2, aac: true)
        let m4aBefore = sha256Hex(of: mixedURL)

        let recRecord = RecordingRecord(
            id: recID,
            title: "Recorded M4A",
            origin: .recorded,
            status: .ready,
            tracks: RecordingTracks(mixedRelativePath: "playback/mixed.m4a")
        )
        try store.save(recRecord)

        let wavFromM4A = try await preprocessor.prepareWhisperWAV(for: recRecord)
        defer { try? FileManager.default.removeItem(at: wavFromM4A) }
        try assertIs16kMonoPCM(wavFromM4A)
        XCTAssertEqual(sha256Hex(of: mixedURL), m4aBefore)

        // 2. Simulated 44.1 kHz stereo WAV import
        let impID = UUID()
        let origDir = store.directory(for: impID).appendingPathComponent("original", isDirectory: true)
        try FileManager.default.createDirectory(at: origDir, withIntermediateDirectories: true)
        let wavURL = origDir.appendingPathComponent("import.wav")
        try writeAudioFixture(url: wavURL, sampleRate: 44_100, channels: 2, aac: false)
        let wavBefore = sha256Hex(of: wavURL)

        let impRecord = RecordingRecord(
            id: impID,
            title: "Imported WAV",
            origin: .imported,
            status: .ready,
            tracks: RecordingTracks(originalRelativePath: "original/import.wav", sampleRate: 44_100)
        )
        try store.save(impRecord)

        let wavFromImport = try await preprocessor.prepareWhisperWAV(for: impRecord)
        defer { try? FileManager.default.removeItem(at: wavFromImport) }
        try assertIs16kMonoPCM(wavFromImport)
        XCTAssertEqual(sha256Hex(of: wavURL), wavBefore)
    }

    private func assertIs16kMonoPCM(_ url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.fileFormat.sampleRate, 16_000, accuracy: 0.1)
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        XCTAssertGreaterThan(file.length, 8_000)
    }

    private func writeAudioFixture(url: URL, sampleRate: Double, channels: Int, aac: Bool) throws {
        let pcmFmt = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(channels),
            interleaved: false
        )!
        let settings: [String: Any] = aac
            ? [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: 128_000,
            ]
            : [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ]

        let outFile = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(sampleRate * 1.0)
        let buf = AVAudioPCMBuffer(pcmFormat: pcmFmt, frameCapacity: frames)!
        buf.frameLength = frames
        for ch in 0..<channels {
            let ptr = buf.floatChannelData![ch]
            for i in 0..<Int(frames) {
                ptr[i] = sinf(2 * .pi * 440.0 * Float(i) / Float(sampleRate)) * 0.25
            }
        }
        try outFile.write(from: buf)
    }

    private func sha256Hex(of url: URL) -> String {
        let data = (try? Data(contentsOf: url)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
