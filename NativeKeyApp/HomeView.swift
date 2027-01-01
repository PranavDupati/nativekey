import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct HomeView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var keyboardEnabled = false

    private let features: [FeatureItem] = [
        FeatureItem(icon: "slider.horizontal.3", title: "Quick Settings", detail: "Hold the top bar or 123 to tune live."),
        FeatureItem(icon: "arrow.down.to.line", title: "Key Flicks", detail: "Pull down on keys for numbers & symbols."),
        FeatureItem(icon: "scribble.variable", title: "Swipe Typing", detail: "Glide across letters, decoded offline."),
        FeatureItem(icon: "delete.left", title: "Delete Scrubber", detail: "Slide left on ⌫ to preview & remove words."),
        FeatureItem(icon: "doc.on.clipboard", title: "Clipboard History", detail: "Save, pin, and paste snippets on-device."),
        FeatureItem(icon: "square.grid.2x2", title: "Top Bar Shortcuts", detail: "Pin actions on either side, or hide the bar."),
        FeatureItem(icon: "wifi.slash", title: "100% Offline", detail: "No network APIs, accounts, or tracking.")
    ]

    var body: some View {
        NavigationStack {
            List {
                // Minimal Hero
                Section {
                    VStack(spacing: 16) {
                        Group {
                            #if canImport(UIKit)
                            if let icon = Bundle.main.icon {
                                Image(uiImage: icon)
                                    .resizable()
                                    .scaledToFit()
                            } else {
                                heroFallbackIcon
                            }
                            #else
                            heroFallbackIcon
                            #endif
                        }
                        .frame(width: 76, height: 76)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 6)

                        VStack(spacing: 5) {
                            Text("nativekey")
                                .font(.title.weight(.bold))
                            Text("Offline Liquid Glass keyboard for iPhone & iPad")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }

                        statusBadge

                        if keyboardEnabled {
                            Button {
                                viewModel.openLiveTest()
                            } label: {
                                Label("Try Live Keyboard", systemImage: "text.cursor")
                                    .font(.body.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .controlSize(.large)
                        } else {
                            Button {
                                openSystemSettings()
                            } label: {
                                Label("Open Settings", systemImage: "gearshape")
                                    .font(.body.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .controlSize(.large)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))

                // Setup Checklist
                Section {
                    SetupStepRow(
                        number: "1",
                        title: "Add Keyboard",
                        detail: "Settings → General → Keyboard → Keyboards → nativekey.",
                        completed: keyboardEnabled
                    )
                    SetupStepRow(
                        number: "2",
                        title: "Allow Full Access (Optional)",
                        detail: "Unlocks haptics & Clipboard History. Typing works offline without it.",
                        completed: false
                    )
                    SetupStepRow(
                        number: "3",
                        title: "Switch with 🌐",
                        detail: "Tap the globe key in any app to select nativekey.",
                        completed: false
                    )
                } header: {
                    Text("Setup")
                }

                // Feature Guide
                Section {
                    ForEach(features) { item in
                        HStack(spacing: 12) {
                            Image(systemName: item.icon)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 28, height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.accentColor.opacity(0.12))
                                )
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                Text(item.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("Features")
                } footer: {
                    if !SharedStore.shared.isUsingAppGroup {
                        Text("Configure all live options inside nativekey by holding the top bar or 123.")
                    }
                }

                // Privacy & Credits
                Section {
                    NavigationLink {
                        SetupPrivacyView()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 28, height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.accentColor.opacity(0.12))
                                )
                            Text("Privacy & Credits")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text("100% offline")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear(perform: refreshKeyboardStatus)
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    refreshKeyboardStatus()
                }
            }
        }
    }

    private var heroFallbackIcon: some View {
        ZStack {
            LinearGradient(
                colors: [Color(white: 0.22), Color(white: 0.10)],
                startPoint: .top,
                endPoint: .bottom
            )
            Image(systemName: "keyboard")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(.white)
        }
    }

    private var statusBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(keyboardEnabled ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
            Text(keyboardEnabled ? "Enabled in Settings" : "Not added yet")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule().fill(Color(.secondarySystemGroupedBackground))
        )
    }

    private func refreshKeyboardStatus() {
        #if canImport(UIKit)
        let keyboardID = (Bundle.main.bundleIdentifier ?? "com.example.nativekey") + ".keyboard"
        if let keyboards = UserDefaults.standard.array(forKey: "AppleKeyboards") as? [String],
           keyboards.contains(keyboardID) {
            keyboardEnabled = true
            return
        }
        keyboardEnabled = UITextInputMode.activeInputModes.contains { mode in
            String(describing: mode).contains(keyboardID)
        }
        #else
        keyboardEnabled = false
        #endif
    }

    private func openSystemSettings() {
        #if canImport(UIKit)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        #endif
    }
}

private struct FeatureItem: Identifiable {
    let id = UUID()
    let icon: String
    let title: String
    let detail: String
}

private struct SetupStepRow: View {
    let number: String
    let title: String
    let detail: String
    let completed: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if completed {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.green))
                        .contentTransition(.symbolEffect(.replace))
                } else {
                    Text(number)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.accentColor))
                }
            }
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

#if canImport(UIKit)
private extension Bundle {
    var icon: UIImage? {
        guard let icons = object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String],
              let last = files.last else { return nil }
        return UIImage(named: last)
    }
}
#endif
