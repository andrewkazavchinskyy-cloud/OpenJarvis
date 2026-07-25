# Jarvis Voice for macOS

Jarvis Voice is an **experimental, source-built private preview**. It listens
for a wake phrase on a physically attended Mac and turns a completed utterance
into a contained agent task. It is not part of the supported OpenJarvis
installer or desktop release.

## What happens after Listening is enabled

1. The app waits for an awake display, active console session, a fresh physical
   keyboard/mouse event, and the configured physical microphone.
2. Apple on-device speech recognition listens for English or Russian variants
   of “Hi Jarvis.”
3. A command ends on a supported end phrase such as “done,” “готово,”
   “конец,” or “выполняй,” or after a silence timeout.
4. If local Whisper is configured, it receives the buffered command audio and
   can replace the Apple transcript. Otherwise, the on-device Apple transcript
   is used.
5. The command classifier blocks action classes that need confirmation.
6. A permitted question uses the provider/model selected under **Models**.
   Contained Codex is the default; Grok, Gemini, OpenRouter, and an explicit
   Grok → Gemini → Codex fallback are available.
7. The menu bar shows task state. Complete question answers are spoken by
   default; action tasks use a short completion phrase.

The wake and command recognizers support on-device processing only. If the Mac
cannot provide it for the configured locale, the voice path reports an error
rather than silently switching Apple speech recognition to a network service.

## Audio and pre-roll

While the app is armed and local Whisper is available, it retains a rolling
copy of up to six seconds of microphone PCM data in memory. This captures words
spoken immediately after the wake phrase. The buffer is cleared on
cancellation, presence loss, or stop.

For local inference, the command is briefly written as a private temporary WAV
file. The file is removed as soon as it has been read into the local request,
and stale WAV files older than one hour are cleaned at startup. Audio is not
included in job history, operational logs, diagnostics, or CI artifacts.

## Local and cloud boundaries

Codex tasks receive the voice command and therefore may use the model/provider
configured by the local Codex installation. The native launcher confines the
process to `JarvisWorkspace` with the `workspace-write` sandbox and instructs
it to refuse desktop UI, account, credential, installation, system-setting,
and out-of-workspace actions.

Cloud question routing is opt-in. The **Models** tab selects contained Codex,
Grok 4.5, Gemini Flash, OpenRouter, or the automatic Grok → Gemini → Codex
fallback. OpenRouter supports its live model catalog and a manually entered
model ID. Provider keys are saved as generic passwords in macOS Keychain;
saved values are never read back into the UI. Cloud requests disable
server-side storage where the provider API supports it. Consumer subscriptions
remain separate from developer API credentials and billing.

The default app cannot control Spotify, games, browsers, settings, or other
applications. That functionality is intentionally deferred until commands can
be represented as typed actions, checked against an allowlist, validated
against fresh state, and confirmed according to risk.

## Privacy-sensitive options

Bounded local request/answer history and complete spoken question answers are
enabled by default. Cloud providers require explicit selection under
**Models**. Disabling history immediately clears its private local file.

Provider result text in notifications and transcript logging remain off by
default. Standard diagnostic bundles exclude audio, transcripts, prompts,
answers, credentials, and environment content regardless of these settings.

## Build and run

See the component
[README on GitHub](https://github.com/open-jarvis/OpenJarvis/tree/main/apps/JarvisVoice)
for requirements, configuration, and build commands. The required verification
sequence is:

```bash
make -C apps/JarvisVoice test
make -C apps/JarvisVoice verify
open "apps/JarvisVoice/.build/Jarvis Voice.app"
```

The menu bar provides Open Jarvis Voice, Listening, active task state, Stop
Current Task, launch at login, privacy settings, and Quit. The native panel
contains Requests, Chats, Models, Settings, and content-free Diagnostics tabs.

## Troubleshooting

- **Waiting for physical input:** use the local keyboard or pointing device
  after the display wakes. Remote/background activity does not arm listening.
- **Configured microphone unavailable:** connect the saved physical device or
  choose another input (or Automatic) in the control panel.
- **Permissions Required:** grant Microphone and Speech Recognition access in
  macOS Privacy & Security, then toggle Listening.
- **Local Whisper unavailable:** verify the executable and model settings. The
  app continues with Apple on-device transcription.
- **Cloud key required:** paste the xAI, Gemini, or OpenRouter key into its
  write-only field under **Models**. The app stores it under the
  `Jarvis Voice Keys` Keychain service and reports only its source/presence.
- **OpenRouter model unavailable:** refresh the catalog or type the exact model
  ID manually, then retry the question.
- **Agent cannot start:** verify the Codex CLI is installed and authenticated.
- **Confirmation Required:** the action was blocked. The preview has no
  confirmation UI and will not execute it.

For support evidence, use the
[logging and diagnostics runbook](../operations/jarvis-voice-logging-and-diagnostics.md).
Do not attach raw microphone recordings or unredacted unified logs.

## Maturity

The current binary remains experimental until the crash, route-change,
sleep/wake, device reconnect, provenance, signing, and rollback gates in the
[improvement plan](../development/jarvis-voice-improvement-plan.md) are closed.
