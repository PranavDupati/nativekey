import SwiftUI

@main
struct LiveDemoMacApp: App {
    var body: some Scene {
        WindowGroup("nativekey — iOS 27 & iPadOS 27 Live Demo") {
            LiveDemoRootView()
                .frame(minWidth: 1180, minHeight: 720)
        }
        .windowResizability(.contentMinSize)
    }
}

struct LiveDemoRootView: View {
    @State private var settings = KeyboardSettings.default
    @StateObject private var clipboardStore: ClipboardStore = {
        let store = ClipboardStore()
        store.seedDemoItemsIfEmpty()
        return store
    }()
    @State private var typedText = "Drag DOWN on any iPad key (like Q → 1 or D → ₹) to test key flicks!"
    @State private var deviceFrame: DeviceFrame = .ipadLandscape
    @State private var floatDragOffset: CGSize = CGSize(width: 240, height: -36)
    @State private var dragBaseOffset: CGSize = CGSize(width: 240, height: -36)

    enum DeviceFrame: String, CaseIterable, Identifiable {
        case iphone = "iPhone 17"
        case ipadPortrait = "iPad Portrait"
        case ipadLandscape = "iPad Landscape"
        case ipadFloating = "iPad Floating"
        var id: String { rawValue }
        var width: CGFloat {
            switch self {
            case .iphone: return 393
            case .ipadPortrait: return 720
            case .ipadLandscape: return 920
            case .ipadFloating: return 920
            }
        }
        var height: CGFloat {
            switch self {
            case .iphone: return 590
            case .ipadPortrait: return 610
            case .ipadLandscape: return 580
            case .ipadFloating: return 580
            }
        }
        var isIPad: Bool { self != .iphone }
        var isFloating: Bool { self == .ipadFloating }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    Text("nativekey Live Visual Demo")
                        .font(.title3.weight(.semibold))
                    Picker("Device", selection: $deviceFrame) {
                        ForEach(DeviceFrame.allCases) { frame in
                            Text(frame.rawValue).tag(frame)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 470)
                }

                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 42, style: .continuous)
                        .fill(settings.appearance == .light ? Color(white: 0.94) : Color(white: 0.08))
                        .overlay {
                            HomeIconBlurBackdrop(isDark: settings.appearance != .light)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 42, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 42, style: .continuous)
                                .stroke(.white.opacity(0.22), lineWidth: 1.5)
                        }

                    VStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: "sparkle")
                                    .foregroundStyle(.secondary)
                                Text(deviceFrame.isFloating ? "FLOATING PREVIEW (drag keyboard card around!)" : "LIVE OUTPUT")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Clear") { typedText = "" }
                                    .font(.caption)
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.blue)
                            }
                            Text(typedText.isEmpty ? "Click keys to type, or pull DOWN on iPad keys for quick numbers/symbols…" : typedText)
                                .font(.system(size: 17))
                                .foregroundStyle(typedText.isEmpty ? Color.secondary : (settings.appearance == .light ? .black : .white))
                                .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
                                .textSelection(.enabled)
                        }
                        .padding(16)
                        .background(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(settings.appearance == .light ? .white.opacity(0.76) : .black.opacity(0.45))
                        )
                        .padding(.horizontal, 18)
                        .padding(.top, 26)

                        Spacer()

                        if !deviceFrame.isFloating {
                            NativeKeyPreviewKeyboard(
                                text: $typedText,
                                settings: $settings,
                                clipboardStore: clipboardStore,
                                isDarkOverride: settings.appearance == .light ? false : true,
                                showBackdropIcons: false,
                                returnKeySymbol: "magnifyingglass",
                                compactWidth: deviceFrame.width,
                                isIPadLayout: deviceFrame.isIPad,
                                isFloatingCard: false
                            )

                            // On iPhone only, reserve bottom system area for native Emoji/Dictation.
                            if deviceFrame == .iphone {
                                HStack {
                                    Text("System Emoji / Dictation Area (kept empty)")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(settings.appearance == .light ? .black.opacity(0.38) : .white.opacity(0.32))
                                }
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .background(
                                    settings.appearance == .light
                                        ? Color(white: 0.92).opacity(0.52)
                                        : Color(red: 0.08, green: 0.09, blue: 0.08).opacity(0.58)
                                )
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 42, style: .continuous))

                    if deviceFrame.isFloating {
                        NativeKeyPreviewKeyboard(
                            text: $typedText,
                            settings: $settings,
                            clipboardStore: clipboardStore,
                            isDarkOverride: settings.appearance == .light ? false : true,
                            showBackdropIcons: false,
                            returnKeySymbol: "magnifyingglass",
                            compactWidth: 332,
                            isIPadLayout: true,
                            isFloatingCard: true
                        )
                        .offset(floatDragOffset)
                        .gesture(
                            DragGesture()
                                .onChanged { val in
                                    floatDragOffset = CGSize(
                                        width: max(-260, min(260, dragBaseOffset.width + val.translation.width)),
                                        height: max(-210, min(-16, dragBaseOffset.height + val.translation.height))
                                    )
                                }
                                .onEnded { _ in
                                    dragBaseOffset = floatDragOffset
                                }
                        )
                    }
                }
                .frame(width: deviceFrame.width, height: deviceFrame.height)
                .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(20)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Customize Live")
                            .font(.headline)
                        Text("Offline sandboxed demo mirroring iOS & iPadOS 27.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Top Bar Mode").font(.subheadline.weight(.semibold))
                        Picker("", selection: $settings.topBarMode) {
                            ForEach(TopBarDisplayMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.radioGroup)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Appearance & Keys").font(.subheadline.weight(.semibold))
                        Picker("Theme", selection: $settings.appearance) {
                            Text("Dark Glass").tag(KeyboardAppearancePreference.dark)
                            Text("Light Glass").tag(KeyboardAppearancePreference.light)
                        }
                        .pickerStyle(.segmented)

                        Toggle("Dedicated , and . beside spacebar", isOn: $settings.showCommaAndPeriod)
                        Toggle("Show top bar", isOn: $settings.showTopBar)
                        Toggle("Show symbol flick hints (numbers stay visible)", isOn: $settings.showSymbolFlickHints)
                        Toggle("Bubbled top bar buttons", isOn: $settings.bubbleTopBarActions)
                        Toggle("Key press popup callouts (iPhone)", isOn: $settings.enableKeyPopups)
                        Toggle("Auto-capitalize sentences", isOn: $settings.autoCapitalize)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Autocorrect Intensity").font(.caption.weight(.semibold))
                            Picker("Autocorrect", selection: Binding(
                                get: { settings.effectiveAutocorrectIntensity },
                                set: { newValue in
                                    settings.autocorrectIntensity = newValue
                                    settings.enableAutocorrect = (newValue != .off)
                                }
                            )) {
                                ForEach(AutocorrectIntensity.allCases) { level in
                                    Text(level.title).tag(level)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            Text(settings.effectiveAutocorrectIntensity.description)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Toggle("Double-space inserts period", isOn: $settings.doubleSpacePeriod)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Top Bar Shortcuts (Left & Right)").font(.subheadline.weight(.semibold))
                        ForEach(TopBarAction.allCases) { action in
                            let onLeft = settings.leftPinnedActions.contains(action)
                            let onRight = settings.rightPinnedActions.contains(action)
                            HStack(spacing: 6) {
                                Image(systemName: action.systemImage).frame(width: 18)
                                Text(action.title).font(.caption)
                                Spacer()
                                Button("L") {
                                    if onLeft {
                                        settings.leftPinnedActions.removeAll { $0 == action }
                                    } else {
                                        settings.rightPinnedActions.removeAll { $0 == action }
                                        settings.leftPinnedActions.append(action)
                                    }
                                }
                                .font(.caption2.weight(.bold))
                                .buttonStyle(.borderedProminent)
                                .tint(onLeft ? .blue : .secondary.opacity(0.35))
                                .controlSize(.mini)

                                Button("R") {
                                    if onRight {
                                        settings.rightPinnedActions.removeAll { $0 == action }
                                    } else {
                                        settings.leftPinnedActions.removeAll { $0 == action }
                                        settings.rightPinnedActions.append(action)
                                    }
                                }
                                .font(.caption2.weight(.bold))
                                .buttonStyle(.borderedProminent)
                                .tint(onRight ? .blue : .secondary.opacity(0.35))
                                .controlSize(.mini)
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Divider()

                    Text("iPad Notes:\n• Full-width uses 5 suggestions & pull-down key flicks (Q→1, D→₹, N→;, ,→!).\n• Floating pill mode mimics Screenshot 3 inside the extension (Apple restricts true OS-wide floating over other apps to built-in keyboards).")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(18)
            }
            .frame(width: 268)
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }
}
