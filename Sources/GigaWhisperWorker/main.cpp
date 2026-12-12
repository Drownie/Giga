#include "whisper.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iostream>
#include <set>
#include <string>
#include <thread>
#include <vector>

namespace {

std::atomic<bool> g_abort{false};

void handleSignal(int) {
    g_abort.store(true);
}

std::string jsonEscape(const std::string & input) {
    std::string out;
    out.reserve(input.size() + 8);
    for (unsigned char c : input) {
        switch (c) {
            case '\\': out += "\\\\"; break;
            case '"':  out += "\\\""; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[7];
                    std::snprintf(buf, sizeof(buf), "\\u%04x", c);
                    out += buf;
                } else {
                    out += static_cast<char>(c);
                }
                break;
        }
    }
    return out;
}

std::string trimWhitespace(const std::string & s) {
    size_t start = 0;
    while (start < s.size() && (s[start] == ' ' || s[start] == '\t' || s[start] == '\n' || s[start] == '\r')) {
        ++start;
    }
    size_t end = s.size();
    while (end > start && (s[end - 1] == ' ' || s[end - 1] == '\t' || s[end - 1] == '\n' || s[end - 1] == '\r')) {
        --end;
    }
    return s.substr(start, end - start);
}

void emitJsonLine(const std::string & line) {
    std::cout << line << '\n' << std::flush;
}

void emitErrorAndExit(const std::string & message) {
    emitJsonLine("{\"type\":\"error\",\"message\":\"" + jsonEscape(message) + "\"}");
}

struct WavInfo {
    uint16_t audioFormat = 0;
    uint16_t numChannels = 0;
    uint32_t sampleRate = 0;
    uint16_t bitsPerSample = 0;
    std::streamoff dataOffset = 0;
    uint64_t dataBytes = 0;
    uint64_t totalSamples = 0;
};

bool parseWavFile(std::ifstream & file, WavInfo & info, std::string & err) {
    char riff[12];
    if (!file.read(riff, 12)) {
        err = "Failed to read WAV header.";
        return false;
    }
    if (std::memcmp(riff, "RIFF", 4) != 0 || std::memcmp(riff + 8, "WAVE", 4) != 0) {
        err = "Input file is not a valid RIFF/WAVE file.";
        return false;
    }

    bool foundFmt = false;
    bool foundData = false;

    while (file.good() && !foundData) {
        char chunkId[4];
        uint32_t chunkSize = 0;
        if (!file.read(chunkId, 4)) break;
        if (!file.read(reinterpret_cast<char *>(&chunkSize), 4)) break;

        if (std::memcmp(chunkId, "fmt ", 4) == 0) {
            if (chunkSize < 16) {
                err = "Invalid WAV fmt chunk.";
                return false;
            }
            uint16_t fmtBuf[8];
            file.read(reinterpret_cast<char *>(fmtBuf), 16);
            info.audioFormat = fmtBuf[0];
            info.numChannels = fmtBuf[1];
            info.sampleRate = static_cast<uint32_t>(fmtBuf[2]) | (static_cast<uint32_t>(fmtBuf[3]) << 16);
            info.bitsPerSample = fmtBuf[7];
            foundFmt = true;
            if (chunkSize > 16) {
                file.seekg(chunkSize - 16, std::ios::cur);
            }
        } else if (std::memcmp(chunkId, "data", 4) == 0) {
            info.dataOffset = file.tellg();
            info.dataBytes = chunkSize;
            info.totalSamples = info.dataBytes / sizeof(int16_t);
            foundData = true;
            break;
        } else {
            file.seekg(chunkSize, std::ios::cur);
        }

        if (chunkSize & 1U) {
            file.seekg(1, std::ios::cur);
        }
    }

    if (!foundFmt || !foundData) {
        err = "WAV file missing fmt or data chunk.";
        return false;
    }
    if (info.audioFormat != 1 || info.numChannels != 1 || info.sampleRate != 16000 || info.bitsPerSample != 16) {
        err = "Audio preprocessor WAV must be 16 kHz mono 16-bit PCM.";
        return false;
    }
    return true;
}

