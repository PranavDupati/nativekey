import SwiftUI

struct SetupPrivacyView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var showClearedBanner = false

    var body: some View {
        List {
            Section("Offline Guarantee") {
                Label("Zero network APIs or linked frameworks", systemImage: "wifi.slash")
                Label("PrivacyInfo.xcprivacy manifest included", systemImage: "doc.badge.gearshape")
                Label("No tracking, ads, analytics, or subscriptions", systemImage: "checkmark.seal")
                Label("No password or keystroke logging", systemImage: "lock.shield")
            }

            Section {
                Text("iOS bundles clipboard reading and network access under the single “Allow Full Access” switch. nativekey has zero networking code; keep Full Access OFF to block everything outside the keyboard sandbox.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Storage: \(SharedStore.shared.storageDescription)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Full Access & Storage")
            }

            Section("Notes") {
                DisclosureGroup("Shared data") {
                    Text("The app and keyboard share settings and clips only when both targets have the same App Group entitlement. Otherwise each keeps its own on-device storage.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup("Bottom bar") {
                    Text("nativekey leaves the bottom row clear so iOS's native Emoji/Globe and Dictation controls stay unobstructed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup("Undo & Redo") {
                    Text("Tracks edits for the current field only. Moving the cursor, switching fields, or hiding the keyboard resets this temporary history.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Open-Source Credits") {
                CreditRow(title: "SymSpell", subtitle: "Wolf Garbe · MIT License (25k English dictionary)")
                CreditRow(title: "SHARK2 & FlorisBoard", subtitle: "Kristensson/Zhai · Apache-2.0 swipe reference")
                CreditRow(title: "AOSP LatinIME · FUTO · HeliBoard", subtitle: "Multi-touch & rollover references")
                CreditRow(title: "KeyboardKit · Unexpected Keyboard", subtitle: "iOS architecture & flick references")
                CreditRow(title: "Function Keyboard & @peterdev934", subtitle: "Bubbled actions & delete-scrub inspiration")
            }

            Section {
                Button("Reset App Settings & Clear Clips", role: .destructive) {
                    SharedStore.shared.clearAllData()
                    viewModel.settings = .default
                    viewModel.clipboardStore.clearAll()
                    showClearedBanner = true
                }
                if showClearedBanner {
                    Text("App settings reset and clips cleared.")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            } footer: {
                Text("Clears data in this app's storage only. Clips and learned words stored separately by the keyboard remain untouched.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Privacy & Data")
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
