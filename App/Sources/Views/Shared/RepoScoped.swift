import SwiftUI

/// Prefixes a row with "project / repository": lists that span every project (inbox, search) must say where an item lives.
struct RepoScoped<Content: View>: View {
    let project: String?
    let repository: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(project.flatMap { $0.isEmpty ? nil : $0 }.map { "\($0) / \(repository)" } ?? repository, systemImage: "books.vertical")
                .font(Theme.Font.rowCaption).foregroundStyle(.secondary).lineLimit(1)
                .labelStyle(.titleAndIcon)
            content()
        }
    }
}
