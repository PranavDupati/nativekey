import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ClipboardHistoryView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var newSnippet = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Add or Capture") {
                    HStack {
                        TextField("Add a pinned snippet or note…", text: $newSnippet)
                        Button("Save") {
                            if viewModel.clipboardStore.add(newSnippet, sourceNote: "Manual") {
                                newSnippet = ""
                            }
                        }
                        .disabled(newSnippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    #if canImport(UIKit)
                    Button {
                        if let clip = UIPasteboard.general.string {
                            viewModel.clipboardStore.add(clip, sourceNote: "Clipboard")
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

                Section("Saved Clips (\(viewModel.clipboardStore.items.count))") {
                    if viewModel.clipboardStore.items.isEmpty {
                        Text("No clipboard history yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.clipboardStore.items) { item in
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
                                    viewModel.clipboardStore.togglePin(item)
                                } label: {
                                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                                        .foregroundStyle(item.isPinned ? .orange : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    viewModel.clipboardStore.delete(item)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Clipboard")
            .toolbar {
                if !viewModel.clipboardStore.items.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear Unpinned") {
                            viewModel.clipboardStore.clearUnpinned()
                        }
                    }
                }
            }
        }
    }
}