bool readWavWindow(
    std::ifstream & file,
    const WavInfo & info,
    uint64_t startSample,
    uint64_t sampleCount,
    std::vector<float> & outSamples
) {
    if (startSample >= info.totalSamples || sampleCount == 0) {
        outSamples.clear();
        return true;
    }
    uint64_t toRead = std::min(sampleCount, info.totalSamples - startSample);
    std::vector<int16_t> pcm(toRead);
    file.clear();
    file.seekg(info.dataOffset + static_cast<std::streamoff>(startSample * sizeof(int16_t)), std::ios::beg);
    if (!file.read(reinterpret_cast<char *>(pcm.data()), static_cast<std::streamsize>(toRead * sizeof(int16_t)))) {
        return false;
    }
    outSamples.resize(toRead);
    constexpr float kScale = 1.0f / 32768.0f;
    for (uint64_t i = 0; i < toRead; ++i) {
        outSamples[i] = static_cast<float>(pcm[i]) * kScale;
    }
    return true;
}

struct Options {
    std::string modelPath;
    std::string audioPath;
    std::string vadModelPath;
    std::string language = "auto";
    std::string strategy = "standard";
    int threads = 0;
};

void printUsage() {
    std::cout
        << "Usage: GigaWhisperWorker --model <path> --audio <wav16k> "
        << "[--language auto|id|en] [--strategy standard|standard_vad|vad_per_chunk] "
        << "[--vad-model <path>] [--threads N]\n";
}

bool parseArgs(int argc, char ** argv, Options & opts, bool & showHelp) {
    for (int i = 1; i < argc; ++i) {
        std::string arg = argv[i];
        if (arg == "--help" || arg == "-h") {
            showHelp = true;
            return true;
        }
        if (i + 1 >= argc) return false;
        std::string val = argv[++i];
        if (arg == "--model") opts.modelPath = val;
        else if (arg == "--audio") opts.audioPath = val;
        else if (arg == "--vad-model") opts.vadModelPath = val;
        else if (arg == "--language") opts.language = val;
        else if (arg == "--strategy") opts.strategy = val;
        else if (arg == "--threads") opts.threads = std::max(1, std::stoi(val));
        else return false;
    }
    return !opts.modelPath.empty() && !opts.audioPath.empty();
}

struct ProgressContext {
    int basePercent = 0;
    int spanPercent = 100;
    int lastEmitted = -1;
};

void reportProgress(ProgressContext & pctx, int localPercent) {
    int clampedLocal = std::max(0, std::min(100, localPercent));
    int overall = pctx.basePercent + (pctx.spanPercent * clampedLocal) / 100;
    overall = std::max(0, std::min(99, overall));
    if (overall > pctx.lastEmitted) {
        pctx.lastEmitted = overall;
        emitJsonLine("{\"type\":\"progress\",\"percent\":" + std::to_string(overall) + "}");
    }
}

struct SpeechChunk {
    int64_t startSample = 0;
    int64_t endSample = 0;
};

std::vector<SpeechChunk> buildMergedVadChunks(
    struct whisper_vad_context * vctx,
    const std::vector<float> & windowSamples
) {
    whisper_vad_params vparams = whisper_vad_default_params();
    vparams.threshold = 0.5f;
    vparams.min_speech_duration_ms = 250;
    vparams.min_silence_duration_ms = 350;
    vparams.max_speech_duration_s = 25.0f;
    vparams.speech_pad_ms = 120;
    vparams.samples_overlap = 0.0f;

    whisper_vad_reset_state(vctx);
    whisper_vad_segments * segs = whisper_vad_segments_from_samples(
        vctx,
        vparams,
        windowSamples.data(),
        static_cast<int>(windowSamples.size())
    );
    if (!segs) return {};

    const int n = whisper_vad_segments_n_segments(segs);
    std::vector<SpeechChunk> raw;
    raw.reserve(static_cast<size_t>(n));
    const int64_t totalSamples = static_cast<int64_t>(windowSamples.size());
    constexpr int64_t kSamplesPerCentisecond = 160; // 16000 Hz / 100

    for (int i = 0; i < n; ++i) {
        float t0Cs = whisper_vad_segments_get_segment_t0(segs, i);
        float t1Cs = whisper_vad_segments_get_segment_t1(segs, i);
        int64_t s0 = std::max<int64_t>(0, std::llround(t0Cs * kSamplesPerCentisecond));
        int64_t s1 = std::min<int64_t>(totalSamples, std::llround(t1Cs * kSamplesPerCentisecond));
        if (s1 > s0 + 1600) {
            raw.push_back({s0, s1});
        }
    }
    whisper_vad_free_segments(segs);

    // Merge only brief breath pauses (<= 0.5s) up to 24s max so speaker/language turns stay separate.
    constexpr int64_t kMaxMergeGapSamples = 16000 * 5 / 10;
    constexpr int64_t kMaxChunkSamples = 16000 * 24;
    std::vector<SpeechChunk> merged;
    for (const auto & item : raw) {
        if (!merged.empty()) {
            auto & prev = merged.back();
            bool closeEnough = (item.startSample - prev.endSample) <= kMaxMergeGapSamples;
            bool fitsLength = (item.endSample - prev.startSample) <= kMaxChunkSamples;
            if (closeEnough && fitsLength) {
                prev.endSample = item.endSample;
                continue;
            }
        }
        merged.push_back(item);
    }
    return merged;
}

