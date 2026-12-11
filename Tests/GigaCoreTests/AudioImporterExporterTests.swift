import AVFoundation
import CryptoKit
import Foundation
import XCTest

@testable import GigaCore

final class AudioImporterExporterTests: XCTestCase {
    private var tempRoot: URL!
    private var store: RecordingStore!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("GigaImportTests-\(UUID().uuidString)", isDirectory: true)
        store = RecordingStore(rootDirectory: tempRoot.appendingPathComponent("Store", isDirectory: true))
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testImportPreservesOriginalBytesAndExportsCleanly() async throws {
        let sourceWAV = tempRoot.appendingPathComponent("sample-meeting.wav")
        try writeSineWaveWAV(url: sourceWAV, durationSeconds: 1.0, sampleRate: 48_000)
        let originalDigest = sha256Hex(of: sourceWAV)

        let importer = AudioImporter(store: store)
        let record = try await importer.importAudio(from: sourceWAV)

        XCTAssertEqual(record.origin, .imported)
        XCTAssertEqual(record.status, .ready)
        XCTAssertEqual(record.title, "sample-meeting")
        XCTAssertEqual(record.durationSeconds, 1.0, accuracy: 0.05)

        let storedOriginal = try XCTUnwrap(store.fileURL(for: record.id, relativePath: record.tracks.originalRelativePath))
        XCTAssertEqual(sha256Hex(of: storedOriginal), originalDigest)

        let exporter = RecordingExporter(store: store)
        let exportedOriginal = tempRoot.appendingPathComponent("exported-original.wav")
        try exporter.export(record: record, format: .originalImport, to: exportedOriginal)
        XCTAssertEqual(sha256Hex(of: exportedOriginal), originalDigest)

        let exportedWAV = tempRoot.appendingPathComponent("exported-transcoded.wav")
        try exporter.export(record: record, format: .mixedWAV, to: exportedWAV)
        let check = try AVAudioFile(forReading: exportedWAV)
        XCTAssertGreaterThan(check.length, 40_000)
    }

    func testImportRejectsUnsupportedExtension() async throws {
        let badFile = tempRoot.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: badFile)
        let importer = AudioImporter(store: store)

        do {
            _ = try await importer.importAudio(from: badFile)
            XCTFail("Expected unsupportedExtension error")
        } catch let error as AudioImportError {
            if case .unsupportedExtension(let ext) = error {
                XCTAssertEqual(ext, "txt")
            } else {
                XCTFail("Unexpected AudioImportError: \(error)")
            }
        }
    }

    private func writeSineWaveWAV(url: URL, durationSeconds: Double, sampleRate: Double) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(durationSeconds * sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let ptr = buffer.floatChannelData![0]
        for i in 0..<Int(frames) {
            ptr[i] = sinf(2 * .pi * 440.0 * Float(i) / Float(sampleRate)) * 0.25
        }
        try file.write(from: buffer)
    }

    private func sha256Hex(of url: URL) -> String {
        let data = (try? Data(contentsOf: url)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
