# Jarvis Voice

Jarvis Voice is an **experimental macOS private preview** for hands-free
OpenJarvis tasks. It is a menu-bar app, not a supported OpenJarvis release or a
general desktop-automation product.

Read the [user guide](../../docs/user-guide/jarvis-voice.md), the
[logging and diagnostics runbook](../../docs/operations/jarvis-voice-logging-and-diagnostics.md),
and the [improvement plan](../../docs/development/jarvis-voice-improvement-plan.md)
before using it with real data.

## Current safety boundary

- Listening arms only when the display and console session are active, a new
  physical HID event has been observed, and the selected physical microphone
  is connected.
- Apple speech recognition is required to support on-device recognition.
- Optional local Whisper runs as a loopback-only child process. While armed, it
  keeps at most six seconds of copied PCM buffers in memory so that a command
  spoken in the wake utterance is not clipped.
- Command audio is written only for local Whisper inference, inside a mode
  `0700` temporary directory as a mode `0600` WAV file, and removed immediately
  after it is read. Stale WAV files older than one hour are removed at startup.
- Codex receives the command as stdin data and starts in the dedicated
  `JarvisWorkspace` directory with approvals disabled and the
  `workspace-write` sandbox. Its native prompt requires refusal of desktop UI,
  account, credential, system-setting, installation, and out-of-workspace
  actions.
- Commands classified as destructive, financial, communicative, credential,
  installation, or system-power actions stop at “Confirmation Required.”
  There is no confirmation UI yet, so those commands are not executed.
- Questions use the route selected in the control panel: contained Codex
  (default), Grok 4.5, Gemini Flash, OpenRouter, or an explicit
  Grok → Gemini → Codex fallback. OpenRouter exposes a refreshable model
  catalog plus manual model-ID entry. Cloud requests disable server-side
  storage where the provider API supports it.
- Complete question answers are spoken by default. Notification content remains
  hidden unless enabled separately.
- With history enabled, the control panel stores at most 100 request/answer
  text records in a private local file. Disabling history clears the file.

These controls do not make a fallible transcript equivalent to trusted input.
Typed, allowlisted, confirmation-aware desktop actions remain deferred.

## Requirements

- macOS 13 or newer;
- Apple Command Line Tools or Xcode;
- microphone and Speech Recognition permission;
- a physical input device. The current preview auto-selects
  `G435 Wireless Gaming Headset` when no UID was previously saved;
- an installed and authenticated `codex` executable for agent tasks;
- optional: `whisper-server` plus a compatible local model;
- optional: an xAI, Gemini, or OpenRouter API key for the corresponding cloud
  question route.

The native control panel includes a dedicated Models tab for provider/model
selection and write-only Keychain credential entry, plus microphone, history,
and Russian/English voice settings. Signed/notarized distribution remains
deferred.

## Build and verify

From this directory:

```bash
make test
make verify
open ".build/Jarvis Voice.app"
```

`make test` builds every `Tests/*.m` executable with warnings as errors and
runs the diagnostics privacy test. `make verify` creates an ad-hoc signed app,
validates its property list, verifies its signature, and checks the microphone
entitlement.

To install without writing to the system Applications directory:

```bash
make install INSTALL_DIR="$HOME/Applications"
```

## Configuration

Settings use the `com.andrej.jarvisvoice` defaults domain.
Open the control panel from the menu-bar item with **Open Jarvis Voice…**.

| Key | Default | Meaning |
|---|---:|---|
| `JVOSelectedMicrophoneUID` | unset | Pinned physical CoreAudio input UID; the G435 is auto-selected when present. |
| `JVOLocalWhisperExecutablePath` | auto-detect | Absolute `whisper-server` path. |
| `JVOLocalWhisperModelPath` | auto-detect | Absolute compatible Whisper model path. |
| `JVOQuestionProvider` | `codex` | Question route: `codex`, `xai`, `gemini`, `openrouter`, or `automatic`. |
| `JVOOpenRouterModel` | `openrouter/auto` | Exact OpenRouter model ID used for OpenRouter questions. |
| `JVOConversationHistoryEnabled` | `true` | Saves up to 100 local request/answer records; disabling clears them. |
| `JVOShowNotificationContent` | `false` | Shows provider result text in notifications. |
| `JVOSpeakResponseContent` | `true` | Speaks complete question answers aloud. |
| `JVOLogTranscripts` | `false` | Sensitive developer mode that writes transcripts to unified logging. |
| `JVORussianVoiceIdentifier` | auto | Preferred installed Russian system voice. |
| `JVOEnglishVoiceIdentifier` | auto | Preferred installed English system voice. |

Example local-Whisper configuration:

```bash
defaults write com.andrej.jarvisvoice JVOLocalWhisperExecutablePath \
  -string "/opt/homebrew/bin/whisper-server"
defaults write com.andrej.jarvisvoice JVOLocalWhisperModelPath \
  -string "/path/to/a/local/model.bin"
```

Do not put API keys in defaults. Paste xAI, Gemini, or OpenRouter keys into the
write-only fields under **Models**, or store `XAI_API_KEY`, `GEMINI_API_KEY`, or
`OPENROUTER_API_KEY` as generic passwords under the Keychain service
`Jarvis Voice Keys`. The panel reports only each credential source; it never
reads a saved key back into the UI. Consumer Grok/X, Google AI, or model-vendor
subscriptions do not automatically provide developer API access; credentials
and billing remain separate.

## Diagnostics

Preview the collection contract:

```bash
python3 Scripts/collect_diagnostics.py --preview
```

Create a local archive for the last 30 minutes:

```bash
python3 Scripts/collect_diagnostics.py --since-minutes 30
```

The collector never uploads. It creates a mode `0600` archive containing
allowlisted content-free events, build/system metadata, configuration-presence
booleans, and allowlisted crash metadata. It excludes audio, transcripts,
prompts, results, raw stderr/stdout, credentials, paths, device UIDs, network
addresses, and identity.

## Release gates still open

- route-change, sleep/wake, device reconnect, and repeated start/stop soak;
- reproduction or closure of the historical 0.1.0 audio-thread crash;
- measured English/Russian STT quality and pre-roll tuning;
- signed/notarized artifacts, retained symbols, update, rollback, and uninstall;
- a typed desktop-action broker with risk-based confirmation.
