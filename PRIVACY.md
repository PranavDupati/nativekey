# NativeKey Privacy Statement

NativeKey is 100% free, local-only, and transparent:

- **No network requests**: NativeKey makes zero HTTP, WebSocket, analytics, crash-reporting, or advertising calls.
- **No data collection**: Keystrokes, suggestions, settings, and clipboard items never leave your device.
- **No keystroke logging**: Word suggestions are computed on-device using Apple's built-in `UITextChecker` and a tiny bundled word list.
- **Clipboard transparency**: Clipboard history is stored strictly in local device storage (`UserDefaults`). Automatic pasteboard capture is **disabled by default** to avoid unexpected iOS paste prompts.
- **Full Access explained**: `RequestsOpenAccess` is declared strictly so users who *choose* to enable Full Access can read `UIPasteboard.general` inside the keyboard extension. Core typing works fully offline without Full Access.
- **Full deletion**: Use *Privacy & Setup → Erase All Local NativeKey Data* anytime to wipe all settings and saved clips.
