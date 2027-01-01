import SwiftUI
import Combine

enum AppTab: Hashable {
    case home
    case tryKeyboard
    case settings
}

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
    @Published var selectedTab: AppTab = .home
    @Published var preferLiveKeyboardTest: Bool = false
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
        self.clipboardStore = store
    }

    func openLiveTest() {
        preferLiveKeyboardTest = true
        selectedTab = .tryKeyboard
    }
}
