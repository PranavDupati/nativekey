import SwiftUI

struct SetupPrivacyView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var showResetConfirm = false
    @State private var showClearedBanner = false

    var body: some View {
        List {
            Section("Offline Guarantee") {
                PrivacyRow(icon: "wifi.slash", tint: .green, title: "Zero network APIs or linked frameworks")
                PrivacyRow(icon: "doc.badge.gearshape", tint: .blue, title: "PrivacyInfo.xcprivacy manifest included")
                PrivacyRow(icon: "checkmark.seal", tint: .indigo, title: "No tracking, ads, analytics, or subscriptions")
                PrivacyRow(icon: "lock.shield", tint: .orange, title: "No password or keystroke logging")
            }

            Section {
                Text("iOS bundles clipboard reading and network access under the single “Allow Full Access” switch. nativekey has zero networking code; keep Full Access OFF to block everything outside the keyboard sandbox.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("Storage: \(SharedStore.shared.storageDescription)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Full Access & Storage")
            }

            Section("Notes") {
                DisclosureGroup("Shared data") {
                    Text("The app and keyboard share settings and clips only when both targets have the same App Group entitlement. Otherwise each keeps its own on-device storage.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup("Bottom bar") {
                    Text("nativekey leaves the bottom row clear so iOS's native Emoji/Globe and Dictation controls stay unobstructed.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup("Undo & Redo") {
                    Text("Tracks edits for the current field only. Moving the cursor, switching fields, or hiding the keyboard resets this temporary history.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Open-Source Credits") {
                CreditRow(title: "youcoded/swipe-typing · OpenSwipe", subtitle: "Destin Moss · MIT License (2.0 MB neural swipe model)")
                CreditRow(title: "FUTO swipe.futo.org", subtitle: "FUTO · MIT License (human swipe training dataset)")
                CreditRow(title: "SymSpell", subtitle: "Wolf Garbe · MIT License (25k unigrams & 150k bigrams)")
                CreditRow(title: "SHARK2 & FlorisBoard", subtitle: "Kristensson/Zhai · Apache-2.0 swipe reference")
                CreditRow(title: "AOSP LatinIME · FUTO · HeliBoard", subtitle: "Multi-touch, rollover & spatial hit-test references")
                CreditRow(title: "KeyboardKit · Unexpected Keyboard", subtitle: "iOS architecture & flick references")
                CreditRow(title: "vibe-security-skill", subtitle: "Chris Raroque & Aloa · MIT security audit checklist")
                CreditRow(title: "Function Keyboard & @peterdev934", subtitle: "Bubbled actions & delete-scrub inspiration")
            }

            Section {
                Button("Reset App Settings & Clear Clips", role: .destructive) {
                    showResetConfirm = true
                }
                if showClearedBanner {
                    Label("App settings reset and clips cleared.", systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.green)
                }
            } footer: {
                Text("Clears data in this app's storage only. Clips and learned words stored separately by the keyboard remain untouched.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Privacy & Data")
        .confirmationDialog(
            "Reset App Settings & Clear Clips?",
            isPresented: $showResetConfirm,
            titleVisibility: .visible
        ) {
            Button("Reset & Clear", role: .destructive) {
                SharedStore.shared.clearAllData()
                viewModel.settings = .default
                viewModel.clipboardStore.clearAll()
                showClearedBanner = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes saved clips and preferences in the companion app.")
        }
    }
}

private struct PrivacyRow: View {
    let icon: String
    let tint: Color
    let title: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint))
            Text(title)
                .font(.subheadline)
        }
    }
}

private struct CreditRow: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.subheadline.weight(.medium))
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 1)
    }
}
