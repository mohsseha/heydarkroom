import HeyDarkroomCore
import SwiftUI

/// Tap the line that says what was done, and it opens into the whole conversation: what you said, what it answered, what came of it, and what it thought of its own work.
struct ConversationView: View {
    let turns: [Memory.Turn]
    /// Debug is on: also the picture as it saw it, the tools it used, and how long it took.
    let isDetailed: Bool

    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 20) { ForEach(turns) { turn($0).id($0.id) } }.padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading) }
            .defaultScrollAnchor(.bottom, for: .initialOffset).defaultScrollAnchor(.bottom, for: .sizeChanges).defaultScrollAnchor(.top, for: .alignment).scrollBounceBehavior(.basedOnSize).accessibilityIdentifier("conversation")
    }
    private func turn(_ turn: Memory.Turn) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("“\(turn.said)”").font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if turn.wasShown { Image(systemName: "eye").font(.caption).foregroundStyle(Color.safelight).accessibilityLabel("with the photo") }
            }
            Group {
                if !turn.answer.isEmpty { Text(turn.answer).font(.subheadline).fixedSize(horizontal: false, vertical: true) }
                ForEach(turn.looks.indices, id: \.self) { look(turn, $0) }
            }
            .opacity(turn.isBack ? 0.45 : 1)
            if !turn.trouble.isEmpty { Text(turn.trouble).font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if turn.isBack { Text("You took this back").font(.footnote).foregroundStyle(Color.quiet) }
        }
        .textSelection(.enabled).accessibilityElement(children: .combine).accessibilityIdentifier("turn")
    }
    @ViewBuilder private func look(_ turn: Memory.Turn, _ i: Int) -> some View {
        let look = turn.looks[i], did = turn.did(i).joined(separator: " · ")
        if isDetailed, let seen = look.seen, let image = UIImage(data: seen) { Image(uiImage: image).resizable().aspectRatio(contentMode: .fit).clipShape(.rect(cornerRadius: .corner)).frame(maxWidth: .infinity, maxHeight: 130, alignment: .leading).padding(.top, 4).accessibilityLabel("What it saw") }
        if look.isCheck { Text("Checked: \(look.advice.thought.isEmpty ? did.isEmpty ? "good as it is" : "not quite yet" : look.advice.thought)").font(.footnote).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true) }
        else if isDetailed, !look.advice.thought.isEmpty { Text(look.advice.thought).font(.footnote).foregroundStyle(Color.quiet) }
        if !did.isEmpty { Text(did).font(.footnote.weight(.medium)).foregroundStyle(Color.safelight).fixedSize(horizontal: false, vertical: true) }
        if isDetailed, !look.advice.by.isEmpty { Text("\(look.advice.tools.isEmpty ? "no tools" : look.advice.tools)\n\(look.advice.by)\(look.advice.seconds > 0 ? String(format: ", %.1f s", look.advice.seconds) : "")").font(.caption.monospaced()).foregroundStyle(Color.quiet) }
    }
}
