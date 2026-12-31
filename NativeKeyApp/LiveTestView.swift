import SwiftUI

struct LiveTestView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var realInputText = ""
    @State private var useRealKeyboard = false
    @FocusState private var isRealFieldFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Preview Mode", selection: $useRealKeyboard) {
                        Text("Liquid Glass Demo").tag(false)
                        Text("System Keyboard Test").tag(true)
                    }
                    .pickerStyle(.segmented)

                    if useRealKeyboard {
                        TextField("Tap here, then switch to NativeKey using 🌐", text: $realInputText, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .lineLimit(3...6)
                            .focused($isRealFieldFocused)

                        Text("After enabling NativeKey in Settings → General → Keyboard → Keyboards, tap the 🌐 globe key on the bottom-left to type with the live extension.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Live Preview Buffer")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Clear") {
                                    viewModel.playgroundText = ""
                                }
                                .font(.caption)
                            }
                            Text(viewModel.playgroundText.isEmpty ? "Tap keys below to type…" : viewModel.playgroundText)
                                .font(.body)
                                .foregroundStyle(viewModel.playgroundText.isEmpty ? .tertiary : .primary)
                                .frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
                                .padding(12)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(Color(.secondarySystemGroupedBackground))
                                )
                        }

                        // Quick visual comparison toggles
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(TopBarDisplayMode.allCases) { mode in
                                    Button {
                                        viewModel.settings.topBarMode = mode
                                    } label: {
                                        Text(mode.title)
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(
                                                Capsule().fill(
                                                    viewModel.settings.topBarMode == mode
                                                        ? Color.accentColor
                                                        : Color(.secondarySystemGroupedBackground)
                                                )
                                            )
                                            .foregroundStyle(viewModel.settings.topBarMode == mode ? .white : .primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding()

                Spacer(minLength: 0)

                if !useRealKeyboard {
                    NativeKeyPreviewKeyboard(
                        text: $viewModel.playgroundText,
                        settings: $viewModel.settings,
                        clipboardStore: viewModel.clipboardStore,
                        showBackdropIcons: true
                    )
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("NativeKey")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        viewModel.settings.appearance = (viewModel.settings.appearance == .dark) ? .light : .dark
                    } label: {
                        Image(systemName: viewModel.settings.appearance == .dark ? "moon.fill" : "sun.max.fill")
                    }
                }
            }
        }
    }
}
