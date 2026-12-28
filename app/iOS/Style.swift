import HeyDarkroomCore
import SwiftUI

extension CGFloat {
    /// The one corner every box has.
    static let corner = 8.0
}

/// Big enough for a thumb while walking, and readable in the sun. Solid yellow is for the one thing to do next, and for nothing else.
struct BigButton: ButtonStyle {
    enum Kind { case main, plain, danger }
    let kind: Kind
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(!isEnabled ? Color.quiet.opacity(0.5) : kind == .main ? .black : kind == .danger ? .stop : .white)
            .background(kind == .main && isEnabled ? Color.safelight : .bench, in: .rect(cornerRadius: .corner))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(.rect)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)          // already big; more would cut the words off
    }
}
extension ButtonStyle where Self == BigButton { static func big(_ kind: BigButton.Kind) -> BigButton { BigButton(kind: kind) } }

/// One of a few choices, in a row. The chosen one has a yellow line around it, as everywhere.
struct Tile: View {
    let title: String
    var icon: String?
    /// What VoiceOver says, when the word alone is too short.
    var spoken: String?
    var isOn = false
    /// Only as wide as its word, beside something else.
    var isSmall = false
    /// Solid yellow: the one thing to do now.
    var isMain = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) { if let icon { Image(systemName: icon).foregroundStyle(isMain ? .black : isEnabled ? Color.safelight : .quiet.opacity(0.5)) }; Text(title).lineLimit(1).minimumScaleFactor(0.65) }
                .font(.subheadline.weight(.medium)).padding(.horizontal, isSmall ? 12 : 4).frame(maxWidth: isSmall ? nil : .infinity, minHeight: isSmall ? 36 : 44).fixedSize(horizontal: isSmall, vertical: false)
                .foregroundStyle(isMain ? .black : isOn ? Color.safelight : isEnabled ? .white : .quiet.opacity(0.5)).background(isMain ? Color.safelight : .bench, in: .rect(cornerRadius: .corner))
                .overlay { if isOn { RoundedRectangle(cornerRadius: .corner).strokeBorder(Color.safelight, lineWidth: 2) } }.contentShape(.rect.inset(by: isSmall ? -4 : 0))
        }
        .buttonStyle(.plain).accessibilityLabel(spoken ?? title).accessibilityAddTraits(isOn ? .isSelected : []).dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

/// One step of a few, numbered.
struct StepRow: View {
    let n: Int, title: String
    var detail: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("\(n)").font(.title3.weight(.medium)).foregroundStyle(Color.safelight).frame(minWidth: 16, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) { Text(title).font(.headline); if let detail { Text(detail).font(.subheadline).foregroundStyle(Color.quiet) } }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Alerts every screen needs: what went wrong, and what to keep on the card.
struct Troubles: ViewModifier {
    @Environment(DarkroomModel.self) private var model
    @Environment(\.openURL) private var openURL
    /// Only the screen on top may speak.
    var isOnTop = true
    func body(content: Content) -> some View {
        content.alert(model.needsPermission ? "Photos is switched off" : "Something went wrong", isPresented: .init(get: { isOnTop && model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            if model.needsPermission { Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }; Button("Not now", role: .cancel) {} } else { Button("OK") {} }
        } message: { Text(model.problem ?? "") }
    }
}
/// A few small words in the corner of a photo.
struct Badge: View {
    let words: String
    var body: some View {
        Text(words).font(.system(size: 10, weight: .semibold)).tracking(0.5).foregroundStyle(.white).padding(.horizontal, 4).padding(.vertical, 2)
            .background(.black.opacity(0.6), in: .rect(cornerRadius: 3)).padding(5).lineLimit(1).fixedSize().accessibilityHidden(true)
    }
}
/// Whose film a look is modeled on, in the colours of the box it came in. Our own lettering, not their logos.
enum Maker: String {
    case fujifilm = "Fujifilm", kodak = "Kodak", ilford = "Ilford"
    @ViewBuilder var label: some View {
        switch self {
        case .fujifilm: box("FUJIFILM", .system(size: 8.5, weight: .black).width(.expanded), .white, on: Color(red: 0, green: 0.52, blue: 0.27))
        case .kodak: box("Kodak", .system(size: 11, weight: .heavy), Color(red: 0.84, green: 0.03, blue: 0.09), on: Color(red: 1, green: 0.76, blue: 0.03))
        case .ilford: box("ILFORD", .system(size: 9.5, weight: .heavy), .black, on: .white)
        }
    }
    private func box(_ words: String, _ font: Font, _ ink: Color, on paper: Color) -> some View {
        Text(words).font(font).foregroundStyle(ink).padding(.horizontal, 5).frame(height: 16).background(paper, in: .rect(cornerRadius: 3)).padding(6).lineLimit(1).fixedSize().accessibilityHidden(true)
    }
}
extension Film {
    var maker: Maker {
        switch self {
        case .realaAce, .provia, .astia, .velvia, .classicChrome, .proNeg, .eterna, .classicNeg, .bleachBypass, .acros, .acrosRed: .fujifilm
        case .kodachrome, .ektachrome, .ektar, .triX: .kodak
        case .hp5: .ilford
        }
    }
    /// How it differs from the others in its group.
    var feel: String {
        switch self {
        case .realaAce: "True to life"
        case .provia: "Fuji's standard"
        case .astia: "Softer, kind to skin"
        case .velvia: "Strong colour"
        case .classicChrome: "Quiet colour, deep shadows"
        case .proNeg: "Gentle, for portraits"
        case .eterna: "Softest, like a movie"
        case .classicNeg: "Like an old snapshot"
        case .bleachBypass: "Almost grey, and hard"
        case .acros: "Smooth and fine"
        case .kodachrome: "Warm, rich reds"
        case .ektachrome: "Clean and cool"
        case .ektar: "Loud and sunny"
        case .acrosRed: "Dark skies"
        case .triX: "Punchy and grainy"
        case .hp5: "Soft and open"
        }
    }
}
/// The app's one ornament: a lens cap with the safelight behind it.
struct LensCap: View {
    var glowing = false
    @State private var bright = false
    var body: some View {
        ZStack {
            Circle().fill(Color.safelight).blur(radius: 34).opacity(glowing ? (bright ? 0.75 : 0.25) : 0.4)
            Circle().fill(Color(white: 0.05))
            Circle().strokeBorder(Color(white: 0.16), lineWidth: 7)
            Capsule().fill(Color.safelight).frame(height: 5).padding(.horizontal, 34)
        }
        .onAppear { if glowing { withAnimation(.easeInOut(duration: 1.1).repeatForever()) { bright = true } } }
        .accessibilityHidden(true)
    }
}
