import SwiftUI

struct SetupPrivacyView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var showClearedBanner = false

    var body: some View {
        NavigationStack {
            List {
                Section("Enable nativekey on iPhone & iPad") {
                    StepRow(number: "1", title: "Open Settings", detail: "Go to Settings → General → Keyboard → Keyboards.")
                    StepRow(number: "2", title: "Add nativekey", detail: "Tap “Add New Keyboard…” and select nativekey.")
                    StepRow(number: "3", title: "Optional: Allow Full Access", detail: "Required ONLY if you want to read the iOS system clipboard (for Paste & Save Copied). Typing works 100% offline without it.")
                    StepRow(number: "4", title: "Switch with 🌐", detail: "Hold or tap the globe icon in any app to switch to nativekey.")
                }

                Section("100% Offline & Privacy Guarantee") {
                    Label("Zero network APIs or linked network frameworks", systemImage: "wifi.slash")
                    Label("Official Apple PrivacyInfo.xcprivacy included", systemImage: "doc.badge.gearshape")
                    Label("Zero tracking, ads, analytics, or subscriptions", systemImage: "checkmark.seal")
                    Label("No password or keystroke logging", systemImage: "lock.shield")
                    Text("Current storage: \(SharedStore.shared.storageDescription)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Honest note: iOS bundles clipboard reading (UIPasteboard) and network access under the single “Allow Full Access” switch. nativekey contains zero networking code; leave Full Access OFF if you want iOS itself to kernel-block all access outside the sandbox.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Honest iOS Platform Notes") {
                    DisclosureGroup("Why no App Group sync on free signing?") {
                        Text("Apple's free 7-day Personal Team signing doesn't include App Group entitlements by default. nativekey gracefully keeps its own persistent clipboard history & settings inside the keyboard sandbox, and automatically upgrades to shared App Group sync when signed with a paid Apple Developer account.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    DisclosureGroup("Bottom Emoji & Dictation Row") {
                        Text("nativekey places zero custom buttons in the bottom row so iOS's native Globe/Emoji and Dictation microphone controls have full unobstructed space. All nativekey actions live cleanly in the customizable top bar (left & right sides).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    DisclosureGroup("How do Undo & Redo work?") {
                        Text("Because Apple does not expose the host app's UndoManager to custom keyboards, nativekey tracks your typing bursts and deletions locally inside the current session so Undo and Redo work in every app.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Open-Source Credits") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("SymSpell — Wolf Garbe (MIT License)")
                            .font(.subheadline.weight(.semibold))
                        Text("Powers nativekey's offline Symmetric Delete autocorrect and 25,000-word English frequency dictionary. See THIRD_PARTY_NOTICES.md in the repo.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button("Erase All Local nativekey Data", role: .destructive) {
                        SharedStore.shared.clearAllData()
                        viewModel.settings = .default
                        viewModel.clipboardStore.clearAll()
                        showClearedBanner = true
                    }
                    if showClearedBanner {
                        Text("All local settings and clipboard items erased.")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
            }
            .navigationTitle("Privacy & Setup")
        }
    }
}

private struct StepRow: View {
    let number: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.accentColor))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
