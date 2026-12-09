#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureSearchCore

public struct SearchStudioLabel: View {
    let studio: SearchStudio
    public init(_ studio: SearchStudio) { self.studio = studio }

    public var body: some View {
        Label {
            if studio.isCombined { Text("All matching studios") }
            else { Text(verbatim: studio.name) }
        } icon: { Image(systemName: "film.stack") }
        .accessibilityHint("Browse movies")
    }
}

public struct StudioMoviesView<Movies: View>: View {
    let studio: SearchStudio
    @State private var model: StudioMoviesModel
    @State private var request = 0
    @State private var completed: Int?
    @Environment(\.themePalette) private var palette
    private let movies: ([MediaItem]) -> Movies

    public init(studio: SearchStudio, model: StudioMoviesModel, @ViewBuilder movies: @escaping ([MediaItem]) -> Movies) {
        self.studio = studio
        _model = State(initialValue: model)
        self.movies = movies
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !model.isAuthorized {
                    Text(AppError.accessRestricted.userMessage)
                } else {
                    if !model.items.isEmpty { movies(model.items) }
                    if model.loading || completed == nil && model.items.isEmpty && model.error == nil {
                        ProgressView()
                    } else if let error = model.error {
                        Text(error.userMessage)
                        Button("Try Again") { request += 1 }
                    } else if model.hasMore {
                        Button("Load More") { request += 1 }
                    } else if model.items.isEmpty {
                        PlozzEmptyStateView("No movies found.")
                    }
                }
            }
            .padding()
        }
        .navigationTitle(Text(verbatim: studio.name))
        .tint(palette.primaryText)
        .task(id: request) {
            guard completed != request else { return }
            await model.loadMore()
            if !Task.isCancelled { completed = request }
        }
    }
}
#endif
