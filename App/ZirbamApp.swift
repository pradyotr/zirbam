import SwiftUI

@main
struct ZirbamApp: App {
    @StateObject private var library = LibraryModel()
    @StateObject private var providers = ProviderSettings()
    @StateObject private var conversation = ConversationModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(providers)
                .environmentObject(conversation)
                .task { await library.load() }
                // "Open in Zirbam" / Share sheet: iOS copies the PDF into Documents/Inbox and hands us its URL.
                .onOpenURL { url in
                    Task { await library.importFiles([url]) }
                }
        }
    }
}
