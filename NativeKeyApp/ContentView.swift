import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var viewModel: AppViewModel

    var body: some View {
        TabView {
            LiveTestView()
                .tabItem {
                    Label("Try", systemImage: "keyboard")
                }

            TopBarCustomizerView()
                .tabItem {
                    Label("Top Bar", systemImage: "slider.horizontal.3")
                }

            ClipboardHistoryView(clipboardStore: viewModel.clipboardStore)
                .tabItem {
                    Label("Clipboard", systemImage: "doc.on.clipboard")
                }

            TypingSettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape")
                }

            SetupPrivacyView()
                .tabItem {
                    Label("Privacy", systemImage: "hand.raised.shield")
                }
        }
    }
}
