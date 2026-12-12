import Foundation

public struct WhisperModelSpec: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let filename: String
    public let downloadURL: URL
    public let expectedBytes: Int64
    public let sha256: String
    public let isDefault: Bool
    public let isVAD: Bool
    public let summary: String

    public init(
        id: String,
        displayName: String,
        filename: String,
        downloadURL: URL,
        expectedBytes: Int64,
        sha256: String,
        isDefault: Bool,
        isVAD: Bool,
        summary: String
    ) {
        self.id = id
        self.displayName = displayName
        self.filename = filename
        self.downloadURL = downloadURL
        self.expectedBytes = expectedBytes
        self.sha256 = sha256
        self.isDefault = isDefault
        self.isVAD = isVAD
        self.summary = summary
    }
}

public enum ModelCatalog {
    public static let largeV3TurboQ8_0 = WhisperModelSpec(
        id: "large-v3-turbo-q8_0",
        displayName: "Large v3 Turbo (Q8_0 — Default)",
        filename: "ggml-large-v3-turbo-q8_0.bin",
        downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q8_0.bin")!,
        expectedBytes: 874_188_075,
        sha256: "317eb69c11673c9de1e1f0d459b253999804ec71ac4c23c17ecf5fbe24e259a1",
        isDefault: true,
        isVAD: false,
        summary: "Best balance of speed and Indonesian/English accuracy (~874 MB)."
    )

    public static let largeV3TurboQ5_0 = WhisperModelSpec(
        id: "large-v3-turbo-q5_0",
        displayName: "Large v3 Turbo (Q5_0 — Compact)",
        filename: "ggml-large-v3-turbo-q5_0.bin",
        downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin")!,
        expectedBytes: 574_041_195,
        sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2",
        isDefault: false,
        isVAD: false,
        summary: "Smaller disk & memory footprint (~574 MB)."
    )

    public static let largeV3TurboFP16 = WhisperModelSpec(
        id: "large-v3-turbo-fp16",
        displayName: "Large v3 Turbo (FP16 — Full Precision)",
        filename: "ggml-large-v3-turbo.bin",
        downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin")!,
        expectedBytes: 1_624_555_275,
        sha256: "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69",
        isDefault: false,
        isVAD: false,
        summary: "Unquantized weights (~1.62 GB)."
    )

    public static let sileroVADv6_2_0 = WhisperModelSpec(
        id: "silero-vad-v6.2.0",
        displayName: "Silero VAD (v6.2.0)",
        filename: "ggml-silero-v6.2.0.bin",
        downloadURL: URL(string: "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v6.2.0.bin")!,
        expectedBytes: 885_098,
        sha256: "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987",
        isDefault: false,
        isVAD: true,
        summary: "Speech segmentation helper for mixed Indonesian/English turn detection (~0.9 MB)."
    )

    public static let whisperModels: [WhisperModelSpec] = [
        largeV3TurboQ8_0,
        largeV3TurboQ5_0,
        largeV3TurboFP16,
    ]

    public static let allModels: [WhisperModelSpec] = [
        largeV3TurboQ8_0,
        largeV3TurboQ5_0,
        largeV3TurboFP16,
        sileroVADv6_2_0,
    ]

    public static func spec(for id: String) -> WhisperModelSpec? {
        allModels.first { $0.id == id }
    }
}
