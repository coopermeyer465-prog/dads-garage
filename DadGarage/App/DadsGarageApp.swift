import SwiftUI

@main @MainActor struct DadsGarageApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene { WindowGroup { RootView().environmentObject(model).preferredColorScheme(model.darkMode ? .dark : .light) } }
}

