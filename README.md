# Giga

Giga is a native macOS dual-track audio recording utility and offline transcription app built with SwiftUI, Core Audio, and `whisper.cpp` (Metal). It records your microphone (mono) and system audio (stereo) simultaneously at 48 kHz using **Core Audio Process Taps**—without requiring ScreenCaptureKit or Screen Recording permission—and transcribes recordings locally on-device with support for English, Indonesian, and mixed conversations.

## Requirements

- **macOS 14.2** or later (Core Audio Process Tap support)
- **Apple Silicon** recommended for Metal-accelerated offline transcription
- To build from source: **Xcode / Swift 6.0**, **CMake**, and **Git**

## Quick Start

### Build and Launch

```bash
# Build whisper.cpp worker (if needed), build release GigaApp, bundle & ad-hoc sign Giga.app
./Scripts/bundle-app.sh

# Launch the app
open build/Giga.app
```

Optional environment variables:

- `BUILD_CONFIG=debug` — build a debug bundle instead of `release`.
- `GIGA_SIGN_IDENTITY="Developer ID Application: ..."` — sign `Giga.app` and `GigaWhisperWorker` with a specific signing identity (defaults to ad-hoc `-`).

To build only the Metal `whisper.cpp` helper binary (`build/helpers/GigaWhisperWorker`), run:

```bash
./Scripts/build-whisper.sh
```

### Permissions

On first use, grant Giga the required macOS permissions (also accessible from **Settings → Permissions & Storage**):

1. **Microphone** — required when capturing your microphone input.
2. **System Audio Recording** — required for Core Audio Process Tap capture of audio playing on your Mac (no Screen Recording permission is used).

## Using Giga

### Recording

You can control recording from the **main window**, the **menu bar pill timer**, or **global keyboard shortcuts**:

| Action | Default Shortcut |
|---|---|
| Start / Stop Recording | `⌃⌥R` |
| Pause / Resume Recording | `⌃⌥P` |

- Closing the main window hides Giga into the menu bar so recording can continue uninterrupted. Use **Open Giga** from the menu bar item to reopen the window.
- When recording or paused, the menu bar displays an elapsed timer pill badge with recording/paused indicators.
- Customize shortcuts, toggle global shortcut registration (**Enable Recording Utility Global Shortcuts**), pick a specific microphone device, or enable/disable either audio source in **Settings**.

### Reliability & Disk Space Safeguards

- Audio streams incrementally into 60-second raw 48 kHz Int16 PCM staging segments (`fsync` every 2 seconds) and encodes to 48 kHz AAC (`.m4a`) tracks (`microphone.m4a`, `system.m4a`, and `playback/mixed.m4a`) when stopped.
- Staging files are kept until finalization completes and verifies; interrupted sessions are automatically recovered on next launch (or can be retried via **Retry Finalization** if encoding fails).
- Disk space checks enforce:
  - **500 MB** minimum free space to start recording
  - **4.5 GB** recommended free space for a 3-hour recording
  - **1 GB** low-space warning banner during recording
  - **250 MB** critical threshold that automatically stops and saves the recording

### Library, Playback, Import & Export

- **Search:** Filter recorded and imported items from the search field in the **Recordings** sidebar.
- **Playback:** Play back any ready recording with track switching (**Mixed**, **Microphone**, **System Audio**, **Original** when available), seeking, and playback speed (`1.0x`, `1.25x`, `1.5x`, `2.0x`).
- **Import:** Drag and drop audio files onto the **Recordings** list, or use the `⋯` library menu → **Import Audio…**. Supported formats: `.m4a`, `.wav`, `.mp3`, `.aac`, `.caf`, `.aiff`, `.aif`, `.flac`.
- **Export Audio:** From a recording's `⋯` actions menu → **Export**:
  - Recorded items: **Mixed Audio (.m4a)**, **Mixed Audio (.wav)**, or **Separate Original Tracks (.m4a)**
  - Imported items: **Original Imported File** or **Convert to WAV (.wav)**
- **Manage:** Rename recordings or move them to the Trash from the `⋯` actions menu. Expand **Audio & Capture Details** for size, format, sample rate, dropped buffer counts, write errors, device recoveries, and warnings.

### Offline Transcription

1. Select a recording and click **Transcribe** (or **Download Model & Transcribe** if required models are not yet installed).
2. Models are downloaded directly in-app (or managed in **Settings → Offline Transcription**) and verified by SHA-256:
   - **Large v3 Turbo (Q8_0 — Default)** — ~874 MB
   - **Large v3 Turbo (Q5_0 — Compact)** — ~574 MB
   - **Large v3 Turbo (FP16 — Full Precision)** — ~1.62 GB
   - **Silero VAD (v6.2.0)** — ~0.9 MB (required for VAD strategies)
3. Configure defaults in **Settings** or override the language per run from the Transcript `⋯` menu:
   - **Language Modes:** `Auto / Mixed (ID + EN)`, `Indonesian (id)`, `English (en)`
   - **Strategies:** `VAD Per-Chunk Mixed (Recommended)`, `Standard + Silero VAD`, `Standard (Single Pass)`
4. Active transcriptions are automatically deferred whenever a recording starts and resume after capture stops.
5. Click any transcript segment to seek playback to its timestamp. Export transcripts from the Transcript `⋯` menu → **Export Transcript** as `.txt`, `.json`, or `.srt`.

## Data Locations

- **Recordings & Transcripts:** `~/Library/Application Support/Giga/Recordings/`
- **Downloaded Models:** `~/Library/Application Support/Giga/Models/`

Both directories can be opened directly from **Settings** via **Reveal in Finder**.

## Development & Verification

```bash
# Run unit tests
swift test

# Milestone 1 checks (tests, 3-hour synthetic soak, bundle & zero-ScreenCaptureKit check)
./Scripts/verify-m1.sh

# Milestone 2 checks (tests, offline Metal Whisper E2E test, bundle & Metal linkage check)
./Scripts/verify-m2.sh
```
