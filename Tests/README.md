# Keyboard regression checks

Run `Tests/run.sh` from the repository root with Swift 6 on Linux or macOS. It builds an isolated executable for the shared models, settings migration, suggestions, swipe matching, autocorrection and edit history. It needs no signing credentials or network access.

## Device checks

Use the [contributor setup](../CONTRIBUTING.md) to build the iOS extension and macOS preview. Record the tested commit, device and OS with any failures. Check compact iPhone, full-width iPad in both orientations and floating iPad. The Swift executable cannot simulate a host app's document proxy.

1. Swipe a word, then paste, scrub the cursor, select text or switch fields. Tapping an alternative or Undo must leave unrelated text intact. Switch back and confirm the earlier field’s history is unavailable.
2. Type `teh` and Space. Backspace once should restore `teh`. Space again should keep it literal. Hide the keyboard and reopen to start a new session. Check the same sequence with a comma and a period.
3. Accept a suggestion and use Undo then Redo. Check spelling, casing and spaces. Repeat with a double-space period and with an emoji before the word.
4. Release Backspace near the first repeat and during accelerated repeat. No characters should disappear after release. Hold comma while lifting another finger and check that the alternatives open.
5. Fill the clip limit with pins. Save another snippet and check that the draft remains visible. Unpin one, retry, then clear the history and reopen. No sample clips should reappear.
6. Switch between shortcuts and predictions. Check for Auto Layout warnings with one suggestion and with seven pinned buttons. On iPad, drag the floating keyboard and dock it again.
