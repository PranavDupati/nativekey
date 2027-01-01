import SwiftUI

/// Dedicated Typing & Autocorrect settings screen for `nativekey`.
struct TypingSettingsView: View {
    @EnvironmentObject private var viewModel: AppViewModel

    private var intensityBinding: Binding<AutocorrectIntensity> {
        Binding(
            get: { viewModel.settings.effectiveAutocorrectIntensity },
            set: { newValue in
                viewModel.settings.autocorrectIntensity = newValue
                viewModel.settings.enableAutocorrect = (newValue != .off)
            }
        )
    }

    var body: some View {
        Form {
                Section {
                    Picker("Intensity", selection: intensityBinding) {
                        ForEach(AutocorrectIntensity.allCases) { level in
                            Text(level.title).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(viewModel.settings.effectiveAutocorrectIntensity.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Autocorrect Intensity")
                } footer: {
                    if !SharedStore.shared.isUsingAppGroup {
                        Text("Hold the top bar or 123 inside nativekey for live changes.")
                    } else {
                        Text("Offline SymSpell 25k. Tap Backspace right after a correction to revert.")
                    }
                }

                Section("Typing") {
                    Picker("One-Handed", selection: $viewModel.settings.oneHandedMode) {
                        ForEach(OneHandedMode.allCases) { mode in
                            Image(systemName: mode.systemImage)
                                .accessibilityLabel(mode.title)
                                .tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Auto-Capitalize Sentences", isOn: $viewModel.settings.autoCapitalize)
                    Toggle("Double-Space Inserts Period", isOn: $viewModel.settings.doubleSpacePeriod)
                    Toggle("Pull-Down Key Flicks", isOn: $viewModel.settings.enableKeyFlicks)
                    Toggle("Show Symbol Flick Hints", isOn: $viewModel.settings.showSymbolFlickHints)
                    Toggle("Dedicated Number Row", isOn: $viewModel.settings.showNumberRow)
                    Toggle("Dedicated Comma (,) & Period (.) Keys", isOn: $viewModel.settings.showCommaAndPeriod)
                }

                Section("Feedback & Appearance") {
                    Toggle("Key Press Popup Callouts", isOn: $viewModel.settings.enableKeyPopups)
                    Toggle("Haptic Feedback", isOn: $viewModel.settings.enableHaptics)
                    Toggle("Native Glass on Floating iPad", isOn: $viewModel.settings.useNativeGlassEffect)
                    Picker("Appearance", selection: $viewModel.settings.appearance) {
                        ForEach(KeyboardAppearancePreference.allCases) { pref in
                            Text(pref.title).tag(pref)
                        }
                    }
                }

                Section {
                    Button("Reset All Settings to Default", role: .destructive) {
                        viewModel.settings = .default
                    }
                }
            }
            .navigationTitle("Typing")
    }
}
