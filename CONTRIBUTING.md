# Contributing to nativekey

Thanks for helping build a fast, free, offline-first iOS & iPadOS keyboard!

## Local Setup

1. Install **Xcode 27+** and **[XcodeGen](https://github.com/yonaskolb/XcodeGen)** (`brew install xcodegen`).
2. Copy the local signing template:
   ```bash
   cp Local.xcconfig.example Local.xcconfig
   ```
   Fill in your own `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_PREFIX`. (`Local.xcconfig` is gitignored so your signing details stay private.)
3. Generate the Xcode project:
   ```bash
   xcodegen generate
   ```
4. Open `NativeKey.xcodeproj` and build either:
   - **`NativeKey`** (iOS & iPadOS app + `NativeKeyKeyboard` extension)
   - **`NativeKeyLiveDemo`** (sandboxed macOS SwiftUI live preview — great for quick UI tweaks!)

## Core Guidelines
- **100% Offline**: Do not introduce networking APIs, URLs, analytics, ads, or external SDKs. Keep [PRIVACY.md](PRIVACY.md) and [Shared/PrivacyInfo.xcprivacy](Shared/PrivacyInfo.xcprivacy) truthful.
- **Keep `NativeKey.xcodeproj` untracked**: Modify `project.yml` instead and regenerate with `xcodegen generate`.
- **Test both layouts**: Check iPhone compact width AND iPad full-width (landscape/portrait + floating mode) whenever touching keyboard layout or key geometry.
- **Pull requests**: Keep PRs focused and verify both `NativeKey` (`generic/platform=iOS`) and `NativeKeyLiveDemo` (`platform=macOS`) build with zero errors.
