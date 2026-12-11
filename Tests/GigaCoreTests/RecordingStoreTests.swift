import Foundation
import XCTest

@testable import GigaCore

final class RecordingStoreTests: XCTestCase {
    private var tempRoot: URL!
    private var store: RecordingStore!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("GigaStoreTests-\(UUID().uuidString)", isDirectory: true)
        store = RecordingStore(rootDirectory: tempRoot)
        try store.ensureRootDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testLoadAllSortsNewestToOldest() throws {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_001_000)
        let t3 = Date(timeIntervalSince1970: 1_700_002_000)

        let oldest = RecordingRecord(title: "Oldest", createdAt: t1, origin: .recorded, status: .ready)
        let middle = RecordingRecord(title: "Middle", createdAt: t2, origin: .imported, status: .ready)
        let newest = RecordingRecord(title: "Newest", createdAt: t3, origin: .recorded, status: .ready)

        try store.save(middle)
        try store.save(oldest)
        try store.save(newest)

        let loaded = try store.loadAll()
        XCTAssertEqual(loaded.map(\.title), ["Newest", "Middle", "Oldest"])
    }

    func testRenamePreservesAudioFilesAndRejectsEmptyTitle() throws {
        let id = UUID()
        let bundle = store.directory(for: id)
        let tracksDir = bundle.appendingPathComponent("tracks", isDirectory: true)
        try FileManager.default.createDirectory(at: tracksDir, withIntermediateDirectories: true)

        let audioURL = tracksDir.appendingPathComponent("microphone.m4a")
        let sentinel = Data([0xDE, 0xAD, 0xBE, 0xEF])
        try sentinel.write(to: audioURL)

        let record = RecordingRecord(
            id: id,
            title: "Initial Title",
            origin: .recorded,
            status: .ready,
            tracks: RecordingTracks(microphoneRelativePath: "tracks/microphone.m4a")
        )
        try store.save(record)

        let renamed = try store.rename(id: id, newTitle: "  Client Meeting  ")
        XCTAssertEqual(renamed.title, "Client Meeting")
        XCTAssertEqual(try Data(contentsOf: audioURL), sentinel)

        XCTAssertThrowsError(try store.rename(id: id, newTitle: "   "))
    }

    func testDeleteRemovesBundle() throws {
        let record = RecordingRecord(title: "To Delete", origin: .recorded, status: .ready)
        try store.save(record)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.directory(for: record.id).path))

        try store.delete(id: record.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory(for: record.id).path))
    }
}
