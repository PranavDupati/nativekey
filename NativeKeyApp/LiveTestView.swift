import SwiftUI

struct LiveTestView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var realInputText = ""
    @State private var useRealKeyboard = false
    @FocusState private var isRealFieldFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Scrolls on a small iPhone, where the demo keyboard would otherwise slide under the tab bar.
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Preview Mode", selection: $useRealKeyboard) {
                            Text("Liquid Glass Demo").tag(false)
                            Text("System Keyboard Test").tag(true)
                        }
                        .pickerStyle(.segmented)

                        if useRealKeyboard {
                            TextField("Tap here, then switch to nativekey using 🌐", text: $realInputText, axis: .vertical)
                                .textFieldStyle(.roundedBorder)
                                .lineLimit(3...6)
                                .focused($isRealFieldFocused)
                                .contentShape(Rectangle())
                                .onTapGesture { isRealFieldFocused = true } // The empty lines below the text ignore taps.

                            Text("After enabling nativekey in Settings → General → Keyboard → Keyboards, tap the 🌐 globe key on the bottom-left to type with the live extension.")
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
                }
                .scrollBounceBehavior(.basedOnSize)

                if !useRealKeyboard {
                    NativeKeyPreviewKeyboard(
                        text: $viewModel.playgroundText,
                        settings: $viewModel.settings,
                        clipboardStore: viewModel.clipboardStore,
                        showBackdropIcons: true,
                        isIPadLayout: UIDevice.current.userInterfaceIdiom == .pad
                    )
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("nativekey")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    let isCurrentlyDark: Bool = {
                        switch viewModel.settings.appearance {
                        case .dark: return true
                        case .light: return false
                        case .system: return systemColorScheme == .dark
                        }
                    }()
                    Button {
                        viewModel.settings.appearance = isCurrentlyDark ? .light : .dark
                    } label: {
                        Image(systemName: isCurrentlyDark ? "moon.fill" : "sun.max.fill")
                    }
                }
            }
        }
    }
}
