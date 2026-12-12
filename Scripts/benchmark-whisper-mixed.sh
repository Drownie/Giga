#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKER="${ROOT_DIR}/build/helpers/GigaWhisperWorker"
MODELS_DIR="${HOME}/Library/Application Support/Giga/Models"
Q8_MODEL="${MODELS_DIR}/ggml-large-v3-turbo-q8_0.bin"
VAD_MODEL="${MODELS_DIR}/ggml-silero-v6.2.0.bin"

Q8_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q8_0.bin"
Q8_SHA="317eb69c11673c9de1e1f0d459b253999804ec71ac4c23c17ecf5fbe24e259a1"
VAD_URL="https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v6.2.0.bin"
VAD_SHA="2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987"

if [[ ! -x "${WORKER}" ]]; then
  echo "Building GigaWhisperWorker first..."
  "${ROOT_DIR}/Scripts/build-whisper.sh"
fi

mkdir -p "${MODELS_DIR}"

ensure_model() {
  local dest="$1"
  local url="$2"
  local expected_sha="$3"
  if [[ -f "${dest}" ]]; then
    local actual_sha
    actual_sha="$(shasum -a 256 "${dest}" | awk '{print $1}')"
    if [[ "${actual_sha}" == "${expected_sha}" ]]; then
      echo "Model verified: $(basename "${dest}")"
      return 0
    fi
    echo "Checksum mismatch for $(basename "${dest}"), re-downloading..."
    rm -f "${dest}"
  fi
  echo "Downloading $(basename "${dest}")..."
  curl -L --progress-bar -o "${dest}.part" "${url}"
  local dl_sha
  dl_sha="$(shasum -a 256 "${dest}.part" | awk '{print $1}')"
  if [[ "${dl_sha}" != "${expected_sha}" ]]; then
    rm -f "${dest}.part"
    echo "ERROR: Checksum mismatch for ${url} (got ${dl_sha}, expected ${expected_sha})" >&2
    exit 1
  fi
  mv "${dest}.part" "${dest}"
}

ensure_model "${Q8_MODEL}" "${Q8_URL}" "${Q8_SHA}"
ensure_model "${VAD_MODEL}" "${VAD_URL}" "${VAD_SHA}"

TMP_DIR="$(mktemp -d /tmp/giga-bench.XXXXXX)"
trap 'rm -rf "${TMP_DIR}"' EXIT

echo "Generating 16 kHz mono WAV benchmark clips..."
say -v "Damayanti" -o "${TMP_DIR}/id_only.aiff" \
  "Selamat pagi semua, hari ini kita akan membahas progres proyek aplikasi rekaman audio dan jadwal rilis minggu depan."
ffmpeg -y -loglevel error -i "${TMP_DIR}/id_only.aiff" -ar 16000 -ac 1 -c:a pcm_s16le "${TMP_DIR}/id_only.wav"

say -v "Eddy (English (US))" -o "${TMP_DIR}/en_only.aiff" \
  "Good morning everyone, today we are reviewing the audio recording pipeline and preparing for next week's release."
ffmpeg -y -loglevel error -i "${TMP_DIR}/en_only.aiff" -ar 16000 -ac 1 -c:a pcm_s16le "${TMP_DIR}/en_only.wav"

say -v "Eddy (English (US))" -o "${TMP_DIR}/mix_en.aiff" \
  "Hello team, before we dive into the details, let us review our architecture milestones and hardware verification timeline for this quarter."
say -v "Damayanti" -o "${TMP_DIR}/mix_id.aiff" \
  "Baik, sekarang kita bahas kendala teknis yang muncul saat rapat dengan klien kemarin pagi dan langkah perbaikannya."
ffmpeg -y -loglevel error -f lavfi -i anullsrc=r=16000:cl=mono -t 0.8 -c:a pcm_s16le "${TMP_DIR}/sil08.wav"
ffmpeg -y -loglevel error -i "${TMP_DIR}/mix_en.aiff" -ar 16000 -ac 1 -c:a pcm_s16le "${TMP_DIR}/mix_en.wav"
ffmpeg -y -loglevel error -i "${TMP_DIR}/mix_id.aiff" -ar 16000 -ac 1 -c:a pcm_s16le "${TMP_DIR}/mix_id.wav"
ffmpeg -y -loglevel error -i "${TMP_DIR}/mix_en.wav" -i "${TMP_DIR}/sil08.wav" -i "${TMP_DIR}/mix_id.wav" \
  -filter_complex "[0:a][1:a][2:a]concat=n=3:v=0:a=1" "${TMP_DIR}/mixed_en_to_id.wav"

