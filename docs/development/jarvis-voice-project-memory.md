# Jarvis Voice project memory

- Last updated: 2026-07-25
- Current phase: Package B implementation
- Primary plan: [Jarvis Voice improvement plan](jarvis-voice-improvement-plan.md)

## Current objective

Deliver a safe, testable, documented private preview of the native macOS voice
assistant with privacy-safe diagnostics and durable verification gates.

## Accepted decisions

- JarvisVoice remains experimental until its safety, native CI, privacy,
  diagnostics, and route/crash gates pass.
- The native Codex path defaults to workspace containment rather than
  unrestricted host access.
- Arbitrary desktop automation is deferred to a typed, allowlisted,
  confirmation-aware native action boundary.
- Operational logs and standard diagnostic bundles contain no voice or model
  content.
- Local Whisper must have a deadline, exactly-once completion, bounded output,
  cancellation, late-result suppression, private temporary storage, and direct
  tests.
- Broad streaming and session-store fixes are separate packages, not hidden
  inside the JarvisVoice change.
- Git history is preserved through additive commits and refs only.

## Delivered outcomes

- Two audit rounds completed with three independent reviewer roles.
- All three reviewers selected the same staged Package B.
- The baseline and acceptance gates are recorded in the improvement plan.

## Open questions

- What measured pre-roll duration gives acceptable same-utterance wake-command
  capture with the least retained pre-wake audio?
- Which English/Russian STT strategy meets accuracy and latency targets on the
  supported Mac hardware?
- Which desktop action types belong in the first allowlist, and which always
  require confirmation?
- Is JarvisVoice an internal companion only, or will it receive a signed,
  notarized distribution channel?
- What route-change and sleep/wake soak duration is required before beta?

## Next gates

1. Contain and test the clean Codex broker boundary.
2. Finish and test the in-progress local transcription lifecycle.
3. Make the complete native suite and app verification pass.
4. Add macOS CI and privacy-safe diagnostics.
5. Update this memory with commits, checks, and unresolved risks.

## Safe memory policy

Record user-visible requests, delivered outcomes, decisions, assumptions,
unresolved questions, verification results, and useful links. Do not record
credentials, personal paths, live logs, raw crash reports, voice content,
private source data, or hidden reasoning.
