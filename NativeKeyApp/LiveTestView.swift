import SwiftUI

struct LiveTestView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var realInputText = ""
    @FocusState private var isRealFieldFocused: Bool

    private let quickPrompts: [(icon: String, text: String)] = [
        ("arrow.down.to.line", "Pull down Q → 1"),
        ("scribble.variable", "Swipe “hello”"),
        ("delete.left", "Slide left on ⌫"),
        ("slider.horizontal.3", "Hold top bar or 123")
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .trailing, spacing: 8) {
                        TextField("Tap here to try the keyboard.", text: $realInputText, axis: .vertical)
                            .textFieldStyle(.plain)
                            .lineLimit(4...8)
                            .focused($isRealFieldFocused)
                            .padding(16)
                            .frame(minHeight: 120, alignment: .topLeading)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Color(.secondarySystemGroupedBackground))
                            )
                            .contentShape(Rectangle())
                            .onTapGesture { isRealFieldFocused = true }

                        if !realInputText.isEmpty {
                            Button {
                                realInputText = ""
                            } label: {
                                Label("Clear", systemImage: "xmark.circle.fill")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                        }
                    }

                    Text("THINGS TO TRY")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(quickPrompts, id: \.text) { tip in
                            VStack(alignment: .leading, spacing: 8) {
                                Image(systemName: tip.icon)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                Text(tip.text)
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(14)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Color(.secondarySystemGroupedBackground))
                            )
                        }
                    }
                }
                .padding()
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Try")
            .onAppear {
                if viewModel.preferLiveKeyboardTest {
                    viewModel.preferLiveKeyboardTest = false
                    isRealFieldFocused = true
                }
            }
            .onChange(of: viewModel.preferLiveKeyboardTest) { _, shouldOpen in
                if shouldOpen {
                    viewModel.preferLiveKeyboardTest = false
                    isRealFieldFocused = true
                }
            }
        }
    }
}
