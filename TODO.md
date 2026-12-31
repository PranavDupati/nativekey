# Roadmap / To-Do

Planned enhancements after optimizing and stabilizing the current `nativekey` feature set:

- [ ] **Contextual next-word prediction (offline bigram/neural experiments)**
  - Experiment with a compact top-N slice of [`wolfgarbe/SymSpell`](https://github.com/wolfgarbe/SymSpell)'s 243k English bigram frequency dictionary (MIT License) for context-aware next-word suggestions, kept strictly offline and within the iOS keyboard extension's memory budget.
- [ ] **On-device personal dictionary & learning**
  - Persist user-accepted/reverted words locally across sessions (no cloud sync).
- [ ] **Automated unit test target**
  - Add XCTest coverage for `AutocorrectEngine`, `SuggestionEngine`, `SwipeTypingEngine`, and `TextHistoryTracker`.
- [ ] **Hardware profiling pass**
  - Verify cold launch time, keystroke p95 latency, memory footprint, and thermals on physical iPhone & iPad using Xcode Instruments (`Time Profiler` & `CPU Counters`).
