import SwiftUI

struct TopBarCustomizerView: View {
    @EnvironmentObject private var viewModel: AppViewModel

    private var unpinnedActions: [TopBarAction] {
        TopBarAction.allCases.filter {
            !viewModel.settings.leftPinnedActions.contains($0) &&
            !viewModel.settings.rightPinnedActions.contains($0)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Top Bar Style") {
                    Picker("Mode", selection: $viewModel.settings.topBarMode) {
                        ForEach(TopBarDisplayMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Text(viewModel.settings.topBarMode.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    ForEach(viewModel.settings.leftPinnedActions) { action in
                        pinnedRow(action: action, side: .left)
                    }
                    .onMove { source, destination in
                        viewModel.settings.leftPinnedActions.move(fromOffsets: source, toOffset: destination)
                    }
                } header: {
                    Text("Left Side Shortcuts")
                } footer: {
                    Text("Up to 2 shortcuts appear on the left side in Hybrid mode.")
                }

                Section {
                    ForEach(viewModel.settings.rightPinnedActions) { action in
                        pinnedRow(action: action, side: .right)
                    }
                    .onMove { source, destination in
                        viewModel.settings.rightPinnedActions.move(fromOffsets: source, toOffset: destination)
                    }
                } header: {
                    Text("Right Side Shortcuts")
                } footer: {
                    Text("Up to 2 shortcuts appear on the right side in Hybrid mode. In Shortcuts mode, both sides combine across the bar.")
                }

                if !unpinnedActions.isEmpty {
                    Section("Available Shortcuts") {
                        ForEach(unpinnedActions) { action in
                            HStack(spacing: 10) {
                                Image(systemName: action.systemImage)
                                    .frame(width: 24)
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(action.title)
                                        .foregroundStyle(.primary)
                                    Text(action.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("+ L") {
                                    viewModel.settings.leftPinnedActions.append(action)
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.bordered)
                                Button("+ R") {
                                    viewModel.settings.rightPinnedActions.append(action)
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                }

                Section("Layout & Feel") {
                    Toggle("Dedicated Comma (,) & Period (.) Keys", isOn: $viewModel.settings.showCommaAndPeriod)
                    Toggle("Native iOS 26/27 UIGlassEffect", isOn: $viewModel.settings.useNativeGlassEffect)
                    Toggle("Key Press Popup Callouts", isOn: $viewModel.settings.enableKeyPopups)
                    Toggle("Haptic Feedback", isOn: $viewModel.settings.enableHaptics)
                    Toggle("Auto-Capitalize Sentences", isOn: $viewModel.settings.autoCapitalize)
                    Picker("Autocorrect Intensity", selection: Binding(
                        get: { viewModel.settings.effectiveAutocorrectIntensity },
                        set: { newValue in
                            viewModel.settings.autocorrectIntensity = newValue
                            viewModel.settings.enableAutocorrect = (newValue != .off)
                        }
                    )) {
                        ForEach(AutocorrectIntensity.allCases) { level in
                            Text(level.title).tag(level)
                        }
                    }
                    Text(viewModel.settings.effectiveAutocorrectIntensity.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("Double-Space inserts Period", isOn: $viewModel.settings.doubleSpacePeriod)
                    Picker("Appearance", selection: $viewModel.settings.appearance) {
                        ForEach(KeyboardAppearancePreference.allCases) { pref in
                            Text(pref.title).tag(pref)
                        }
                    }
                }

                Section {
                    Button("Reset to iOS 27 Default", role: .destructive) {
                        viewModel.settings = .default
                    }
                }
            }
            .navigationTitle("Top Bar")
            .toolbar {
                EditButton()
            }
        }
    }

    private enum Side { case left, right }

    private func pinnedRow(action: TopBarAction, side: Side) -> some View {
        HStack(spacing: 12) {
            Image(systemName: action.systemImage)
                .frame(width: 24)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title)
                    .font(.body)
                Text(action.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(side == .left ? "→ R" : "← L") {
                if side == .left {
                    viewModel.settings.leftPinnedActions.removeAll { $0 == action }
                    viewModel.settings.rightPinnedActions.append(action)
                } else {
                    viewModel.settings.rightPinnedActions.removeAll { $0 == action }
                    viewModel.settings.leftPinnedActions.append(action)
                }
            }
            .font(.caption.weight(.medium))
            .buttonStyle(.bordered)
            Button {
                if side == .left {
                    viewModel.settings.leftPinnedActions.removeAll { $0 == action }
                } else {
                    viewModel.settings.rightPinnedActions.removeAll { $0 == action }
                }
            } label: {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
        }
    }
}
