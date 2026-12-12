#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WHISPER_TAG="v1.9.6"
WHISPER_DIR="${ROOT_DIR}/ThirdParty/whisper.cpp"
WHISPER_BUILD="${WHISPER_DIR}/build-giga"
WORKER_SRC="${ROOT_DIR}/Sources/GigaWhisperWorker/main.cpp"
OUT_DIR="${ROOT_DIR}/build/helpers"
OUT_BIN="${OUT_DIR}/GigaWhisperWorker"

if [[ ! -d "${WHISPER_DIR}" ]]; then
  echo "Cloning whisper.cpp (${WHISPER_TAG})..."
  git clone --depth 1 --branch "${WHISPER_TAG}" https://github.com/ggml-org/whisper.cpp.git "${WHISPER_DIR}"
fi

echo "Configuring whisper.cpp with Metal acceleration..."
cmake -S "${WHISPER_DIR}" -B "${WHISPER_BUILD}" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.2 \
  -DBUILD_SHARED_LIBS=OFF \
  -DWHISPER_BUILD_EXAMPLES=OFF \
  -DWHISPER_BUILD_TESTS=OFF \
  -DWHISPER_BUILD_SERVER=OFF \
  -DGGML_METAL=ON \
  -DGGML_METAL_EMBED_LIBRARY=ON \
  -DGGML_METAL_USE_BF16=ON \
  -DGGML_BLAS_DEFAULT=ON \
  -DGGML_OPENMP=OFF

echo "Building whisper.cpp static libraries..."
cmake --build "${WHISPER_BUILD}" -j"$(sysctl -n hw.ncpu)"

STATIC_LIBS=()
while IFS= read -r lib; do
  STATIC_LIBS+=("${lib}")
done < <(find "${WHISPER_BUILD}" -name "lib*.a" | sort)

if [[ ${#STATIC_LIBS[@]} -eq 0 ]]; then
  echo "Error: No static libraries built in ${WHISPER_BUILD}" >&2
  exit 1
fi

mkdir -p "${OUT_DIR}"
echo "Linking GigaWhisperWorker..."
clang++ -std=c++17 -O3 -mmacosx-version-min=14.2 \
  -I"${WHISPER_DIR}/include" \
  -I"${WHISPER_DIR}/ggml/include" \
  "${WORKER_SRC}" \
  "${STATIC_LIBS[@]}" \
  -framework Accelerate \
  -framework Foundation \
  -framework Metal \
  -framework MetalKit \
  -o "${OUT_BIN}"

chmod +x "${OUT_BIN}"
echo "Built GigaWhisperWorker: ${OUT_BIN}"
"${OUT_BIN}" --help
