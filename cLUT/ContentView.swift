import SwiftUI
import UIKit

struct ContentView: View {
    @State private var library = Library()
    @State private var showSplash = true

    var body: some View {
        ZStack {
            NavigationStack {
                GalleryView()
            }
            .environment(library)
            .tint(Theme.accent)

            if showSplash {
                SplashView {
                    withAnimation(.easeOut(duration: 0.4)) { showSplash = false }
                }
                .transition(.opacity)
                .zIndex(1)
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

#Preview {
    ContentView()
}
