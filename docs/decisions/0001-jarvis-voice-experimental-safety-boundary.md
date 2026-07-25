# ADR 0001: Jarvis Voice experimental safety boundary

- Status: accepted
- Date: 2026-07-25
- Scope: `apps/JarvisVoice`

## Context

A voice transcript is fallible and can be triggered by unintended speech. The
prototype previously combined noninteractive approval with
`danger-full-access` and a direct desktop-control instruction. It also lacked a
single privacy contract for logs, crash evidence, temporary audio, and cloud
question routing.

The app is useful as a local-first research surface, but its current menu bar
does not provide a typed action review or confirmation flow.

## Decision

1. Jarvis Voice remains an experimental private preview.
2. The native Codex launcher uses `workspace-write`, a dedicated
   `JarvisWorkspace`, stdin command transport, and a refusal contract for
   desktop UI, accounts, credentials, installation, system settings, and
   out-of-workspace files.
3. Risky command classes stop before provider launch. They remain blocked until
   a real confirmation UI exists.
4. Desktop actions are not inferred from model prose. A future implementation
   must use typed allowlisted actions, native validation against fresh state,
   and risk-based confirmation.
5. Apple wake/command speech requires on-device recognition. Optional Whisper
   is loopback-only, deadline-bound, cancellable, and uses private,
   short-lived audio files.
6. Gemini question routing is disabled by default and requires both explicit
   opt-in and an available Keychain/environment key. Requests set
   server-side storage to false. Disabled or failed routing falls back to the
   contained Codex path.
7. Full notification and spoken result content are separate opt-ins.
8. Default operational logging is content-free. The standard diagnostics
   collector reconstructs only allowlisted fields and never uploads.
9. The component cannot leave experimental status until native CI,
   provenance, crash, route-change, sleep/wake, reconnect, signing, rollback,
   and runbook gates pass.

## Consequences

- Existing arbitrary desktop-control behavior is intentionally unavailable.
- A routine app/media utterance can reach the contained agent, but the native
  contract prevents direct desktop manipulation.
- Users must make a conscious privacy choice before questions can go to
  Gemini or result text can appear in speech/notifications.
- Diagnostics are less rich than a raw log or crash report, but are safer to
  retain and share.
- Historical crash evidence is a release gate, not proof that the latest
  source has the same defect.

## Deferred design

The typed desktop-action broker, action allowlist, confirmation surface,
localized risk copy, audit receipts, and UI-state validation will be specified
and tested as a separate package.

See the [improvement plan](../development/jarvis-voice-improvement-plan.md) and
[operations runbook](../operations/jarvis-voice-logging-and-diagnostics.md).
