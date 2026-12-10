import SwiftUI
import ZirbamCore

/// Placeholder home screen for step 0. Proves the app, the core package and the icon build and install.
struct ContentView: View {
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: "books.vertical")
                    .font(.system(size: 56))
                    .foregroundStyle(.tint)
                Text(Zirbam.name)
                    .font(.largeTitle.bold())
                Text(Zirbam.tagline)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text("Version \(Zirbam.versionString(info: Bundle.main.infoDictionary))")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            .padding()
        }
    }
}
