# Roadmap / To-Do

Planned enhancements after optimizing and stabilizing the current `nativekey` feature set:

- [ ] **iPad layout & spacing parity pass (deferred — focusing on iPhone first)**
  - Add horizontal/top padding in the iPad top bar so the Globe (`🌐`), Clipboard, Undo, and Float buttons don't collide with the rounded top corners.
  - Refine iPad Row 1–4 key weights, vertical gaps, Search key contrast/icon, and flick-glyph vertical padding/size.
- [ ] **Contextual next-word prediction (offline bigram/neural experiments)**
  - Experiment with a compact top-N slice of [`wolfgarbe/SymSpell`](https://github.com/wolfgarbe/SymSpell)'s 243k English bigram frequency dictionary (MIT License) for context-aware next-word suggestions, kept strictly offline and within the iOS keyboard extension's memory budget.
- [x] **On-device personal dictionary & learning**
  - Persists words kept by tapping the quoted suggestion locally across sessions via `SharedStore` (no cloud sync).
- [ ] **Automated unit test target**
  - Add XCTest coverage for `AutocorrectEngine`, `SuggestionEngine`, `SwipeTypingEngine`, and `TextHistoryTracker`.
- [ ] **Hardware profiling pass**
  - Verify cold launch time, keystroke p95 latency, memory footprint, and thermals on physical iPhone & iPad using Xcode Instruments (`Time Profiler` & `CPU Counters`).
