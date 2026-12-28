import HeyDarkroomCore
import SwiftUI
import UIKit

/// A finger moving over a picture of this size, or letting go.
enum Drag { case moved(by: CGPoint, on: CGSize), ended(by: CGPoint) }

/// The picture, to look at closely. Pinch, or tap twice for 100%: one dot of the photo on each dot of the screen. It stays where you
/// put it, also when you change the film or go from JPG to RAW, so you can compare one spot. What you see first is a screen-size
/// copy; up close the real thing takes its place, and a small label says so.
struct Loupe<Cover: View>: View {
    let url: URL?
    /// Everything that decides what the picture looks like.
    let state: AnyHashable
    /// It's there, and nothing more important is going on.
    let isReady: Bool
    /// The camera's own photo, whose file says how many dots there are before they're all here. Nil for a join.
    let photo: Frame?
    @Binding var isClose: Bool
    /// Something on the picture moves with your finger, so any drag counts. Otherwise only one to the side does.
    let holdsStrip: Bool
    /// Keeps the whole picture in view: it's being shown to somebody, and you should see all of what they see.
    let isWhole: Bool
    /// Only while you're not up close. Then a drag moves the picture itself.
    let drag: (Drag) -> Void
    let tapped: () -> Void
    /// How big it was up close, and how long that took.
    let report: (String) -> Void
    /// That photo's file. It may still have to come out of Photos.
    let file: (Frame) async -> URL?
    /// The same picture at full size. Takes a moment.
    let fullSize: () async -> URL?
    /// Lies on the picture and grows with it. Only to look at: touches are for the picture.
    @ViewBuilder let cover: Cover

    private struct Detail { let state: AnyHashable, image: CGImage, long: Double; var size: Int { image.bytesPerRow * image.height }; var sharp: Double { Double(max(image.width, image.height)) } }
    @State private var image: CGImage?
    /// This one and the one before it, to go back and forth.
    @State private var details: [Detail] = []
    @State private var long: Double?
    /// How much of a join is there up close, known once it has been made.
    @State private var sharp: Double?
    @State private var isLoading = false
    @State private var isSoft = false
    @State private var scale = Scale()
    private struct Wish: Equatable { let state: AnyHashable, isClose: Bool, isReady: Bool }

    var body: some View {
        let detail = details.last { $0.state == state }
        Glass(image: detail?.image ?? image, long: detail?.long ?? long, sharp: detail?.sharp ?? sharp ?? long, scale: scale, isClose: $isClose, tapped: tapped, holdsStrip: holdsStrip, isWhole: isWhole, drag: drag, cover: cover)
            .background { if image == nil { Rectangle().fill(Color.bench).aspectRatio(1.5, contentMode: .fit) } }
            .overlay(alignment: .bottomTrailing) { if isClose { Label(scale: scale, isLoading: isLoading, isSoft: isSoft, isReal: detail != nil).padding(10) } }
            .task(id: url) { if let url, let new = await Thumbnail.image(url, 2600), !Task.isCancelled { image = new } }
            .task(id: photo) { if let photo, let file = await file(photo), let new = await Thumbnail.longSide(file), !Task.isCancelled { long = new } }
            .task(id: Wish(state: state, isClose: isClose, isReady: isReady)) {
                isSoft = false
                guard isClose else { details = []; isLoading = false; return }          // a full-size picture takes 100 MB or more
                guard isReady, !details.contains(where: { $0.state == state }) else { isLoading = false; return }
                isLoading = true
                details.removeAll { $0.size > 150_000_000 }          // no room for two of those
                try? await Task.sleep(for: .seconds(0.3))          // only passing through?
                guard !Task.isCancelled else { return }          // the next one says whether it's loading
                let began = Date.now, url = await fullSize(), new = if let url, !Task.isCancelled { await Thumbnail.closeUp(url) } else { (image: CGImage, long: Double)?.none }
                guard !Task.isCancelled else { return }
                isLoading = false; isSoft = new == nil
                guard let new else { return }
                let detail = Detail(state: state, image: new.image, long: new.long)
                details = details.suffix(1) + [detail]
                if photo == nil { long = detail.long; sharp = detail.sharp }
                report("close up, \(new.image.width) x \(new.image.height): \(String(format: "%.2f", Date.now.timeIntervalSince(began))) s")
            }
            .onDisappear { isClose = false }
    }

