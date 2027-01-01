import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct LiveTestView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var realInputText = ""
    @State private var lastHapticStep: Int = -1
    @FocusState private var isRealFieldFocused: Bool

    #if canImport(UIKit)
    private let softHapticGenerator = UIImpactFeedbackGenerator(style: .soft)
    private let lightHapticGenerator = UIImpactFeedbackGenerator(style: .light)
    private let mediumHapticGenerator = UIImpactFeedbackGenerator(style: .medium)
    #endif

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

                    // Interactive haptic intensity demo card
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Haptic Intensity")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(Int(round(viewModel.settings.hapticIntensity * 100)))%")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(.secondary)
                        }

                        if !SharedStore.shared.isUsingAppGroup {
                            Text("Preview only — adjust live in Keyboard Settings (hold 123).")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }

                        Slider(value: $viewModel.settings.hapticIntensity, in: 0.15...1.0)
                            .onChange(of: viewModel.settings.hapticIntensity) { _, newValue in
                                let step = Int(round(newValue * 20))
                                if step != lastHapticStep {
                                    lastHapticStep = step
                                    playDemoHaptic(newValue)
                                }
                            }

                        Button {
                            isRealFieldFocused = true
                            playDemoHaptic(viewModel.settings.hapticIntensity)
                        } label: {
                            Label("Test on Keyboard", systemImage: "keyboard")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground))
                    )
                    .padding(.top, 4)
                }
                .padding()
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Try")
            .onAppear {
                #if canImport(UIKit)
                softHapticGenerator.prepare()
                lightHapticGenerator.prepare()
                mediumHapticGenerator.prepare()
                #endif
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

    private func playDemoHaptic(_ intensity: Double) {
        #if canImport(UIKit)
        let level = min(1.0, max(0.15, intensity))
        let generator: UIImpactFeedbackGenerator
        if level < 0.40 {
            generator = softHapticGenerator
        } else if level > 0.72 {
            generator = mediumHapticGenerator
        } else {
            generator = lightHapticGenerator
        }
        generator.impactOccurred(intensity: CGFloat(level))
        #endif
    }
}
