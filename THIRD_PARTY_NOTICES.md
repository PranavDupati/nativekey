# Third-Party Notices & Credits

nativekey is 100% free and offline, built with respect for open-source work:

## Neural Swipe Typing (`youcoded/swipe-typing` / OpenSwipe)
- **Author**: Destin Moss via youcoded.ai (2026)
- **Repositories**:
  - Model weights: https://huggingface.co/youcoded/swipe-typing (`swipe-model.bin`, 2.0 MB `float32`, SHA-256 `941272a7017229a73e07d1c0bd766757e739174db3a42fb622c26256b8c46110`)
  - Engine reference: https://github.com/itsdestin/openswipe (`swipe_net.cpp`, `swipe_beam.cpp`, `swipe_layout.cpp`)
- **License**: MIT License — see `Shared/Resources/Licenses/OPENSWIPE-NOTICE.md`
- **Training data credit**: Real human swipes from FUTO's public [`swipe.futo.org`](https://huggingface.co/datasets/futo-org/swipe.futo.org) dataset (MIT License, Copyright (c) 2025 FUTO) — see `Shared/Resources/Licenses/FUTO-SWIPE-DATA-LICENSE.txt`.
- **Implementation**: Pure-Swift + Apple Accelerate (`cblas_sgemm` / `vDSP`) port in `Shared/Services/NeuralSwipeEngine.swift` with collapsed-key trie CTC prefix beam search and 150k bigram reranking (`Shared/Services/BigramLanguageModel.swift`).

## SymSpell (English Frequency & Bigram Dictionaries + Symmetric Delete)
- **Author**: Wolf Garbe
- **Repository**: https://github.com/wolfgarbe/SymSpell
- **Assets used**:
  - Top 25,000 entries of `SymSpell/frequency_dictionary_en_82_765.txt` bundled offline as `Shared/Resources/symspell_en_25k.txt`
  - Top 150,000 entries of `SymSpell/frequency_bigramdictionary_en_243_342.txt` packed offline as `Shared/Resources/bigrams_en.bin` (`1.14 MB` sorted hash table)
- **Algorithm**: Symmetric Delete candidate generation (`AutocorrectEngine.swift`) + noisy-channel bigram + Apple `UITextChecker` + LatinIME Gaussian spatial touch-likelihood scoring (`ContextAutocorrectEngine.swift`).
- **License**: MIT License

```text
MIT License

Copyright (c) 2018 Wolf Garbe

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## SymSpellSwift (Swift Reference)
- **Repository**: https://github.com/gdetari/SymSpellSwift
- **License**: MIT License
- **Usage**: Referenced for idiomatic Swift Symmetric Delete patterns.

## Peter Norvig Spell Corrector & pyspellchecker (Reference)
- **Author / Repository**: Peter Norvig (*How to Write a Spelling Corrector*, 2007); [`barrust/pyspellchecker`](https://github.com/barrust/pyspellchecker) (MIT License)
- **Usage**: Referenced for spelling-correction design; no code is included. `AutocorrectEngine.swift` also uses SymSpell `LookupCompound`-style 2-word missing-space splitting.

## Swipe Typing (SHARK2 & FlorisBoard Glide Typing Architecture)
- **Algorithm**: **SHARK2** (*SHARK2: A Large Vocabulary Shorthand Writing System for Pen-based Computers*, Per-Ola Kristensson & Shumin Zhai, ACM UIST 2004).
- **Open-source references**:
  - [FlorisBoard](https://github.com/florisboard/florisboard) (`StatisticalGlideTypingClassifier` — Apache License 2.0) for pruning, shape/location channel weighting, and endpoint emphasis design.
  - [OpenSwipe](https://github.com/cinnabar777/OpenSwipe) for modified Dynamic Time Warping (DTW) + Euclidean (L2) hybrid swipe scoring concepts.
  - [drawSwipePredictor](https://github.com/ZimengXiong/drawSwipePredictor) for DTW alignment with directional/heading cosine features and normalized trajectory matching.
  - [CleverKeys](https://github.com/tribixbite/CleverKeys) for layout-agnostic geometric swipe decoding reference.
  - [Decode_Gesture_SHARK2_algo](https://github.com/Trisha11r/Decode_Gesture_SHARK2_algo) for classic SHARK2 pipeline reference (sampling, pruning, shape channel, location channel, integration).
- **Frequency priors**: Top 16,500 entries of bundled `Shared/Resources/symspell_en_25k.txt` ([SymSpell](https://github.com/wolfgarbe/SymSpell), MIT License).
- **Implementation**: Clean-room offline Swift implementation in `Shared/Services/SwipeTypingEngine.swift` combining Stage 1 `SIMD4<Float>` SHARK2 pruning with Stage 2 banded Sakoe-Chiba DTW, unit-direction cosine cost, reverse key coverage, and calibrated log-frequency priors.

## Touch Typing, Rollover & Dynamic Key-Target Resizing
- **AOSP LatinIME** (`PointerTracker` / `KeyDetector`, Apache License 2.0) — referenced for multi-touch rollover sequencing, key-proximity tolerance, and hysteresis design (`KeyboardViewController.swift`, `KeyTargetResolver.swift`).
- **FUTO Keyboard** ([`futo-org/android-keyboard`](https://github.com/futo-org/android-keyboard)) & **HeliBoard** ([`HeliBorg/HeliBoard`](https://github.com/HeliBorg/HeliBoard)) — referenced for pointer-tracking latency discipline, offline typing ergonomics, and probabilistic touch-target design.
- **KeyboardKit** ([`KeyboardKit/KeyboardKit`](https://github.com/KeyboardKit/KeyboardKit)) & **Unexpected Keyboard** ([`Julow/Unexpected-Keyboard`](https://github.com/Julow/Unexpected-Keyboard), GPL-3.0) — referenced conceptually for iOS `UIInputViewController` gesture/flick trade-offs and touch-cancel recovery patterns.
- **Usability Guided Key-Target Resizing for Soft Keyboards** (Asela Gunawardana, Tim Paek & Christopher Meek, ACM CHI 2010 / Microsoft Research) — Bayesian combination of bivariate Gaussian touch likelihood and next-letter dictionary probabilities (`KeyTargetResolver.swift`, `AutocorrectEngine.nextLetterPriors`).

## Security Audit Reference
- **[vibe-security-skill](https://github.com/raroque/vibe-security-skill)** by **Chris Raroque** & **Aloa** (MIT License) — referenced for secrets, client-storage, and mobile security audit checks.

## Design Inspiration
- **[Function Keyboard](https://apps.apple.com/us/app/function-keyboard/id6830250521)** by **Jake Mor** — visual inspiration for the optional **Bubbled Side Buttons** top-bar style (`bubbleTopBarActions`). All code and graphics in `nativekey` are independently written.
- **Two-way backspace scrubbing concept** by **[@peterdev934](https://x.com/peterdev934/status/2137511379162599801)** (*"backspace should work both ways"*) — interaction inspiration for `nativekey`'s Liquid Glass non-destructive drag-left/drag-right deletion scrubber (`BackspaceScrubBarView.swift`). All UI and implementation are independently written.
