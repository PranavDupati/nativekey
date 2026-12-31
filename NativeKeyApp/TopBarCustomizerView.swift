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
                Section {
                    Toggle("Show Top Bar", isOn: $viewModel.settings.showTopBar)
                    Picker("Mode", selection: $viewModel.settings.topBarMode) {
                        ForEach(TopBarDisplayMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .disabled(!viewModel.settings.showTopBar)
                    .opacity(viewModel.settings.showTopBar ? 1.0 : 0.45)
                    Text(viewModel.settings.topBarMode.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("Bubbled Side Buttons", isOn: $viewModel.settings.bubbleTopBarActions)
                        .disabled(!viewModel.settings.showTopBar)
                        .opacity(viewModel.settings.showTopBar ? 1.0 : 0.45)
                    Text("Wraps pinned top-bar shortcuts in circular frosted glass bubbles (inspired by Function Keyboard by Jake Mor).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Top Bar Style")
                } footer: {
                    if !SharedStore.shared.isUsingAppGroup {
                        Text("Free Personal Team builds isolate this app from the keyboard extension, so these controls only update the Try tab preview. To customize Show Top Bar, Style, Bubbled Side Buttons & Shortcuts live on the keyboard, tap ⚙️ or long-press the top bar / 123 inside nativekey.")
                    }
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

                Section {
                    Button("Reset Top Bar to Default", role: .destructive) {
                        let defaults = KeyboardSettings.default
                        viewModel.settings.showTopBar = defaults.showTopBar
                        viewModel.settings.topBarMode = defaults.topBarMode
                        viewModel.settings.leftPinnedActions = defaults.leftPinnedActions
                        viewModel.settings.rightPinnedActions = defaults.rightPinnedActions
                        viewModel.settings.bubbleTopBarActions = defaults.bubbleTopBarActions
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
