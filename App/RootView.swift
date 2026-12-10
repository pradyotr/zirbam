import SwiftUI

/// Two tabs: ask questions, and manage the library.
struct RootView: View {
    var body: some View {
        TabView {
            AskView()
                .tabItem { Label("Ask", systemImage: "text.bubble") }
            LibraryView()
                .tabItem { Label("Library", systemImage: "books.vertical") }
        }
    }
}
