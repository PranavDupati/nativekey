# nativekey Privacy Statement

nativekey is 100% free, local-only, and transparent:

- **No network requests**: nativekey makes zero HTTP, WebSocket, analytics, crash-reporting, or advertising calls.
- **No data collection**: Keystrokes, suggestions, settings, and clipboard items never leave your device.
- **Typing history** is temporary. Undo and Redo keep recent edits in memory during typing. Suggestions use the bundled word list on the device.
- **Personal dictionary**: When you undo an autocorrection with Backspace or tap the quoted word, the keyboard saves that word on your device so it is not corrected again. In the default build the app's reset does not clear these words; deleting nativekey removes them.
- **Clipboard transparency**: Clipboard history is stored strictly in local device storage (`UserDefaults`). Automatic pasteboard capture is **disabled by default** to avoid unexpected iOS paste prompts.
- **Full Access explained**: `RequestsOpenAccess` is declared so users who *choose* to enable Full Access get haptic feedback and can read and write (local-only) `UIPasteboard.general` inside the keyboard extension. Core typing works fully offline without Full Access.
- **Clearing stored data**. *Privacy & Setup → Reset App Settings and Clear Clips* resets the app’s current store. The default build uses separate app and keyboard storage. To clear the keyboard’s separate history, unpin clips and clear unpinned items in the keyboard drawer. Sharing requires both targets to have access to the same App Group configured in `SharedStore.appGroupIdentifier` and target entitlements.