float computeAverageSegmentLogProb(struct whisper_context * ctx, int segIndex) {
    int nTokens = whisper_full_n_tokens(ctx, segIndex);
    if (nTokens <= 0) return 0.0f;
    double sum = 0.0;
    int count = 0;
    for (int t = 0; t < nTokens; ++t) {
        whisper_token_data tok = whisper_full_get_token_data(ctx, segIndex, t);
        if (std::isfinite(tok.plog)) {
            sum += tok.plog;
            ++count;
        }
    }
    return count > 0 ? static_cast<float>(sum / count) : 0.0f;
}

void emitSegmentsFromContext(
    struct whisper_context * ctx,
    int64_t offsetMs,
    const std::string & requestedLang,
    int & nextSegmentId,
    std::set<std::string> & detectedLangs
) {
    int langId = whisper_full_lang_id(ctx);
    const char * detectedCStr = (langId >= 0) ? whisper_lang_str(langId) : nullptr;
    std::string segLang = (requestedLang == "auto")
        ? (detectedCStr ? std::string(detectedCStr) : "auto")
        : requestedLang;

    int nSegments = whisper_full_n_segments(ctx);
    for (int i = 0; i < nSegments; ++i) {
        const char * rawText = whisper_full_get_segment_text(ctx, i);
        std::string text = rawText ? trimWhitespace(rawText) : "";
        if (text.empty()) continue;

        int64_t t0Ms = offsetMs + whisper_full_get_segment_t0(ctx, i) * 10LL;
        int64_t t1Ms = offsetMs + whisper_full_get_segment_t1(ctx, i) * 10LL;
        if (t1Ms <= t0Ms) t1Ms = t0Ms + 1;

        float avgLogProb = computeAverageSegmentLogProb(ctx, i);
        detectedLangs.insert(segLang);

        char probBuf[32];
        std::snprintf(probBuf, sizeof(probBuf), "%.4f", avgLogProb);

        emitJsonLine(
            "{\"type\":\"segment\",\"id\":" + std::to_string(nextSegmentId++) +
            ",\"startMs\":" + std::to_string(t0Ms) +
            ",\"endMs\":" + std::to_string(t1Ms) +
            ",\"language\":\"" + jsonEscape(segLang) + "\"" +
            ",\"text\":\"" + jsonEscape(text) + "\"" +
            ",\"avgLogProb\":" + std::string(probBuf) + "}"
        );
    }
}