say -v "Damayanti" -o "${TMP_DIR}/t1.aiff" "Pertemuan hari ini fokus pada stabilitas sistem."
say -v "Eddy (English (US))" -o "${TMP_DIR}/t2.aiff" "Please double check the offline transcription queue and export formats."
say -v "Damayanti" -o "${TMP_DIR}/t3.aiff" "Terima kasih semuanya, kita lanjutkan besok pagi."
ffmpeg -y -loglevel error -f lavfi -i anullsrc=r=16000:cl=mono -t 8.0 -c:a pcm_s16le "${TMP_DIR}/sil8.wav"
ffmpeg -y -loglevel error -i "${TMP_DIR}/t1.aiff" -ar 16000 -ac 1 -c:a pcm_s16le "${TMP_DIR}/t1.wav"
ffmpeg -y -loglevel error -i "${TMP_DIR}/t2.aiff" -ar 16000 -ac 1 -c:a pcm_s16le "${TMP_DIR}/t2.wav"
ffmpeg -y -loglevel error -i "${TMP_DIR}/t3.aiff" -ar 16000 -ac 1 -c:a pcm_s16le "${TMP_DIR}/t3.wav"
ffmpeg -y -loglevel error -i "${TMP_DIR}/t1.wav" -i "${TMP_DIR}/sil8.wav" -i "${TMP_DIR}/t2.wav" -i "${TMP_DIR}/sil8.wav" -i "${TMP_DIR}/t3.wav" \
  -filter_complex "[0:a][1:a][2:a][3:a][4:a]concat=n=5:v=0:a=1" "${TMP_DIR}/mixed_turns_with_silence.wav"

say -v "Eddy (English (US))" -o "${TMP_DIR}/l1.aiff" \
  "Good morning everyone. Before we begin today's product review, let us walk through our quarterly engineering milestones, performance targets, server uptime metrics, and customer onboarding feedback from the last three weeks of deployment across all regions."
say -v "Damayanti" -o "${TMP_DIR}/l2.aiff" \
  "Baik, sekarang kita beralih ke laporan proyek di Jakarta. Kemarin tim lapangan sudah menyelesaikan pengujian perangkat keras dan mencatat beberapa masukan penting dari klien terkait kestabilan koneksi jaringan dan kecepatan pemrosesan data."
ffmpeg -y -loglevel error -f lavfi -i anullsrc=r=16000:cl=mono -t 1.0 -c:a pcm_s16le "${TMP_DIR}/sil1.wav"
ffmpeg -y -loglevel error -i "${TMP_DIR}/l1.aiff" -ar 16000 -ac 1 -c:a pcm_s16le "${TMP_DIR}/l1.wav"
ffmpeg -y -loglevel error -i "${TMP_DIR}/l2.aiff" -ar 16000 -ac 1 -c:a pcm_s16le "${TMP_DIR}/l2.wav"
ffmpeg -y -loglevel error -i "${TMP_DIR}/l1.wav" -i "${TMP_DIR}/sil1.wav" -i "${TMP_DIR}/l2.wav" \
  -filter_complex "[0:a][1:a][2:a]concat=n=3:v=0:a=1" "${TMP_DIR}/long_en_to_id.wav"

python3 - "${WORKER}" "${Q8_MODEL}" "${VAD_MODEL}" "${TMP_DIR}" <<'PYEOF'
import json
import re
import subprocess
import sys

worker, model, vad_model, tmp_dir = sys.argv[1:5]

clips = [
    ("id_only", f"{tmp_dir}/id_only.wav",
     ["selamat", "pagi", "progres", "proyek", "aplikasi", "rekaman", "audio", "jadwal", "rilis", "minggu"]),
    ("en_only", f"{tmp_dir}/en_only.wav",
     ["good", "morning", "reviewing", "audio", "recording", "pipeline", "preparing", "next", "week", "release"]),
    ("mixed_en_to_id", f"{tmp_dir}/mixed_en_to_id.wav",
     ["hello", "team", "architecture", "milestones", "hardware", "verification", "timeline",
      "sekarang", "bahas", "kendala", "teknis", "rapat", "klien", "kemarin", "perbaikannya"]),
    ("mixed_turns_with_silence", f"{tmp_dir}/mixed_turns_with_silence.wav",
     ["pertemuan", "fokus", "stabilitas", "sistem",
      "please", "double", "check", "offline", "transcription", "queue", "export", "formats",
      "terima", "kasih", "semuanya", "lanjutkan", "besok"]),
    ("long_en_to_id", f"{tmp_dir}/long_en_to_id.wav",
     ["engineering", "milestones", "performance", "onboarding", "feedback",
      "jakarta", "lapangan", "pengujian", "perangkat", "kestabilan", "jaringan", "kecepatan"]),
]

strategies = ["standard", "standard_vad", "vad_per_chunk"]

print("\n=== BENCHMARK RESULTS (ggml-large-v3-turbo-q8_0, Metal, --language auto) ===")
for clip_name, wav_path, keywords in clips:
    print(f"\n--- Clip: {clip_name} ---")
    for strat in strategies:
        cmd = [worker, "--model", model, "--audio", wav_path, "--language", "auto", "--strategy", strat]
        if strat != "standard":
            cmd.extend(["--vad-model", vad_model])
        proc = subprocess.run(cmd, capture_output=True, text=True, check=True)
        segments = []
        completed = {}
        for line in proc.stdout.splitlines():
            obj = json.loads(line)
            if obj.get("type") == "segment":
                segments.append(obj)
            elif obj.get("type") == "completed":
                completed = obj
        full_text = " ".join(s["text"] for s in segments)
        tokens = set(re.findall(r"[a-zA-Z0-9]+", full_text.lower()))
        hits = sum(1 for kw in keywords if kw in tokens)
        pct = (hits * 100.0) / len(keywords)
        langs = completed.get("detectedLanguages", [])
        elapsed_ms = completed.get("elapsedMs", 0)
        print(f"[{strat:13s}] hit={hits:2d}/{len(keywords)} ({pct:5.1f}%) | segs={len(segments):2d} | langs={langs} | time={elapsed_ms}ms")
        print(f"    text: {full_text}")
PYEOF
