# Jarvis Voice logging and diagnostics

This runbook defines the operational evidence boundary for the experimental
Jarvis Voice macOS app. The default goal is useful state diagnosis without
capturing what the user said or what a model returned.

## Logging contract

The unified-log subsystem is `com.andrej.jarvisvoice`.

| Category | Content-free purpose |
|---|---|
| `lifecycle` | permission and listening startup state |
| `voice` | presence, capture, routing, job state, and error codes |
| `wake` | wake detector lifecycle and character counts |
| `local-whisper` | worker lifecycle, bounded result state, and cleanup counts |

Default events may contain schema-stable state, booleans, counts, durations,
ephemeral operation identifiers, model route names, and allowlisted error
domains/codes. They must not contain:

- transcript, command, prompt, response, notification, or spoken content;
- tool arguments or results;
- raw stdout or stderr;
- audio or waveform data;
- credentials, cookies, authorization values, or environment contents;
- full personal paths, CoreAudio UIDs, network addresses, or durable identity.

`JVOLogTranscripts=true` is a separate sensitive developer mode. It is not
enabled by the app, tests, CI, or collector. Standard diagnostics discard the
transcript event even if the mode was enabled.

macOS controls unified-log retention. Jarvis Voice does not copy default
runtime logs into its own persistent database.

## Persistent local metadata

The job store keeps at most 100 metadata records under the user Application
Support directory. Each record is limited to job ID, state, timestamps, and a
bounded provider thread ID. Commands, prompts, result text, stderr, and
environment values are not stored. The directory is mode `0700` and the JSON
file is mode `0600`.

The optional Gemini key is read from the process environment for development
or from Keychain. It is never written to defaults, logs, job history, or the
diagnostic archive.

## Preview before collection

From `apps/JarvisVoice`:

```bash
python3 Scripts/collect_diagnostics.py --preview
```

Preview mode does not read logs and creates no files.

## Create a diagnostic archive

```bash
python3 Scripts/collect_diagnostics.py --since-minutes 30
```

The time window is required to remain between 1 and 1440 minutes. The command
creates a new `jarvisvoice-diagnostics-*.tar.gz` archive in the current
directory with mode `0600`; it refuses to overwrite an existing file and never
uploads.

The archive contains:

- `manifest.json`: schema version, collection window, macOS/architecture,
  build identifiers when available, Git source revision, configuration
  **presence** booleans, and record counts;
- `events.jsonl`: only allowlisted event names and fields reconstructed from
  the Jarvis Voice subsystem;
- `crashes.jsonl`: only allowlisted Jarvis Voice crash metadata such as app
  version, exception type/signal, termination namespace/code, OS version,
  uptime, and faulting thread number.

It excludes job history, raw `.ips` reports, raw unified-log lines, microphone
audio, temporary WAV files, provider payloads, model output, prompts,
transcripts, stderr/stdout, environment contents, secrets, full paths, device
UIDs, network addresses, and identity.

Treat the resulting archive as private even though it is redacted. Inspect it
locally before sharing it. Runtime and diagnostic artifacts must never be
committed to Git.

## Live investigation

For a local developer investigation:

```bash
log stream --style compact \
  --predicate 'subsystem == "com.andrej.jarvisvoice"'
```

This is a raw live view, not the support-bundle redaction boundary. Confirm
that `JVOLogTranscripts` is disabled before copying any output. Prefer the
collector for material that may be shared.

## Failure runbooks

### Permission failure

1. Confirm Microphone and Speech Recognition access in macOS Privacy &
   Security.
2. Toggle Listening off and on.
3. Capture a bounded diagnostic archive if status remains
   `Permissions Required`.

### Presence does not arm

1. Confirm the display is awake and the local console session is active.
2. Generate a new local HID event after wake.
3. Confirm the pinned physical microphone is connected.
4. Inspect content-free `presence` fields; do not add the device UID to a
   support report.

### Local Whisper failure

1. Confirm the configured executable and model exist locally.
2. Run the native tests; the app should fall back to Apple on-device speech.
3. Check `worker_ready`, `completed`, and error code events.
4. Confirm no WAV remains in the private temporary directory after a request.

### Agent/provider failure

1. Confirm Codex is installed and authenticated.
2. If Gemini was intentionally enabled, confirm the Keychain item is available.
3. Do not paste API keys, raw provider payloads, prompts, or stderr into an
   issue.
4. Use the diagnostic archive for state/error metadata.

### Crash

1. Record the exact source revision and app version/build.
2. Preserve the matching build archive and symbols outside Git.
3. Create a diagnostic archive; it summarizes recent Jarvis Voice `.ips`
   reports without copying stacks or paths.
4. Reproduce with route-change, start/stop, sleep/wake, and device reconnect
   stress before promoting a release.

## Verification

The collector privacy test injects synthetic transcript text, stderr, token,
personal path, and device UID sentinels, then verifies that none survive the
archive. It also checks archive/member modes, allowlisted crash metadata,
preview side effects, and overwrite refusal:

```bash
make -C apps/JarvisVoice test
```

The path-filtered macOS CI workflow runs this target and `make verify`. It does
not upload logs, crashes, audio, traces, or user-derived artifacts.
