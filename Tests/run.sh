#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
temp_dir=$(mktemp -d)
trap 'rm -f "$temp_dir/checks" "$temp_dir/symspell_en_25k.txt" "$temp_dir/bigrams_en.bin" "$temp_dir/swipe-model.bin"; rmdir "$temp_dir"' EXIT
cp Shared/Resources/symspell_en_25k.txt "$temp_dir/"
cp Shared/Resources/bigrams_en.bin "$temp_dir/"
cp Shared/Resources/swipe-model.bin "$temp_dir/"
swiftc -swift-version 6 Shared/Models/*.swift \
    Shared/Services/SymSpellDictionary.swift Shared/Services/BigramLanguageModel.swift \
    Shared/Services/SwipeTypingEngine.swift Shared/Services/NeuralSwipeEngine.swift \
    Shared/Services/SuggestionEngine.swift Shared/Services/AutocorrectEngine.swift \
    Shared/Services/ContextAutocorrectEngine.swift Shared/Services/TextHistoryTracker.swift \
    Shared/Services/KeyTargetResolver.swift Shared/Services/ClipboardStore.swift \
    Shared/Services/SharedStore.swift Tests/NativeKeyRegressionChecks.swift \
    -o "$temp_dir/checks"
"$temp_dir/checks"
