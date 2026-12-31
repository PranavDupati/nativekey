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
        NavigationStack {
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
                        Text("Note: On a free Personal Team without an App Group entitlement, iOS isolates this app's storage from the keyboard extension. Once built with an App Group (paid developer account / TestFlight), changes sync instantly to the keyboard.")
                    } else {
                        Text("Runs 100% offline using SymSpell (25,000-word dictionary). Tap Backspace right after a correction to revert it.")
                    }
                }

                Section("Typing") {
                    Toggle("Auto-Capitalize Sentences", isOn: $viewModel.settings.autoCapitalize)
                    Toggle("Double-Space Inserts Period", isOn: $viewModel.settings.doubleSpacePeriod)
                    Toggle("Pull-Down Key Flicks", isOn: $viewModel.settings.enableKeyFlicks)
                    Toggle("Show Symbol Flick Hints", isOn: $viewModel.settings.showSymbolFlickHints)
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
            .navigationTitle("Settings")
        }
    }
}
