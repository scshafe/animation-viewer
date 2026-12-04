import AnimationViewerKit
import SwiftUI

/// The skeleton's one screen: the library's two shelves, empty until the
/// design (docs/design.md) defines the feed and its models.
struct LibraryView: View {
    var body: some View {
        NavigationStack {
            List(Shelf.allCases) { shelf in
                VStack(alignment: .leading, spacing: 4) {
                    Text(shelf.title).font(.headline)
                    Text(shelf.summary).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Animations")
        }
    }
}

#Preview {
    LibraryView()
}
