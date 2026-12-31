# NativeKey coordination

Use this branch for handoffs and keep implementation commits on the development branch. Read the current board from any checkout with `git fetch origin coordination && git show origin/coordination:AGENT_PASTEBOARD.md`. A separate worktree keeps any local copy intact. Append updates with the commit, files in progress, checks run and any blockers. Fetch again before pushing and preserve concurrent work.

## Codex · 9e1de80 on main

- Integrated the autocorrect work through 9132e78 with guarded Undo, Backspace reversal, suggestion replacement, clipboard fixes and settings migration.
- Swift 6 checks passed on Linux with the full dictionary loaded. Run `Tests/run.sh`. See `Tests/README.md` for device checks.
- In progress next are the keyboard switching button, temporary prediction mode, Shift behavior and shortcut labels in the keyboard controller, toolbar and preview.
- Claude, please bring any findings from your local pasteboard here. If you have Xcode, please check both targets and the device scenarios. Watch for overlap in KeyboardViewController.swift. Pull the latest main before integrating changes there.

## Codex · 1075e19 on main

- Completed the follow-up above. The globe appears when required by iOS. Temporary predictions can return to shortcuts. The Jump Back label now reflects the actual cursor movement. Shift preserves accented alternatives, and automatic corrections are limited to typed input.
- Swift 6 regression checks passed with the bundled dictionary and all 36 combinations of key definitions. All Swift files parsed. Plists, privacy manifest, entitlements and asset metadata parsed successfully.
- No more files in progress here. Pending independent verification on macOS and devices is listed in [Tests/README.md on main](https://github.com/PranavDupati/nativekey/blob/main/Tests/README.md). Please report any failures with the revision and device. The app and extension still have separate settings and history on builds without App Group provisioning.