    /// "100%" once it's the real thing.
    private struct Label: View {
        let scale: Scale, isLoading: Bool, isSoft: Bool, isReal: Bool
        var body: some View {
            Group {
                if isLoading { ProgressView().controlSize(.small).tint(.white).accessibilityIdentifier("getting closer") }
                else if isSoft { Text("Preview only").foregroundStyle(.orange) }
                else if isReal, let percent = scale.percent { Text("\(percent)%").monospacedDigit() }
            }
            .font(.footnote.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 10).frame(minHeight: 28).background { if isLoading || isSoft || isReal { Capsule().fill(.black.opacity(0.6)) } }
            .allowsHitTesting(false).dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
    }
}

/// Kept apart, so that zooming only redraws the label.
@MainActor @Observable private final class Scale { var percent: Int? }

private struct Glass<Cover: View>: UIViewRepresentable {
    let image: CGImage?, long: Double?, sharp: Double?, scale: Scale
    @Binding var isClose: Bool
    let tapped: () -> Void, holdsStrip: Bool, isWhole: Bool, drag: (Drag) -> Void
    let cover: Cover
    private var covering: some UIContentConfiguration { UIHostingConfiguration { cover.frame(maxWidth: .infinity, maxHeight: .infinity) }.margins(.all, 0) }
    func makeUIView(context: Context) -> GlassView { GlassView(cover: covering.makeContentView()) }
    func updateUIView(_ view: GlassView, context: Context) {
        view.changed = { isClose = $0 }; view.scaled = { if scale.percent != $0 { scale.percent = $0 } }; view.tapped = tapped
        view.holdsStrip = holdsStrip; view.dragged = { by, size, isOver in drag(isOver ? .ended(by: by) : .moved(by: by, on: size)) }
        view.show(image, long, sharp); view.isWhole = isWhole
        view.cover.configuration = covering
    }
}

/// iOS's own zooming, as in Photos.
private final class GlassView: UIScrollView, UIScrollViewDelegate {
    var changed: (Bool) -> Void = { _ in }, scaled: (Int?) -> Void = { _ in }, tapped: () -> Void = {}, dragged: (CGPoint, CGSize, Bool) -> Void = { _, _, _ in }, holdsStrip = false
    var isWhole = false { didSet { if isWhole != oldValue { pinchGestureRecognizer?.isEnabled = !isWhole; if isWhole, isClose { setZoomScale(1, animated: true) } } } }
    private lazy var mover = UIPanGestureRecognizer(target: self, action: #selector(moved))
    let cover: UIView & UIContentView
    private let page = UIView(), picture = UIImageView()
    /// The long side of the real photo, in dots, and of what's here to look at. A very large join is made a little smaller to fit in memory.
    private var long: Double?, sharp: Double?
    private var shape = 1.5, room = CGSize.zero, wasClose = false
    private var isClose: Bool { zoomScale > 1.02 }
    /// How far in one dot of a picture this long is one dot of the screen.
    private func zoom(for long: Double?) -> Double? {
        guard let long, page.bounds.width > 0 else { return nil }
        return long * min(shape, 1) / (page.bounds.width * max(traitCollection.displayScale, 1))
    }
    /// Where two taps take you: as close as it's sharp.
    private var closest: Double { min(max(zoom(for: sharp) ?? 4, 2.5), maximumZoomScale) }
    private let pinchFirst = PinchFirst()

    init(cover: UIView & UIContentView) {
        self.cover = cover
        super.init(frame: .zero)
        delegate = self; minimumZoomScale = 1; maximumZoomScale = 4
        showsVerticalScrollIndicator = false; showsHorizontalScrollIndicator = false; contentInsetAdjustmentBehavior = .never; scrollsToTop = false
        isScrollEnabled = false          // until you're close there's nowhere to go, and a drag means the next photo, or the XPan strip
        picture.layer.minificationFilter = .trilinear          // fine detail shimmers without it
        picture.isAccessibilityElement = true; picture.accessibilityLabel = "Photo"; picture.accessibilityIdentifier = "picture"; picture.accessibilityValue = "Fit"
        cover.backgroundColor = .clear; cover.isUserInteractionEnabled = false
        page.addSubview(picture); page.addSubview(cover); addSubview(page)
        let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice)); twice.numberOfTapsRequired = 2; addGestureRecognizer(twice)
        let once = UITapGestureRecognizer(target: self, action: #selector(tappedOnce)); once.require(toFail: twice); addGestureRecognizer(once)
        mover.maximumNumberOfTouches = 1; mover.delegate = pinchFirst; addGestureRecognizer(mover)
        pinchFirst.mayBegin = { [unowned self] in let speed = mover.velocity(in: self); return holdsStrip || abs(speed.x) > abs(speed.y) }          // up and down may be for the page this is on
    }
    required init?(coder: NSCoder) { nil }

