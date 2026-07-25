# Jarvis Voice multi-agent review record

- Date: 2026-07-25
- Scope: native macOS Jarvis Voice and the minimum repository infrastructure
  needed to improve it safely.

This record preserves the review outcomes and decisions. It intentionally does
not contain hidden reasoning, raw terminal output, credentials, live logs,
voice content, or crash-report contents.

## Review method

The review ran in two rounds before implementation:

1. three independent read-only audits;
2. a conference round in which every reviewer read the other reports,
   challenged its own recommendations, compared three implementation packages,
   and voted.

The roles were:

- architecture and security;
- reliability, testing, observability, and operations;
- product, UX, documentation, and roadmap.

## Independent findings

### Architecture and security

Strengths:

- injectable audio, speech, presence, transcription, and runner boundaries;
- commands passed as process stdin rather than shell interpolation;
- bounded Codex buffers and process-group cancellation;
- local wake and optional local transcription foundation.

Primary weaknesses:

- a voice transcript could launch a noninteractive, unrestricted Codex process
  with direct desktop instructions;
- no typed native action boundary or confirmation surface;
- product/privacy boundaries were not visible to users;
- broader streaming and session concurrency issues existed outside the native
  component and needed separate ownership.

### Reliability and operations

Strengths:

- warnings-as-errors native build;
- independent focused test executables;
- presence/device abstractions and route-change recovery intent;
- metadata-only job store.

Primary weaknesses:

- the coordinator tests did not compile after the transcription seam changed;
- local Whisper lacked complete deadline/cancel/cleanup coverage;
- no native CI lane, support-bundle collector, provenance runbook, or retained
  verification record;
- a historical 0.1.0 crash existed on an audio-unit queue, without enough
  provenance to attribute it to current source.

### Product, UX, and documentation

Strengths:

- a small menu-bar surface and clear local-first direction;
- useful English/Russian wake-command behavior;
- a conservative physical-presence concept.

Primary weaknesses:

- the preview was absent from the user guide and roadmap;
- permission wording did not disclose pre-roll precisely;
- local/cloud routing, storage, logs, notifications, and failure behavior were
  undocumented;
- the hardware-first setup had no microphone picker or supported release path.

## Conference comparison

The reviewers compared:

- a documentation-only close;
- a staged native hardening package;
- a broad simultaneous rewrite across native voice, streaming, session
  storage, desktop automation, and distribution.

All three selected the staged package. The common rationale was that the
execution boundary and failing native gate were immediate, evidence-backed
risks, while the broad rewrite would mix unrelated failure domains and delay
containment.

## Unanimous decision

The accepted package was:

1. contain the native Codex boundary and publish the real product limits;
2. finish and directly test local transcription, then gate it in macOS CI;
3. add a local-only, content-free diagnostic collector with synthetic privacy
   tests;
4. defer streaming/session fixes and typed desktop actions to separate
   packages.

Parallel development also introduced command classification, optional Gemini
question routing, and text-to-speech. The integrated decision keeps those
features only with safer defaults: risky actions remain blocked, Gemini
requires explicit opt-in, and full spoken/notification content is off by
default.

## Acceptance position

The reviewers did not recommend promoting the app to beta. Experimental status
remains until:

- native test and bundle verification gates stay green;
- audio route-change, start/stop, sleep/wake, and reconnect stress is clean;
- the historical crash is reproduced or closed with matching provenance;
- privacy disclosure matches actual audio/cloud/log behavior;
- signed/notarized distribution, symbols, rollback, and uninstall exist.

The implementation details and verification journal live in the
[improvement plan](jarvis-voice-improvement-plan.md).