whisper_full_params makeWhisperParams(
    const Options & opts,
    int threads,
    bool useInternalVad,
    bool disableContext,
    ProgressContext * progressCtx
) {
    whisper_full_params wparams = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    wparams.n_threads = threads;
    wparams.translate = false;
    wparams.print_progress = false;
    wparams.print_special = false;
    wparams.print_realtime = false;
    wparams.print_timestamps = false;
    wparams.suppress_blank = true;
    wparams.suppress_nst = true;
    wparams.no_context = disableContext;
    wparams.language = opts.language.c_str();
    wparams.detect_language = false;

    wparams.abort_callback = [](void *) -> bool {
        return g_abort.load();
    };
    wparams.encoder_begin_callback = [](struct whisper_context *, struct whisper_state *, void *) -> bool {
        return !g_abort.load();
    };

    if (progressCtx) {
        wparams.progress_callback_user_data = progressCtx;
        wparams.progress_callback = [](struct whisper_context *, struct whisper_state *, int progress, void * userData) {
            auto * p = static_cast<ProgressContext *>(userData);
            if (p) reportProgress(*p, progress);
        };
    }

    if (useInternalVad && !opts.vadModelPath.empty()) {
        wparams.vad = true;
        wparams.vad_model_path = opts.vadModelPath.c_str();
        wparams.vad_params = whisper_vad_default_params();
        wparams.vad_params.threshold = 0.5f;
        wparams.vad_params.min_speech_duration_ms = 250;
        wparams.vad_params.min_silence_duration_ms = 200;
        wparams.vad_params.speech_pad_ms = 80;
    }
    return wparams;
}

} // namespace