    /// Another version of the same photo keeps its place. A photo of another shape starts afresh.
    func show(_ image: CGImage?, _ long: Double?, _ sharp: Double?) {
        if long != self.long || sharp != self.sharp { self.long = long; self.sharp = sharp; measure() }
        guard let image, image !== picture.image?.cgImage else { return }
        picture.image = UIImage(cgImage: image)
        let new = Double(image.width) / Double(image.height)
        if abs(new / shape - 1) > 0.02 { shape = new; zoomScale = 1; lay() }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != room { lay() }
        page.center = CGPoint(x: max(contentSize.width, bounds.width) / 2, y: max(contentSize.height, bounds.height) / 2)          // smaller than the space? In the middle.
    }
    /// The space changed: a line of text came or went below, or everything but the photo did. The same spot stays in the middle, just as big.
    private func lay() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let was = isClose ? zoomScale * page.bounds.width : 0, old = contentSize
        let spot = old.width > 0 && old.height > 0 && room != .zero ? CGPoint(x: (contentOffset.x + room.width / 2) / max(old.width, room.width), y: (contentOffset.y + room.height / 2) / max(old.height, room.height)) : CGPoint(x: 0.5, y: 0.5)
        room = bounds.size
        zoomScale = 1
        let width = min(room.width, room.height * shape), size = CGSize(width: width, height: width / shape)
        page.bounds = CGRect(origin: .zero, size: size); picture.frame = page.bounds; cover.frame = page.bounds; contentSize = size
        measure()
        if was / width > 1.02 { zoomScale = min(was / width, maximumZoomScale) }
        contentOffset = CGPoint(x: min(max(spot.x * max(contentSize.width, room.width) - room.width / 2, 0), max(contentSize.width - room.width, 0)),
                                y: min(max(spot.y * max(contentSize.height, room.height) - room.height / 2, 0), max(contentSize.height - room.height, 0)))
        setNeedsLayout()
    }
    /// Twice as close as it's sharp is as far as it goes.
    private func measure() { maximumZoomScale = max(4, 2 * (zoom(for: sharp) ?? 0)); tell() }
    private func tell() {
        let percent = zoom(for: long).map { Int((zoomScale / $0 * 100).rounded()) }
        picture.accessibilityValue = isClose ? percent.map { "\($0) percent" } ?? "Close" : "Fit"
        let isClose = isClose, isNew = isClose != wasClose; wasClose = isClose
        Task { scaled(percent); if isNew { changed(isClose) } }          // not in the middle of drawing the screen
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { page }
    // One finger often lands before the other. As soon as it's a pinch, that's all it is: no page turns, and the strip goes back.
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { mover.isEnabled = false }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { isScrollEnabled = isClose; mover.isEnabled = !isClose && !isZooming; tell() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { mover.isEnabled = !isClose }
    @objc private func moved() {
        switch mover.state {
        case .began, .changed: dragged(mover.translation(in: self), page.bounds.size, false)
        case .ended: dragged(mover.translation(in: self), page.bounds.size, true)
        default: dragged(.zero, page.bounds.size, true)
        }
    }
    @objc private func tappedOnce() { tapped() }
    @objc private func tappedTwice(_ tap: UITapGestureRecognizer) {
        guard !isWhole else { return }
        guard zoomScale < closest * 0.9 else { setZoomScale(1, animated: true); return }
        let at = tap.location(in: page), size = CGSize(width: bounds.width / closest, height: bounds.height / closest)
        zoom(to: CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}

/// Lets a pinch start while one finger is already dragging.
private final class PinchFirst: NSObject, UIGestureRecognizerDelegate {
    var mayBegin: () -> Bool = { true }
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool { mayBegin() }
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { other is UIPinchGestureRecognizer }
}
