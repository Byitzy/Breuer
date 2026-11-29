import SwiftUI

@main
struct BreuerApp: App {
    var body: some Scene {
        WindowGroup {
            if let client = Backend.client {
                RootView(model: AppModel(client: client))
            } else {
                MissingConfigView()
            }
        }
    }
}
