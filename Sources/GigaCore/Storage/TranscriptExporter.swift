import Foundation

public enum TranscriptExportFormat: String, CaseIterable, Sendable, Identifiable {
    case txt
    case json
    case srt

    public var id: String { rawValue }

    public var fileExtension: String { rawValue }

    public var displayName: String {
        switch self {
        case .txt: return "Plain Text (.txt)"
        case .json: return "Structured JSON (.json)"
        case .srt: return "SubRip Subtitles (.srt)"
        }
    }
}

public enum TranscriptExporter {
    public static func exportTXT(_ document: TranscriptDocument, includeTimestamps: Bool = true) -> String {
        let lines = document.segments.map { segment in
            let trimmed = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard includeTimestamps else { return trimmed }
            let ts = TimeFormatter.formatHMS(Double(segment.startMs) / 1000.0)
            return "[\(ts)] \(trimmed)"
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    public static func exportJSON(_ document: TranscriptDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(document)
    }

    public static func exportSRT(_ document: TranscriptDocument) -> String {
        var blocks: [String] = []
        blocks.reserveCapacity(document.segments.count)
        for (index, segment) in document.segments.enumerated() {
            let start = formatSRTTimestamp(ms: segment.startMs)
            let end = formatSRTTimestamp(ms: max(segment.endMs, segment.startMs + 1))
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            blocks.append("\(index + 1)\n\(start) --> \(end)\n\(text)")
        }
        return blocks.joined(separator: "\n\n") + (blocks.isEmpty ? "" : "\n")
    }

    public static func export(_ document: TranscriptDocument, format: TranscriptExportFormat, to destinationURL: URL) throws {
        let data: Data
        switch format {
        case .txt:
            data = Data(exportTXT(document).utf8)
        case .json:
            data = try exportJSON(document)
        case .srt:
            data = Data(exportSRT(document).utf8)
        }
        try data.write(to: destinationURL, options: .atomic)
    }

    private static func formatSRTTimestamp(ms: Int) -> String {
        let clamped = max(0, ms)
        let hours = clamped / 3_600_000
        let minutes = (clamped % 3_600_000) / 60_000
        let seconds = (clamped % 60_000) / 1000
        let millis = clamped % 1000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, seconds, millis)
    }
}
