import SwiftUI

/// Standard SwiftUI entry point. Using it (instead of starting NSApplication by hand) lets the
/// App Intents runtime connect, which Spotlight actions and the Focus filter need.
@main
struct AibarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        // aibar has no regular windows; its UI is the Dock field, panels and the menu bar item.
        Settings { EmptyView() }
    }
}
