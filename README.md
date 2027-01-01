<p align="center">
  <img src="assets/keyspeak-logo.png" alt="KeySpeak Logo" width="160" />
</p>

# KeySpeak

Free, open-source, 100% local speech-to-text utility for **macOS** and **Windows**.

Press your chosen key, speak, and **KeySpeak** transcribes your voice locally on your device and pastes the text directly into any active app—with zero paid AI APIs and zero cloud uploads.

## Download

Pre-built apps for both platforms are available on **[GitHub Releases](https://github.com/Asadjafri9/KeySpeak/releases/latest)**:

- **macOS (Apple Silicon):** Download `KeySpeak-macOS.zip`, unzip, move `KeySpeak.app` to `/Applications`, and install `whisper-cpp` (`brew install whisper-cpp`) if using the Whisper Local engine. *(For ad-hoc signed builds, right-click → **Open**, or run `xattr -dr com.apple.quarantine /Applications/KeySpeak.app`.)*
- **Windows (x64):** Download `KeySpeak-Windows-x64.zip`, unzip, and run `KeySpeak.exe` *(self-contained; no `.NET` SDK required)*. On first launch, click **Install whisper.cpp (1-Click)** in Settings and download a model. *(If Windows SmartScreen prompts for an unsigned app, click **More info → Run anyway**.)*

## Features

- **Set Any Hotkey**:
  - **macOS:** `Right Option (⌥)` (default), `Right Command (⌘)`, `Fn / Globe`, `F5`, `Option + Space`, or **Set Custom Key**.
  - **Windows:** `Right Alt` (default), `Right Ctrl`, `Right Win`, `F5`, `Alt + Space`, or **Set Custom Key**.
- **Hold to Lock, Hold to Talk, or Tap Toggle**:
  - **Hold to Lock (default)**: Starts listening immediately on key press. Release early to transcribe right away, or keep holding for 1.5s (configurable: `1s` / `1.5s` / `2s` / `3s`) to lock hands-free and continue listening until you press once more to stop.
  - **Hold to Talk**: Hold while speaking and release to transcribe.
  - **Tap Toggle**: Press once to start and press again to stop.
- **100% Free Local Engines (No Paid API Keys)**:
  - **Whisper Local (`whisper.cpp` with Apple Silicon Metal GPU on macOS & `whisper-server.exe` on Windows)**: Supports `Large v3 Turbo (Quantized)` (recommended), `Large v3 Turbo (Full)`, `Large v3 (Maximum Accuracy)`, `Medium (English)`, and `Base (English Fast)`, with 1-click download inside Settings.
  - **Apple Built-in Speech (`SFSpeechRecognizer`)**: Instant, zero-download on-device option on macOS.
- **Accuracy Boosters**:
  - **Custom Vocabulary** (`--prompt` biasing + Apple `contextualStrings`) for names, jargon, and technical terms.
  - **Exact Auto-Replace Rules** to automatically correct recurring misheard words.
- **Floating HUD & Auto-Paste**: Click-through live audio level indicator while speaking and automatic paste (`Cmd+V` on macOS, `Ctrl+V` on Windows) into whichever app you're typing in.

---

## Build from Source — macOS

### Requirements
- **macOS 14.0 (Sonoma) or later** (Apple Silicon recommended)
- **Xcode Command Line Tools** or **Xcode** (Swift 5.9+)
- **[Homebrew](https://brew.sh)** (`brew install whisper-cpp` for Whisper Local)

### Build & Launch

```bash
git clone https://github.com/Asadjafri9/KeySpeak.git
cd KeySpeak/macos
./scripts/build_app.sh
open build/KeySpeak.app
```

Or copy to `/Applications`:

```bash
cp -R build/KeySpeak.app /Applications/
open /Applications/KeySpeak.app
```

### First-Run Configuration (macOS)
1. **Grant macOS Permissions** under **Permissions & Local Setup**:
   - **Microphone**: Required to record your voice.
   - **Accessibility**: Required for global hotkeys and automatic `Cmd+V` pasting (`System Settings → Privacy & Security → Accessibility`).
   - **Speech Recognition**: Only if selecting **Apple Built-in Speech**.
2. **Download a Whisper Model** in Settings (stored in `~/Library/Application Support/KeySpeak/`).

---

## Build from Source — Windows

### Requirements
- **Windows 10 / 11 (x64)**
- **[.NET 8 SDK](https://dotnet.microsoft.com/download/dotnet/8.0)** (only needed when building from source)

### Build & Run

```powershell
git clone https://github.com/Asadjafri9/KeySpeak.git
cd KeySpeak
dotnet run --project windows\KeySpeak.App\KeySpeak.App.csproj -c Release
```

Or publish a standalone folder:

```powershell
dotnet publish windows\KeySpeak.App\KeySpeak.App.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=false -o dist\KeySpeak-Windows-x64
```

### First-Run Configuration (Windows)
1. KeySpeak runs in the **Windows system tray** (double-click tray icon to open Settings).
2. Click **Install whisper.cpp (1-Click)** in Settings to automatically download `whisper-server.exe` and `whisper-cli.exe` into `%APPDATA%\KeySpeak\bin\`.
3. Download a Whisper model (stored in `%APPDATA%\KeySpeak\models\`).
4. Press `Right Alt` to test! *(Note: Windows UIPI prevents standard apps from sending `Ctrl+V` into elevated Administrator windows; KeySpeak still copies the text to your clipboard so you can paste manually.)*

---

## Development & Tests

**macOS:**
```bash
cd macos
swift test
```

**Windows:**
```powershell
dotnet test windows\KeySpeak.sln -c Release
```

## License

MIT — see [LICENSE](LICENSE).
