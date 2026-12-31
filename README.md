<p align="center">
  <img src="assets/keyspeak-logo.png" alt="KeySpeak Logo" width="160" />
</p>

# KeySpeak

Free, open-source, 100% local speech-to-text menu bar app for macOS.

Press and hold your chosen key, speak, and **KeySpeak** transcribes your voice locally on your Mac and pastes the text directly into any active app—with zero paid AI APIs.

## Features

- **Set Any Hotkey**: Choose `Right Option (⌥)` (default), `Right Command (⌘)`, `Fn / Globe`, `F5`, `Option + Space`, or click **Set Custom Key** to bind any key or shortcut.
- **Hold to Lock, Hold to Talk, or Tap Toggle**:
  - **Hold to Lock (default)**: Starts listening immediately on key press. Release early to transcribe right away, or keep holding for 1.5s (configurable: `1s` / `1.5s` / `2s` / `3s`) to lock hands-free and continue listening until you press once more to stop.
  - **Hold to Talk**: Hold while speaking and release to transcribe.
  - **Tap Toggle**: Press once to start and press again to stop.
- **100% Free Local Engines (No Paid API Keys)**:
  - **Whisper Local (`whisper.cpp` with Apple Silicon Metal GPU)**: Supports `Large v3 Turbo (Quantized)` (recommended), `Large v3 Turbo (Full)`, `Large v3 (Maximum Accuracy)`, `Medium (English)`, and `Base (English Fast)`, with 1-click download inside Settings.
  - **Apple Built-in Speech (`SFSpeechRecognizer`)**: Instant, zero-download on-device fallback.
- **Accuracy Boosters**:
  - **Custom Vocabulary** (`--prompt` biasing + Apple `contextualStrings`) for names, jargon, and technical terms.
  - **Exact Auto-Replace Rules** to automatically correct recurring misheard words.
- **Floating HUD & Auto-Paste**: Live audio level indicator while speaking and automatic paste (`Cmd+V`) into whichever app you're typing in.

## Requirements

- **macOS 14.0 (Sonoma) or later** (Apple Silicon recommended for fast Metal-accelerated Whisper transcription)
- **Xcode Command Line Tools** or **Xcode** (Swift 5.9+)
- **[Homebrew](https://brew.sh)** (for `whisper-cpp` if using the Whisper Local engine)

## Setup & Installation

### 1. Install `whisper.cpp` (for Whisper Local)

If you want to use the default **Whisper Local** engine, install `whisper-cpp` via Homebrew:

```bash
brew install whisper-cpp
```

> **Note:** If you skip this step, you can still use **Apple Built-in Speech** in KeySpeak's Settings. If `whisper-cli` is installed in a custom location (outside `/opt/homebrew/bin` or `/usr/local/bin`), you can specify its path in Settings.

### 2. Build the App

Clone the repository and run the build script:

```bash
git clone https://github.com/Asadjafri9/KeySpeak.git
cd KeySpeak
./scripts/build_app.sh
```

This builds a release binary and creates an ad-hoc signed macOS app bundle at `build/KeySpeak.app`.

### 3. Launch (and Optionally Install to Applications)

Run directly from the build folder:

```bash
open build/KeySpeak.app
```

Or copy it to `/Applications` first:

```bash
cp -R build/KeySpeak.app /Applications/
open /Applications/KeySpeak.app
```

## First-Run Configuration

KeySpeak runs as a **menu bar utility** (waveform icon in the top-right macOS menu bar) with no Dock icon. On first launch, the **Settings** window opens automatically if required permissions are missing (you can also open it anytime via the menu bar icon → **Settings & Key Setup...**).

1. **Grant macOS Permissions** (under **Permissions & Local Setup**):
   - **Microphone**: Required to record your voice.
   - **Accessibility**: Required for global hotkeys (`Right Option (⌥)`, etc.) and automatic `Cmd+V` pasting into other apps. Enable KeySpeak in **System Settings → Privacy & Security → Accessibility**.
   - **Speech Recognition**: Only required if you select **Apple Built-in Speech**.
2. **Download a Whisper Model** *(if using Whisper Local)*:
   - In Settings, pick a model (default: `Large v3 Turbo (Quantized)`, ~574 MB) and click download.
   - Models and configuration are stored locally in `~/Library/Application Support/KeySpeak/`.
3. **Test**:
   - Hold `Right Option (⌥)` to start listening immediately: release early to transcribe right away, or hold for ~1.5 seconds until it locks hands-free, release the key and speak freely, then press `Right Option (⌥)` once more to stop, transcribe, and paste (or click **Test Microphone** in Settings).

## Development & Tests

Run the unit test suite:

```bash
swift test
```

## License

MIT — see [LICENSE](LICENSE).
