import SwiftUI

struct AppSettingsView: View {
    @EnvironmentObject private var viewModel: AppViewModel

    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        return short
    }

    var body: some View {
        NavigationStack {
            List {
                if !SharedStore.shared.isUsingAppGroup {
                    Section {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Preview Controls Only")
                                    .font(.subheadline.weight(.medium))
                                Text("Changes below apply to the Try tab preview on this build. Hold the top bar or 123 inside nativekey for live settings.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section("Customize") {
                    NavigationLink {
                        TypingSettingsView()
                    } label: {
                        SettingsRow(icon: "textformat", title: "Typing & Autocorrect", detail: viewModel.settings.effectiveAutocorrectIntensity.title)
                    }

                    NavigationLink {
                        TopBarCustomizerView()
                    } label: {
                        SettingsRow(icon: "slider.horizontal.3", title: "Top Bar", detail: viewModel.settings.showTopBar ? viewModel.settings.topBarMode.title : "Hidden")
                    }

                    NavigationLink {
                        ClipboardHistoryView(clipboardStore: viewModel.clipboardStore)
                    } label: {
                        SettingsRow(icon: "doc.on.clipboard", title: "Clipboard", detail: "\(viewModel.clipboardStore.items.count) saved")
                    }
                }

                Section("Privacy & Credits") {
                    NavigationLink {
                        SetupPrivacyView()
                    } label: {
                        SettingsRow(icon: "lock.shield", title: "Privacy & Data", detail: "100% offline")
                    }
                }

                Section("About") {
                    LabeledContent("Version", value: appVersion)
                    LabeledContent("Autocorrect", value: "SymSpell 25k")
                    LabeledContent("Swipe Engine", value: "SHARK2 SIMD")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
        }
    }
}

private struct SettingsRow: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12))
                )
            Text(title)
            Spacer()
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}
