import HeyDarkroomCore
import SwiftUI

/// Behind Debug: how it got there. Each look it took, with the picture as it saw it, what it thought, and what it did.
struct StepsView: View {
    @Environment(\.dismiss) private var dismiss
    let picture: Picture

    var body: some View {
        NavigationStack {
            ScrollViewReader { page in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 26) { ForEach(Array(picture.looks.enumerated()), id: \.element.id) { i, look in step(look, isNew: i == 0 || !look.isCheck).id(look.id) } }.padding(16)
                }
                .onChange(of: picture.looks.count, initial: true) { if let last = picture.looks.last { withAnimation { page.scrollTo(last.id, anchor: .bottom) } } }
            }
            .background(Color.room).navigationTitle("Steps").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() }.tint(.white) } }
        }
    }
    private func step(_ look: Picture.Look, isNew: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if isNew { Text("“\(look.said)”").font(.headline) }
            if let seen = look.seen, let image = UIImage(data: seen) { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 260).clipShape(.rect(cornerRadius: .corner)).accessibilityLabel("What it saw") }
            if !look.advice.thought.isEmpty { Text(look.advice.thought).font(.subheadline) }
            Text(look.advice.tools.isEmpty ? look.isCheck ? "Good as it is" : "Nothing to do" : look.advice.tools).font(.footnote.monospaced()).foregroundStyle(Color.safelight)
            Text(([look.advice.by, look.advice.seconds > 0 ? String(format: "%.1f s", look.advice.seconds) : nil].compactMap(\.self).joined(separator: ", ")) + (look.after.isEmpty ? "" : "\nNow: \(look.after)")).font(.footnote).foregroundStyle(Color.quiet)
        }
        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).accessibilityElement(children: .combine).accessibilityIdentifier("step")
    }
}
