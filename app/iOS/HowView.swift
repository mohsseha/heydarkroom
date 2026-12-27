import SwiftUI

/// How to talk to the camera, and what you can say. Also a crib sheet when you're out.
struct HowView: View {
    @Environment(\.dismiss) private var dismiss
    private let words: [(say: String, gets: String)] = [
        ("Last one, XPan", "A wide strip"),
        ("XPan, keep the sky", "The strip, higher up"),
        ("Last four, stitch", "Four photos, one picture"),
        ("Last five, good eyes", "The one where nobody blinks"),
        ("Last one, vivid", "Or natural, muted, gritty, black and white"),
        ("Last one, Kodachrome", "Or any film by name"),
        ("Next two, XPan", "Photos you take after the note"),
        ("Never mind", "Forgets this note"),
    ]
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    VStack(alignment: .leading, spacing: 18) {
                        StepRow(n: 1, title: "Take your photos")
                        StepRow(n: 2, title: "Cover the lens, press record, say what you want", detail: "Under 20 seconds. Press again to stop.")
                        StepRow(n: 3, title: "Plug the camera into the phone", detail: "Choose MSC, not MTP.")
                        StepRow(n: 4, title: "Look, keep, save", detail: "Nothing is saved until you say so.")
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Say").font(.title3.weight(.semibold)).padding(.bottom, 8)
                        ForEach(words, id: \.say) { word in
                            Divider()
                            VStack(alignment: .leading, spacing: 2) { Text(word.say).font(.headline); Text(word.gets).font(.subheadline).foregroundStyle(Color.quiet) }.padding(.vertical, 10)
                        }
                        Divider()
                        Text("Or mix them: last four, stitch, XPan, muted.").font(.subheadline).foregroundStyle(Color.quiet).padding(.top, 12)
                    }
                }
                .padding(20)
            }
            .background(Color.room)
            .navigationTitle("How it works").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() }.tint(.white) } }
        }
    }
}