int main(int argc, char ** argv) {
    std::signal(SIGTERM, handleSignal);
    std::signal(SIGINT, handleSignal);

    Options opts;
    bool showHelp = false;
    if (!parseArgs(argc, argv, opts, showHelp)) {
        printUsage();
        emitErrorAndExit("Invalid arguments.");
        return 2;
    }
    if (showHelp) {
        printUsage();
        return 0;
    }

    if (opts.threads <= 0) {
        int hw = static_cast<int>(std::thread::hardware_concurrency());
        opts.threads = std::max(2, std::min(8, hw > 0 ? hw : 4));
    }

    bool needsVad = (opts.strategy == "standard_vad" || opts.strategy == "vad_per_chunk");
    if (needsVad && opts.vadModelPath.empty()) {
        emitErrorAndExit("VAD model path is required for strategy '" + opts.strategy + "'.");
        return 2;
    }

    whisper_log_set([](enum ggml_log_level level, const char * text, void *) {
        if (level == GGML_LOG_LEVEL_ERROR && text) {
            std::fputs(text, stderr);
        }
    }, nullptr);

    std::ifstream audioFile(opts.audioPath, std::ios::binary);
    if (!audioFile.is_open()) {
        emitErrorAndExit("Unable to open audio file: " + opts.audioPath);
        return 1;
    }

    WavInfo wav;
    std::string wavErr;
    if (!parseWavFile(audioFile, wav, wavErr)) {
        emitErrorAndExit(wavErr);
        return 1;
    }

    auto tStart = std::chrono::steady_clock::now();

    whisper_context_params cparams = whisper_context_default_params();
    cparams.use_gpu = true;
    cparams.flash_attn = true;

    whisper_context * ctx = whisper_init_from_file_with_params(opts.modelPath.c_str(), cparams);
    if (!ctx) {
        emitErrorAndExit("Failed to load Whisper model at: " + opts.modelPath);
        return 1;
    }

    whisper_vad_context * vadCtx = nullptr;
    if (opts.strategy == "vad_per_chunk") {
        whisper_vad_context_params vctxParams = whisper_vad_default_context_params();
        vctxParams.n_threads = opts.threads;
        vctxParams.use_gpu = false;
        vadCtx = whisper_vad_init_from_file_with_params(opts.vadModelPath.c_str(), vctxParams);
        if (!vadCtx) {
            whisper_free(ctx);
            emitErrorAndExit("Failed to load Silero VAD model at: " + opts.vadModelPath);
            return 1;
        }
    }

    int64_t durationMs = static_cast<int64_t>((wav.totalSamples * 1000ULL) / 16000ULL);
    emitJsonLine(
        "{\"type\":\"started\",\"durationMs\":" + std::to_string(durationMs) +
        ",\"metal\":true,\"strategy\":\"" + jsonEscape(opts.strategy) + "\"}"
    );

    constexpr uint64_t kWindowSamples = 16000ULL * 600ULL; // 10-minute bounded window (~38 MB Float32)
    std::vector<float> windowSamples;
    int nextSegmentId = 1;
    std::set<std::string> detectedLangs;
    ProgressContext pctx;

    for (uint64_t windowStart = 0; windowStart < wav.totalSamples; windowStart += kWindowSamples) {
        if (g_abort.load()) break;

        uint64_t windowLen = std::min(kWindowSamples, wav.totalSamples - windowStart);
        if (!readWavWindow(audioFile, wav, windowStart, windowLen, windowSamples)) {
            if (vadCtx) whisper_vad_free(vadCtx);
            whisper_free(ctx);
            emitErrorAndExit("Failed reading WAV samples.");
            return 1;
        }

        int64_t windowBaseMs = static_cast<int64_t>((windowStart * 1000ULL) / 16000ULL);
        int windowBasePct = wav.totalSamples > 0 ? static_cast<int>((windowStart * 100ULL) / wav.totalSamples) : 0;
        int windowSpanPct = wav.totalSamples > 0 ? std::max(1, static_cast<int>((windowLen * 100ULL) / wav.totalSamples)) : 100;

        if (opts.strategy == "vad_per_chunk") {
            auto chunks = buildMergedVadChunks(vadCtx, windowSamples);
            const size_t totalChunks = chunks.size();
            for (size_t idx = 0; idx < totalChunks; ++idx) {
                if (g_abort.load()) break;
                const auto & chunk = chunks[idx];
                int chunkSampleCount = static_cast<int>(chunk.endSample - chunk.startSample);
                if (chunkSampleCount < 1600) continue;

                pctx.basePercent = windowBasePct + (windowSpanPct * static_cast<int>(idx)) / static_cast<int>(std::max<size_t>(1, totalChunks));
                pctx.spanPercent = std::max(1, windowSpanPct / static_cast<int>(std::max<size_t>(1, totalChunks)));

                bool disableCtx = (opts.language == "auto");
                whisper_full_params wparams = makeWhisperParams(opts, opts.threads, false, disableCtx, &pctx);
                int rc = whisper_full(ctx, wparams, windowSamples.data() + chunk.startSample, chunkSampleCount);
                if (g_abort.load()) break;
                if (rc != 0) {
                    if (vadCtx) whisper_vad_free(vadCtx);
                    whisper_free(ctx);
                    emitErrorAndExit("whisper_full failed on VAD chunk.");
                    return 1;
                }
                int64_t chunkOffsetMs = windowBaseMs + (chunk.startSample * 1000LL) / 16000LL;
                emitSegmentsFromContext(ctx, chunkOffsetMs, opts.language, nextSegmentId, detectedLangs);
                reportProgress(pctx, 100);
            }
        } else {
            bool useInternalVad = (opts.strategy == "standard_vad");
            pctx.basePercent = windowBasePct;
            pctx.spanPercent = windowSpanPct;
            whisper_full_params wparams = makeWhisperParams(opts, opts.threads, useInternalVad, false, &pctx);
            int rc = whisper_full(ctx, wparams, windowSamples.data(), static_cast<int>(windowSamples.size()));
            if (g_abort.load()) break;
            if (rc != 0) {
                if (vadCtx) whisper_vad_free(vadCtx);
                whisper_free(ctx);
                emitErrorAndExit("whisper_full failed.");
                return 1;
            }
            emitSegmentsFromContext(ctx, windowBaseMs, opts.language, nextSegmentId, detectedLangs);
        }
    }

    if (vadCtx) whisper_vad_free(vadCtx);
    whisper_free(ctx);

    if (g_abort.load()) {
        emitJsonLine("{\"type\":\"cancelled\"}");
        return 130;
    }

    auto elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - tStart
    ).count();

    std::string langsJson = "[";
    bool first = true;
    for (const auto & l : detectedLangs) {
        if (!first) langsJson += ",";
        langsJson += "\"" + jsonEscape(l) + "\"";
        first = false;
    }
    langsJson += "]";

    emitJsonLine("{\"type\":\"progress\",\"percent\":100}");
    emitJsonLine(
        "{\"type\":\"completed\",\"detectedLanguages\":" + langsJson +
        ",\"durationMs\":" + std::to_string(durationMs) +
        ",\"elapsedMs\":" + std::to_string(elapsedMs) + "}"
    );
    return 0;
}
