import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ClipboardHistoryView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @ObservedObject var clipboardStore: ClipboardStore
    @State private var newSnippet = ""
    @State private var saveError: String?

    private func save(_ text: String, source: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            saveError = "No text to save."
            return false
        }
        let saved = clipboardStore.add(text, sourceNote: source)
        saveError = saved ? nil : "Unpin a clip or increase the item limit to save more."
        return saved
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Add or Capture") {
                    HStack {
                        TextField("Add a snippet or note…", text: $newSnippet)
                        Button("Save") {
                            if save(newSnippet, source: "Manual") {
                                newSnippet = ""
                            }
                        }
                        .disabled(newSnippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    #if canImport(UIKit)
                    Button {
                        if let clip = UIPasteboard.general.string {
                            _ = save(clip, source: "Clipboard")
                        } else {
                            saveError = "No text to save."
                        }
                    } label: {
                        Label("Import Current System Clipboard", systemImage: "doc.on.clipboard.fill")
                    }
                    #endif
                }

                Section {
                    Toggle("Auto-capture when keyboard opens", isOn: $viewModel.settings.autoCaptureClipboard)
                    Stepper("Max items: \(viewModel.settings.maxClipboardItems)", value: $viewModel.settings.maxClipboardItems, in: 10...200, step: 10)
                } header: {
                    Text("Clipboard Preferences")
                } footer: {
                    Text("Auto-capture is off by default so iOS doesn't show a paste permission banner every time you open the keyboard. Everything is stored locally on-device.")
                }

                Section("Saved Clips (\(clipboardStore.items.count))") {
                    if clipboardStore.items.isEmpty {
                        Text("No clipboard history yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(clipboardStore.items) { item in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.previewText)
                                        .lineLimit(2)
                                    Text("\(item.isPinned ? "Pinned · " : "")\(item.characterCountLabel) · \(item.sourceNote)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    clipboardStore.togglePin(item)
                                } label: {
                                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                                        .foregroundStyle(item.isPinned ? .orange : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    clipboardStore.delete(item)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Clipboard")
            .alert("Clip not saved", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
            .toolbar {
                if !clipboardStore.items.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear Unpinned") {
                            clipboardStore.clearUnpinned()
                        }
                    }
                }
            }
        }
    }
}
