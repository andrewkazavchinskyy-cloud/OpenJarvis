# Jarvis Voice improvement plan

- Status: accepted for implementation
- Decision date: 2026-07-25
- Scope: the native macOS app in `apps/JarvisVoice` and the minimum project
  infrastructure needed to build, diagnose, and improve it safely.

## Objective

Turn the current native voice prototype into an evidence-driven private preview
without losing its local-first advantages or treating documentation as a
substitute for runtime safety.

This plan was selected after two review rounds:

1. independent architecture/security, reliability/operations, and
   product/documentation audits;
2. a cross-review in which every reviewer read the other reports, challenged
   its own assumptions, compared three implementation packages, and voted.

All three reviewers selected the same staged package described below.

## Baseline

The accepted baseline is commit `fc8d6ab8` on
`local/codex-app-server`, before the changes in this plan.

Evidence collected during planning:

- the branch was ten commits ahead of its fork tracking branch;
- the in-progress voice slice contained nine modified and two untracked files;
- `make -C apps/JarvisVoice test` failed because
  `VoiceCoordinatorTests.m` still used the old coordinator initializer;
- a strict MkDocs build stopped on the existing 18-warning baseline;
- no GitHub Actions workflow ran the JarvisVoice test or verification targets;
- a historical JarvisVoice 0.1.0 crash report recorded `EXC_BAD_ACCESS` on an
  `AVAudioIOUnit` queue, without enough build provenance to attribute it to the
  latest source;
- unified logging existed for lifecycle, voice, wake, and local-Whisper
  categories, but there was no support-bundle command or operations index;
- transcript logging was off by default but could be enabled through an
  undocumented persistent defaults key.

The crash is a release gate and a reason to add provenance and a stress
matrix. It is not treated as proof that the current source contains the same
fault.

## Strengths to preserve

1. **Local-first architecture.** Wake recognition and the optional Whisper
   path run locally, and the wider project already has clear local/cloud
   primitives.
2. **Useful dependency seams.** Audio, presence, speech, transcription, and
   Codex execution are injectable and can be tested without real cloud calls.
3. **Defensive process handling.** Codex output and error buffers are bounded,
   process-group cancellation exists, and persisted jobs contain metadata
   rather than commands.
4. **Focused native tests.** The Makefile compiles with warnings as errors and
   builds independent test executables.
5. **Strong project foundations.** The Python/Rust system already provides
   loopback-safe server defaults, capability-aware tools, SSRF protection,
   audit concepts, and substantial CI coverage.

## Ranked weaknesses

| Priority | Finding | Decision |
|---|---|---|
| P0 | A fallible voice transcript launched Codex with `danger-full-access`, approvals disabled, and direct desktop-automation instructions. | Contain immediately in the clean broker boundary. |
| P0 | The current native coordinator test did not compile after adding local transcription. | Repair the injected test seam before enabling CI as a required gate. |
| P1 | Local Whisper had no deadline, delayed pipe draining, incomplete crash cleanup, and no direct tests. | Add bounded lifecycle behavior and focused tests. |
| P1 | The permission promise did not explain pre-roll or temporary audio precisely. | Make code, permission copy, and documentation agree. |
| P1 | JarvisVoice had no macOS CI lane, build provenance, crash runbook, or diagnostics collector. | Add deterministic CI, documentation, and a local-only collector. |
| P1 | Logs and diagnostic sources used different redaction and retention rules. | Adopt one content-free operational event and bundle contract. |
| P2 | The prototype was hidden, hardware/language-specific, and absent from the roadmap. | Label it experimental and document the exact supported setup. |
| P2 | Broader streaming guardrail and session-store concurrency defects exist. | Track as separate packages with independent owners and tests. |

## Decision

Implement **Package B**, in three ordered slices.

### B1 — contain the execution boundary and publish product truth

- Change the default native Codex sandbox from `danger-full-access` to
  `workspace-write`.
- Keep the voice path noninteractive, but remove unrestricted desktop-control
  instructions and require refusal of desktop, account, credential, and system
  changes.
- Lock the new argv and prompt contract in focused broker tests.
- Mark JarvisVoice experimental and document its actual local/cloud, audio,
  storage, permission, and process boundaries.
- Record the safety decision and the intentionally deferred typed-action
  architecture.

This is containment, not the final desktop-action design. A future effectful
UI path must use typed, allowlisted actions, native policy validation, and
confirmation based on risk.

### B2 — finish the current voice slice and make it a gate

- Update coordinator tests for the command-audio transcriber dependency.
- Add direct local-Whisper tests and deterministic success/fallback/cancel
  behavior.
- Add a transcription deadline, bounded child output, exactly-once completion,
  late-callback suppression, restrictive temporary storage, and cleanup.
- Make the complete native suite pass from a fresh build.
- Add a path-filtered macOS workflow that runs both `make test` and
  `make verify` without collecting user-derived artifacts.

