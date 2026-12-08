import SwiftUI

@main struct DadsGarageApp: App {
    @State private var model = AppModel()
    var body: some Scene { WindowGroup { RootView().environment(model).preferredColorScheme(model.darkMode ? .dark : .light) } }
}

