import SwiftUI
import Combine

enum AppTab: Hashable {
    case home
    case tryKeyboard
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

    func openLiveTest() {
        preferLiveKeyboardTest = true
        selectedTab = .tryKeyboard
    }
}
