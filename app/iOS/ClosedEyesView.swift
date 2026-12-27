import HeyDarkroomCore
import SwiftUI

/// Every photo where someone blinked, already ticked. One tap clears them out.
struct ClosedEyesView: View {
    @Environment(DarkroomModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var spared: Set<String> = []
    @State private var frames: [Frame] = []
    @State private var enlarged: Frame?

    private var doomed: [Frame] { frames.filter { !spared.contains($0.id) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                Text("Tap to keep, hold to enlarge. About one blink in three is missed.").multilineTextAlignment(.center).padding(.horizontal, 20).font(.footnote).foregroundStyle(Color.quiet).padding(.top, 6)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 4)], spacing: 4) { ForEach(frames) { cell($0) } }
            }
            .background(Color.room)
            .navigationTitle("Closed eyes").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() }.tint(.white) } }
            .safeAreaInset(edge: .bottom) {
                Button { Task { await model.delete(doomed, sparing: frames.filter { spared.contains($0.id) }); dismiss() } } label: {
                    Text(doomed.isEmpty ? "Keep them all" : "Delete ^[\(doomed.count) photo](inflect: true)")
                }
                .buttonStyle(.big(doomed.isEmpty ? .main : .danger)).padding(16).background(Color.room)
            }
        }
        .onAppear { if frames.isEmpty { frames = model.blinks } }
        .sheet(item: $enlarged) { frame in Thumbnail(url: frame.finished, size: 2400, fill: false).presentationBackground(Color.room) }
    }

    private func cell(_ frame: Frame) -> some View {
        let going = !spared.contains(frame.id)
        let face = model.eyes[frame.id]?.faces.first { $0.state == .closed }
        return Color.bench.aspectRatio(1, contentMode: .fit)
            .overlay { Thumbnail(url: frame.finished, size: 3000, focus: face?.box) }.clipped()
            .overlay(alignment: .topTrailing) {
                Image(systemName: going ? "trash.circle.fill" : "checkmark.circle.fill").font(.title2)
                    .symbolRenderingMode(.palette).foregroundStyle(.white, going ? Color.red : .green).padding(8)
            }
            .contentShape(.rect)
            .onTapGesture { if going { spared.insert(frame.id) } else { spared.remove(frame.id) } }
            .onLongPressGesture { enlarged = frame }
            .accessibilityElement().accessibilityLabel(frame.name).accessibilityValue(going ? "Will be deleted" : "Kept").accessibilityAddTraits(.isButton)
    }
}