### B3 — add privacy-safe diagnostics

- Add a user-invoked local collector with a bounded time window.
- Preview and document what is collected.
- Include build/system metadata, content-free logs, configuration-presence
  booleans, and redacted crash reports.
- Exclude transcripts, prompts, responses, tool arguments/results, raw audio,
  raw external stderr, credentials, hardware UIDs, and full personal paths by
  default.
- Create archives with mode `0600`; never upload automatically.
- Add synthetic redaction and archive-permission tests.

## Logging and diagnostic contract

Operational logs are content-free by default.

Allowed fields:

- schema version;
- component and stable event name;
- app/build/source revision;
- ephemeral process and operation correlation identifiers;
- state transition, attempt, duration, count, and outcome;
- allowlisted error domain/code and retryability.

Forbidden fields:

- transcript, prompt, response, or notification content;
- model/tool arguments and results;
- raw stdout or stderr;
- audio or waveform data;
- credentials, cookies, authorization values, or environment contents;
- full user paths, device UIDs, email/phone/IP, or durable user identity.

Transcript logging, if retained for local development, must remain a separate
explicit sensitive mode. It is never enabled by CI or diagnostic collection
and is never included in standard support bundles.

Runtime logs and support bundles are local artifacts and must not be committed.
Project memory records only outcomes, decisions, safe evidence summaries,
tests, and open questions.

## Acceptance gates

### Safety

- production and tests contain no `danger-full-access` voice launch contract;
- production prompts contain no direct unrestricted desktop-control
  instruction;
- the working directory remains validated and the exact user command remains
  stdin data rather than shell interpolation;
- no new code interprets model prose as an executable native UI action.

### Native correctness

- every `Tests/*.m` executable builds and passes from a fresh output tree;
- local transcription has success, unavailable, failure, timeout, cancel,
  stop, late-completion, and cleanup coverage;
- callback delivery is exactly once;
- cancel/stop/presence loss cannot dispatch a late Codex job;
- `make verify` validates the bundle, signature, and microphone entitlement.

### Privacy and operations

- synthetic secrets, transcript text, raw stderr, personal paths, and device
  identifiers do not survive default diagnostic redaction;
- diagnostic directories/files are private and archives are mode `0600`;
- no CI job uploads unified logs, audio, crash reports, traces, or user data;
- audio pre-roll and temporary-file behavior are described exactly as
  implemented;
- current binaries remain labeled experimental until route-change and
  sleep/wake soak gates pass.

### Documentation

- component README, user guide, privacy/operations guidance, decision record,
  roadmap, and project memory link to one another;
- new pages introduce no MkDocs warnings;
- displayed commands match current targets and executable names;
- no committed page contains credentials, live logs, raw crashes, personal
  paths, real transcripts, or device identifiers.

## Stop conditions

Stop integration when:

- the complete native suite is red or passes only by excluding a target;
- timeout/cancel can dispatch twice or leave a child process or audio file;
- content leaks through default logs or the diagnostic archive;
- implementation would require destructive Git/history operations;
- a staged file contains a credential or live diagnostic artifact.

Stop release promotion when:

- route-change, repeated start/stop, sleep/wake, or device reconnect testing
  crashes or wedges;
- builds cannot be mapped to a commit and matching symbols/archive;
- permission, microphone, transcription, Codex, crash, and rollback runbooks
  are incomplete;
- the implementation and privacy disclosure disagree.

## Deferred packages

1. **Streaming guardrails:** scan input before delegation and prevent sensitive
   output from being yielded before policy enforcement.
2. **Session persistence:** make same-sender concurrent appends atomic.
3. **General voice productization:** microphone/locale selection, measured
   English/Russian STT, a micro-UI, metadata-only history, and local bilingual
   TTS.
4. **Typed desktop actions:** model proposes a bounded action, native code
   validates it against policy and a fresh UI snapshot, and effectful actions
   receive explicit risk-based confirmation.
5. **Distribution:** version/build provenance, retained dSYMs, signed and
   notarized release artifacts, safe update/uninstall, and rollback.
6. **Project truth:** consolidate installation pages, package presets in built
   wheels, repair the strict-docs baseline, and reconcile telemetry wording.

## Implementation journal

| Date | Phase | Outcome |
|---|---|---|
| 2026-07-25 | Baseline | Native compile failure, docs warning baseline, missing CI, fragmented diagnostics, and the execution-boundary risk were reproduced or evidenced. |
| 2026-07-25 | Independent review | Architecture/security, reliability/operations, and product/documentation reports completed without repository edits. |
| 2026-07-25 | Cross-review | Three of three reviewers selected Package B and rejected a documentation-only close or a broad cross-project first patch. |

Update this journal with delivered outcomes and verification results, never raw
tool output or hidden reasoning.
