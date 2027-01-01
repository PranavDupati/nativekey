import SwiftUI

struct LiveTestView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var realInputText = ""
    @State private var useRealKeyboard = true
    @FocusState private var isRealFieldFocused: Bool

    private let quickPrompts = [
        "Pull down Q → 1",
        "Swipe “hello”",
        "Slide left on ⌫",
        "Hold top bar for ⚙️"
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Scrolls on small iPhones so the preview keyboard never clips behind the tab bar.
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Picker("Mode", selection: $useRealKeyboard) {
                            Text("Live Keyboard").tag(true)
                            Text("Preview").tag(false)
                        }
                        .pickerStyle(.segmented)

                        if useRealKeyboard {
                            VStack(alignment: .leading, spacing: 10) {
                                TextField("Tap here, then switch with 🌐", text: $realInputText, axis: .vertical)
                                    .textFieldStyle(.plain)
                                    .lineLimit(4...8)
                                    .focused($isRealFieldFocused)
                                    .padding(14)
                                    .frame(minHeight: 112, alignment: .topLeading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .fill(Color(.secondarySystemGroupedBackground))
                                    )
                                    .contentShape(Rectangle())
                                    .onTapGesture { isRealFieldFocused = true }

                                if !realInputText.isEmpty {
                                    HStack {
                                        Spacer()
                                        Button("Clear") {
                                            realInputText = ""
                                        }
                                        .font(.caption.weight(.medium))
                                    }
                                }

                                Text("Things to try")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 4)

                                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                                    ForEach(quickPrompts, id: \.self) { tip in
                                        Text(tip)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 9)
                                            .background(
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .fill(Color(.secondarySystemGroupedBackground))
                                            )
                                    }
                                }
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("Preview Buffer")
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
            .navigationTitle("Try")
            .onAppear {
                if viewModel.preferLiveKeyboardTest {
                    useRealKeyboard = true
                    viewModel.preferLiveKeyboardTest = false
                    isRealFieldFocused = true
                }
            }
            .onChange(of: viewModel.preferLiveKeyboardTest) { _, shouldOpen in
                if shouldOpen {
                    useRealKeyboard = true
                    viewModel.preferLiveKeyboardTest = false
                    isRealFieldFocused = true
                }
            }
            .toolbar {
                if !useRealKeyboard {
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
}
