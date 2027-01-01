import SwiftUI

struct LiveTestView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var realInputText = ""
    @FocusState private var isRealFieldFocused: Bool

    private let quickPrompts = [
        "Pull down Q → 1",
        "Swipe “hello”",
        "Slide left on ⌫",
        "Hold top bar or 123 for Settings"
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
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
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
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
