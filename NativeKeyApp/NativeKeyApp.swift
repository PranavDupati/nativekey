import SwiftUI
import Combine

@main
struct NativeKeyApp: App {
    @StateObject private var viewModel = AppViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(viewModel)
        }
    }
}

@MainActor
final class AppViewModel: ObservableObject {
    @Published var settings: KeyboardSettings {
        didSet {
            SharedStore.shared.saveSettings(settings)
        }
    }
    @Published var clipboardStore: ClipboardStore
    @Published var playgroundText: String = "Hey! Testing nativekey, with dedicated comma and period keys."

    init() {
        self.settings = SharedStore.shared.loadSettings()
        let store = ClipboardStore()
        store.seedDemoItemsIfEmpty()
        self.clipboardStore = store
    }
}
