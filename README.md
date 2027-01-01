# nativekey

A free, open-source, **100% offline** custom keyboard for **iOS 26/27** and **iPadOS 26/27**, built on Apple's official Liquid Glass design APIs (`UIInputViewController`, `UIGlassEffect`, SF Pro, SF Symbols, continuous corners).

## Features
- **Native iOS 27 & iPadOS 27 Liquid Glass look**: Uses Apple's real native keyboard sheet transparently (no double borders or bottom seams), single-layer translucent keycaps, delicate vertical dividers, and an unobstructed bottom row for iOS's native Emoji & Dictation icons.
- **Dedicated `,` and `.` keys** beside the spacebar, or in row 3 on a full-width iPad (with long-press punctuation/domain popups: `; : ! ? ' "` and `… ? ! .com .org .io`).
- **Pull-down key flicks on BOTH iPhone & iPad**: Quickly flick down on any key to insert numbers & symbols (`Q→1..P→0`, `A→@..L→"`, `Z→%..M→:`, `,→!`, `.→?`).
- **Built-in offline swipe typing**: Smooth glowing trail ribbon + two-stage hybrid **SHARK2 SIMD4 + Banded DTW + direction cosine** decoder inspired by OpenSwipe, drawSwipePredictor, CleverKeys & FlorisBoard against a curated English lexicon and calibrated top-16,500 SymSpell log-frequency priors (zero network calls).
- **Multi-touch typing engine**: True two-thumb rollover, nearest-key Voronoi hit-testing, zero-rebuild Shift/Auto-Cap, and key preview callouts for character keys.
- **Customizable top bar (Left & Right sides)**: Switch between **Predictions**, **Hybrid Bar**, and **Pinned Shortcuts** (`Clipboard`, `Undo`, `Redo`, `Paste`, `Copy`, `Jump Back`, `Cursor Left/Right`, `Emoji`, `Suggestions`, `Hide`).
- **Local Clipboard History**: Pin favorites, deduplicate, delete, clear unpinned, and tap to insert — strictly on-device.
- **iPadOS optimizations**: Edge-to-edge Portrait & Landscape layouts, 5 word suggestions, wide Return/Search key, double Shift, Dismiss key, plus an in-extension draggable compact floating card mode.
- **macOS Live Demo (`NativeKeyLiveDemo`)**: App-sandboxed, zero-network SwiftUI preview window for quick iteration across iPhone, iPad Portrait/Landscape, and Floating layouts.

## Install on iPhone / iPad (Free — No Paid Apple Developer Account)
Download the latest unsigned `.ipa` from [Releases](https://github.com/PranavDupati/nativekey/releases) and sideload it using **SideStore** or **AltStore** with your own free Apple ID:
1. Install [SideStore](https://sidestore.io) (recommended — auto-refreshes over Wi-Fi) or [AltStore](https://altstore.io).
2. Download `nativekey-*-unsigned.ipa` from the latest GitHub Release onto your iPhone/iPad.
3. Open **SideStore / AltStore → My Apps → `+`** and select the downloaded `.ipa`.
   - When prompted about extensions, keep **`NativeKeyKeyboard`** enabled (it is required for the keyboard itself).
4. Once installed, go to **Settings → General → Keyboard → Keyboards → Add New Keyboard… → nativekey** (optionally enable **Allow Full Access** for cross-app clipboard history).
5. Free Apple IDs require a refresh every 7 days (SideStore handles this automatically over Wi-Fi with StikDebug / WireGuard VPN).

## Getting Started (Contributors)
1. Install **Xcode 27+** and **XcodeGen** (`brew install xcodegen`).
2. Copy the local signing template (gitignored):
   ```bash
   cp Local.xcconfig.example Local.xcconfig
   ```
   Fill in your own `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_PREFIX`.
3. Generate the project:
   ```bash
   xcodegen generate
   ```
4. Open `NativeKey.xcodeproj`, select **`NativeKey`** (iPhone/iPad) or **`NativeKeyLiveDemo`** (Mac), and press **Run (`⌘R`)**.
5. On iPhone/iPad: *Settings → General → Keyboard → Keyboards → Add New Keyboard… → nativekey* (optionally toggle **Allow Full Access** to enable cross-app clipboard reading).

See [CONTRIBUTING.md](CONTRIBUTING.md), [PRIVACY.md](PRIVACY.md), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), and [TODO.md](TODO.md) for guidelines, offline guarantees, open-source credits, and upcoming work.

## Credits
- **Neural swipe typing model**: [`youcoded/swipe-typing`](https://huggingface.co/youcoded/swipe-typing) / [`itsdestin/openswipe`](https://github.com/itsdestin/openswipe) by **Destin Moss** (MIT License, 2026) — `swipe-model.bin` (2.0 MB Conv1D + 2-layer BiGRU + pointer scorer), trained on real human swipes from FUTO's MIT [`swipe.futo.org`](https://huggingface.co/datasets/futo-org/swipe.futo.org) dataset, running natively in Swift + Apple Accelerate (`NeuralSwipeEngine.swift`). Notice and license texts included under `Shared/Resources/Licenses/`.
- **Context-aware autocorrect & English frequency/bigram dictionaries**: [SymSpell](https://github.com/wolfgarbe/SymSpell) by **Wolf Garbe** (MIT License) — top 25,000 unigrams (`symspell_en_25k.txt`) and top 150,000 bigrams (`bigrams_en.bin`), combined with Apple's native `UITextChecker` and AOSP LatinIME Gaussian spatial touch-likelihood scoring (`ContextAutocorrectEngine.swift`).
- **Swift SymSpell & Norvig references**: [SymSpellSwift](https://github.com/gdetari/SymSpellSwift) (MIT) and [pyspellchecker](https://github.com/barrust/pyspellchecker) / Peter Norvig's `edits1` algorithm (MIT) for rare-word transposition fallback.
- **Swipe / glide typing architecture**: **SHARK2** (Kristensson & Zhai, ACM UIST 2004), informed by [FlorisBoard](https://github.com/florisboard/florisboard) (Apache-2.0) and [Decode_Gesture_SHARK2_algo](https://github.com/Trisha11r/Decode_Gesture_SHARK2_algo), implemented natively in offline Swift (`SIMD2<Float>` + SymSpell 10k frequency priors).
- **Touch-typing & dynamic hitboxes**: Informed by **AOSP LatinIME** (`PointerTracker` / `KeyDetector`, Apache-2.0), [FUTO Keyboard](https://github.com/futo-org/android-keyboard), [HeliBoard](https://github.com/HeliBorg/HeliBoard), [KeyboardKit](https://github.com/KeyboardKit/KeyboardKit), [Unexpected Keyboard](https://github.com/Julow/Unexpected-Keyboard) (conceptual reference only — all code is written independently in Swift), and **Gunawardana, Paek & Meek** (ACM CHI 2010 Bayesian key-target resizing), running locally with zero network calls.
- **Bubbled top-bar buttons (design inspiration)**: [Function Keyboard](https://apps.apple.com/us/app/function-keyboard/id6830250521) by **Jake Mor**.
- **Two-way backspace scrubber (concept inspiration)**: [@peterdev934](https://x.com/peterdev934/status/2137511379162599801) (*"backspace should work both ways"*), reimagined in `nativekey`'s Liquid Glass style with live strikethrough preview and single-step undo.

## License
MIT License — see [LICENSE](LICENSE).
