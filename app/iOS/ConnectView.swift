import SwiftUI
import UniformTypeIdentifiers

/// What to do on the camera, and what to tap in iOS's own list, which explains nothing.
struct ConnectView: View {
    let picked: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) { ConnectSteps() }.padding(20).padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.room)
            .navigationTitle("Connect").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() }.tint(.white) } }
            .safeAreaInset(edge: .bottom) {
                Button { choosing = true } label: { Text("Choose the camera") }.buttonStyle(.big(.main)).padding(16).background(Color.room)
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { dismiss(); picked(url) }
        }
    }
}

struct ConnectSteps: View {
    var body: some View {
        StepRow(n: 1, title: "Plug the camera into the phone", detail: "USB-C cable, or a card reader.")
        StepRow(n: 2, title: "Choose MSC, not MTP", detail: "The camera asks: Image Transfer (MSC).\nIf it doesn't: MENU > Setup > USB > USB Connection Mode > MassStorage(MSC).")
        StepRow(n: 3, title: "Tap the camera, then Open", detail: "It's under Locations, maybe as Untitled. Stay out of its folders.")
        Text("Not in the list? Try another cable: some only charge. Then MENU > Setup > USB: set USB LUN Setting to Single and USB Power Supply to Off.\n\nNothing on the card is ever changed.").font(.footnote).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
    }
}
