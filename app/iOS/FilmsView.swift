import HeyDarkroomCore
import SwiftUI

/// Fuji's own colour tables. They can't come with the app, so you download them once and choose them here.
struct FilmsView: View {
    @Environment(DarkroomModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                if let message { Text(message) }
                ForEach(Mood.allCases, id: \.self) { mood in
                    Section(mood == .blackAndWhite ? "Black and white" : mood.title) {
                        ForEach(mood.films, id: \.self) { film in
                            let have = model.films.contains(film)
                            HStack {
                                VStack(alignment: .leading, spacing: 2) { Text(film.title); Text(film.feel).font(.subheadline).foregroundStyle(Color.quiet) }
                                Spacer(); if !have { Text("Not imported").font(.subheadline).foregroundStyle(Color.quiet) }
                            }
                            .accessibilityElement(children: .combine).accessibilityValue(have ? "Imported" : "Not imported")
                        }
                    }
                }
                if model.films.count < Film.allCases.count {
                    Section("How to get them") {
                        Text("1. Download “GFX ETERNA 55, 3D LUT” from Fujifilm")
                        Text("2. Tap it in Files to unzip it")
                        Text("3. Choose that folder here")
                        Link("Open Fujifilm's page", destination: URL(string: "https://www.fujifilm-x.com/global/support/download/lut/")!)
                    }
                    .font(.subheadline)
                }
                Text("Best from a RAW, close from a JPG. Kodachrome, Ektachrome, Ektar, Tri-X, HP5 and Acros Red are our own take.").font(.footnote).foregroundStyle(Color.quiet).listRowBackground(Color.clear)
            }
            .scrollContentBackground(.hidden).background(Color.room)
            .navigationTitle("Film looks").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() }.tint(.white) } }
            .safeAreaInset(edge: .bottom) {
                Button { choosing = true } label: { Text("Choose the folder") }
                    .buttonStyle(.big(model.films.count < Film.allCases.count ? .main : .plain)).padding(16).background(Color.room)
            }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder, .init(filenameExtension: "cube") ?? .data, .zip]) { result in
                if case .success(let url) = result { Task { message = await model.importFilms(url) } }
            }
        }
    }
}
