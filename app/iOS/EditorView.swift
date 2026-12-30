import HeyDarkroomCore
import SwiftUI

/// What to open: one photo you tapped, or everything your voice notes ask for.
struct Editing: Identifiable { let id = UUID(); let pictures: [Picture]; var at = 0 }

/// The one place where pictures are looked at and changed. One picture: save it from here. Several: go through them, then confirm once.
struct EditorView: View {
    @Environment(DarkroomModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var pictures: [Picture]
    @State private var page: Int
    @State private var cardWarning: String?
    @State private var leaving = false
    /// Nothing but the photo.
    @State private var isBare = false
    /// The page you want to turn to, with an edit you haven't saved.
    @State private var turningTo: Int?

    init(_ editing: Editing) { _pictures = State(initialValue: editing.pictures); _page = State(initialValue: editing.at) }
    private var isAlone: Bool { pictures.count == 1 }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.room.ignoresSafeArea()
                if page < pictures.count {
                    PicturePage(picture: pictures[page], isAlone: isAlone, isBare: $isBare, turn: turn) { decision in
                        pictures[page].decision = decision
                        if isAlone { finish() } else { withAnimation(.snappy) { page += 1 } }
                    }
                    .id(pictures[page].id)
                } else {
                    SummaryPage(pictures: pictures, revisit: { page = $0 }, save: finish)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    // "Cancel" says your edit won't stay. With nothing changed there's nothing to cancel.
                    Group { if isAlone, pictures[0].said == nil, !pictures[0].job.steps.isEmpty { Button("Cancel") { close() } } else { Button("Close", systemImage: "xmark") { if !isAlone, pictures.contains(where: { $0.decision != nil && !$0.isDone }) { leaving = true } else { close() } } } }.disabled(model.saving != nil).tint(.white)
                }
                if page < pictures.count, let frame = pictures[page].isStitch ? nil : pictures[page].kind == .best ? pictures[page].result?.frames.first : pictures[page].frames.count == 1 ? pictures[page].frames[0] : nil {
                    ToolbarItem(placement: .principal) { Facts(title: title, frame: frame).id(frame.id) }
                }
                if !isAlone {
                    ToolbarItem(placement: .topBarTrailing) { if page > 0 { Button("Back") { withAnimation(.snappy) { page -= 1 } }.disabled(model.saving != nil).tint(.white) } }
                }
            }
        }
        .modifier(Troubles())
        .confirmationDialog("You haven't saved yet", isPresented: $leaving, titleVisibility: .visible) {
            if page < pictures.count { Button("Go to the last check") { withAnimation(.snappy) { page = pictures.count } } }
            Button("Leave without saving", role: .destructive) { close() }
            Button("Keep going", role: .cancel) {}
        }
        .confirmationDialog("This edit isn't saved", isPresented: .init(get: { turningTo != nil }, set: { if !$0 { turningTo = nil } }), titleVisibility: .visible) {
            Button("Go on without it", role: .destructive) { if let turningTo { show(turningTo) } }
            Button("Keep editing", role: .cancel) {}
        }
        // Shown here, before this screen closes. Raised from the screen underneath, it could be lost.
        .alert("Don't wipe the card yet", isPresented: .init(get: { cardWarning != nil }, set: { if !$0 { cardWarning = nil } })) { Button("OK") { dismiss() } } message: { Text(cardWarning ?? "") }
    }

    private var title: String {
        page == pictures.count ? "Last check" : isAlone ? pictures[0].frames.count == 1 ? title(of: pictures[0].frames[0]) : "\(pictures[0].frames.count) photos" : "\(page + 1) of \(pictures.count)"
    }
    /// The camera's name for it, or when it was taken: Photos has no names worth reading.
    private func title(of frame: Frame) -> String { model.isLibrary ? frame.capturedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()) : frame.name }
    private func finish() {
        Task {
            await model.commit(pictures)
            cardWarning = model.takeCardWarning()
            // Told iOS not to delete? Then you're still looking at it.
            if model.problem == nil, cardWarning == nil, pictures.allSatisfy({ $0.isDone || $0.decision == nil }) { dismiss() }
        }
    }
    private func close() {
        for picture in pictures where !picture.isDone { picture.decision = nil; model.abandon(picture) }
        dismiss()
    }
    /// Swiping goes to the next photo. If you've changed this one, it asks.
    private var turn: ((Int) -> Void)? {
        guard isAlone, pictures[0].said == nil, pictures[0].frames.count == 1 else { return nil }
        return { step in
            guard model.saving == nil, !pictures[0].isDone, let i = model.photos.firstIndex(of: pictures[0].frames[0]), model.photos.indices.contains(i + step) else { return }
            if pictures[0].job.steps.isEmpty { show(i + step) } else { turningTo = i + step }
        }
    }
    private func show(_ i: Int) {
        guard model.saving == nil, model.photos.indices.contains(i) else { return }
        let next = model.photos[i]
        model.abandon(pictures[0]); pictures = [model.picture(of: [next])]; model.lastSeen = next.id
    }
}

private struct PicturePage: View {
    @Environment(DarkroomModel.self) private var model
    @Environment(\.verticalSizeClass) private var height
    let picture: Picture
    let isAlone: Bool
    @Binding var isBare: Bool
    let turn: ((Int) -> Void)?
    /// nil means later.
    let decide: (Picture.Decision?) -> Void

    @State private var comparing = false
    @State private var typing = false
    @State private var ear = Ear()
    /// Working out what you said: the words, once they're known.
    @State private var thinking: String?
    @State private var words = ""
    /// What it sees in the photo while it looks once more at what it made of it.
    @State private var glimpse: String?
    /// The line that says what was done is open: the whole conversation is there, in place of the films.
    @State private var isReading = false
    @AppStorage(Listener.debugs) private var debugs = false
    /// You tapped "Say it + photo" or "Show it": the picture goes to Gemini with this request. Never remembered for the next one.
    @State private var showing = false
    /// What you asked for last. If you were showing the photo and leave it, this stops, and nothing is sent after that.
    @State private var asking: Task<Void, Never>?
    /// Gemini is the one you picked, and it has a key.
    @State private var canShow = false
    @State private var looks: [Film: CGImage] = [:]
    @State private var importing = false
    /// The look whose films are open.
    @State private var open: Mood?
    /// The film you last used of each look.
    @State private var favourites: [Mood: Film] = [:]
    @State private var plainRaw: CGImage?
    @Namespace private var switching
    /// Zoomed in.
    @State private var isClose = false
    /// Where the crop was when you took hold of it.
    @State private var stripStart: Double?
    private struct Seen: Hashable { let job: Job, chosen: Frame?, isOriginal: Bool }

    private struct Samples: Equatable { let films: Set<Film>, areFromRaw: Bool, frame: Frame?, needsRaw: Bool }
    /// The film previews are made from the raw too, once it's here.
    private var samples: Samples {
        Samples(films: model.films, areFromRaw: picture.job.filmsStartFromRaw(picture.frames) && (model.opened == picture.id || (picture.isReady && picture.isFromRaw)),
                frame: picture.isBestOf ? picture.result?.frames.first ?? picture.frames.first : picture.frames.first, needsRaw: picture.job.start == .raw && picture.isReady && picture.rawShot == nil)
    }
    private struct Order: Equatable { let job: Job, chosen: Frame?, attempt: Int }

    var body: some View {
        // Held sideways, everything moves beside the picture so it stays as big as it can be.
        Group {
            if height == .compact {
                HStack(spacing: 20) {
                    canvas
                    if !isBare { VStack(spacing: 12) { if picture.said != nil { quote }; ScrollView { controls }.scrollIndicators(.hidden); actions }.frame(width: 330) }
                }
                .padding(.horizontal, isBare ? 0 : 8)
            } else {
                VStack(spacing: 14) {
                    if picture.said != nil, !isBare { quote }
                    ViewThatFits(in: .vertical) {
                        VStack(spacing: 14) { canvas.frame(minHeight: 220, idealHeight: 240, maxHeight: .infinity); if !isBare { controls } }
                        ScrollView { VStack(spacing: 14) { canvas.frame(height: 260); controls } }
                    }
                    if !isBare { actions }
                }
                .padding(.horizontal, isBare ? 0 : 16)
            }
        }
        .padding(.bottom, isBare ? 0 : 8)
        .toolbarVisibility(isBare ? .hidden : .automatic, for: .navigationBar).statusBarHidden(isBare)
        .onChange(of: picture.problem) { if picture.problem != nil { isBare = false } }
        .onChange(of: picture.film) { if let film = picture.film, let mood = Mood.allCases.first(where: { $0.films.contains(film) }) { favourites[mood] = film } }
        .task(id: Order(job: picture.job, chosen: picture.chosen, attempt: picture.attempt)) { await model.show(picture) }
        .task(id: samples) {
            guard let frame = samples.frame else { return }
            if samples.needsRaw { plainRaw = await model.room.rawSample(of: frame, picture.job) }
            _ = await model.room.filmSamples(of: frame, opened: samples.areFromRaw ? picture.job : nil) { film, image in await MainActor.run { if !Task.isCancelled { looks[film] = image } } }
        }
        .onChange(of: picture.job) { comparing = false }
        .onAppear { canShow = Listener.chosen == .gemini && Keychain.key(for: .gemini) != nil }
        .onDisappear { ear.drop(); if showing { asking?.cancel(); showing = false } }
        .sheet(isPresented: $importing) { FilmsView() }
        .task { await model.room.getOutlinesReady() }
        .alert("What should I do?", isPresented: $typing) {
            TextField("Darker sky, square, Acros", text: $words)
            Button("Cancel", role: .cancel) { showing = false }
            Button("Do it") { let words = words; model.room.onEvent?("you typed\(showing ? ", to go with the photo" : "")"); asking = Task { await take([words]) } }
        } message: { Text(showing ? "Gemini sees this photo." : "Tap the microphone and speak, or type.") }
    }

    // MARK: The picture

    private var canvas: some View {
        ZStack {
            if let problem = picture.problem {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                    Text("Couldn't make this one").font(.headline)
                    Text(problem).font(.subheadline).foregroundStyle(Color.quiet).multilineTextAlignment(.center)
                    if picture.canRetry { Button { picture.tryAgain() } label: { Text("Try again") }.buttonStyle(.big(.plain)) }
                    if picture.kind == .stitch { Button("Keep the \(picture.frames.count) photos separate") { picture.set([]) }.buttonStyle(.big(.plain)) }
                }
                .padding(20)
            } else if picture.isSeparate || (picture.kind == .stitch && (comparing || picture.result == nil)) {
                PhotoSet(frames: picture.frames)
            } else {
                Loupe(url: shown, state: Seen(job: picture.job, chosen: picture.chosen, isOriginal: comparing), isReady: (comparing || picture.isReady) && !(model.saving != nil && picture.shape != nil),
                      photo: picture.isStitch ? nil : picture.result?.frames.first ?? picture.frames.last, isClose: $isClose, holdsStrip: picture.strip != nil && !comparing, isWhole: showing,
                      drag: dragged, tapped: { isBare.toggle() }, report: { model.room.onTimes?($0) }, file: { await model.room.original(of: $0) }) { await model.fullSize(picture, original: comparing) } cover: {
                    if let strip = picture.strip, let shape = picture.shape, !comparing { Strip(shape: shape, position: strip, isNew: picture.position == nil) { if !showing { picture.position = $0 } } }
                    else if showing { RoundedRectangle(cornerRadius: 2).strokeBorder(Color.safelight, lineWidth: 2).accessibilityHidden(true) }          // a crop has a line around it already
                }
            }
            if (thinking != nil && glimpse == nil) || (picture.isWorking && glimpse == nil && picture.problem == nil && !picture.isReady) {
                HStack(spacing: 10) { ProgressView().tint(.white); Text(thinking ?? (model.rawsComing > 0 ? "Getting the RAW" : picture.isStitch ? "Joining the photos" : picture.isBestOf ? "Finding the best one" : "Developing")).font(.subheadline.weight(.semibold)).lineLimit(3) }
                    .padding(.horizontal, 18).padding(.vertical, 12).background(.black.opacity(0.75), in: .rect(cornerRadius: .corner)).accessibilityIdentifier("working")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
        .overlay(alignment: .top) {
            if showing {
                HStack(spacing: 7) { Image(systemName: "eye").foregroundStyle(Color.safelight); Text(glimpse.map { $0.isEmpty ? "Checking its work" : $0 } ?? "Gemini sees this").lineLimit(2).contentTransition(.opacity); if glimpse != nil { ProgressView().controlSize(.small).tint(.white) } }.font(.subheadline.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 8).background(.black.opacity(0.75), in: .rect(cornerRadius: .corner))
                    .accessibilityElement(children: .combine)
                    .padding(.top, 10).transition(.opacity).accessibilityIdentifier("shown")
            }
        }
        .animation(.easeOut(duration: 0.2), value: showing).animation(.easeOut(duration: 0.2), value: glimpse)
        .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { if picture.problem != nil { swiped(CGPoint(x: $0.translation.width, y: $0.translation.height)) } })
    }
    private func dragged(_ drag: Drag) {
        switch drag {
        case .moved(let by, let size):
            guard model.saving == nil, !showing, let strip = picture.strip, let shape = picture.shape, !comparing else { return }
            let start = stripStart ?? strip; stripStart = start
            picture.position = Strip.moved(shape, from: start, by: by, in: size)
        case .ended(let by): if let start = stripStart { if by == .zero { picture.position = start }; stripStart = nil } else { swiped(by) }
        }
    }
    private func swiped(_ by: CGPoint) { if abs(by.x) > 70, abs(by.x) > 2 * abs(by.y) { turn?(by.x < 0 ? 1 : -1) } }
    /// What it's made from, when that isn't yours to choose.
    private var source: (text: String, isTrouble: Bool)? {
        guard picture.isReady, picture.problem == nil else { return nil }
        let isFilm = picture.film != nil && !comparing, frames = picture.isBestOf ? picture.result?.frames ?? [] : picture.frames
        return Versions.source(frames, film: isFilm, wantsRaw: isFilm && picture.job.startsFromRaw(frames), fromRaw: picture.result?.isFromRaw == true)
    }
    /// JPG or RAW: the one you're looking at, and the one your edits go on.
    private var start: some View {
        let names = Set(picture.frames.map(\.pictureName)), isRaw = picture.isFromRaw
        return HStack(spacing: 0) {
            ForEach([Job.Start.picture, .raw], id: \.self) { one in
                let isOn = isRaw == (one == .raw), name = one == .raw ? "RAW" : names.count == 1 ? names.first! : "JPG"
                Button { picture.start(from: one) } label: {
                    Text(name).font(.footnote.weight(.semibold)).padding(.horizontal, 10).frame(minWidth: 60, minHeight: 44).foregroundStyle(isOn ? Color.safelight : .white)
                        .background { if isOn { RoundedRectangle(cornerRadius: .corner).strokeBorder(Color.safelight, lineWidth: 2).matchedGeometryEffect(id: "start", in: switching) } }.contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel(name).accessibilityHint("Work from this one").accessibilityAddTraits(isOn ? .isSelected : []).accessibilityIdentifier(one == .raw ? "from-raw" : "from-picture")
            }
        }
        .background(Color.bench, in: .rect(cornerRadius: .corner)).animation(.snappy(duration: 0.25), value: isRaw)
        .opacity(comparing ? 0.4 : 1).disabled(comparing)          // the original is the camera's own; what your edit goes on hasn't changed
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
    /// "XPan · Velvia": what you did in white, and anything worth saying about where it comes from after it.
    private var caption: some View {
        let name = picture.frames.first?.pictureName, did = comparing ? picture.canChoose && name != "Edited" ? "Original \(name ?? "")" : "Original" : picture.canChoose && picture.job.steps.isEmpty ? "" : picture.inWords, source = source
        let words = [did.isEmpty ? nil : did, source?.text].compactMap(\.self).joined(separator: " · ")
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(Text(did))\(Text(did.isEmpty || source == nil ? "" : " · ").foregroundStyle(Color.quiet))\(Text(source?.text ?? (did.isEmpty ? "As shot" : " ")).foregroundStyle(source?.isTrouble == true ? .orange : Color.quiet))")
                .font(.subheadline.weight(.medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(words.isEmpty ? "As shot" : words).accessibilityIdentifier("summary")
            if canRead {
                Image(systemName: "chevron.down").imageScale(.small).font(.caption.weight(.medium)).foregroundStyle(Color.quiet).rotationEffect(.degrees(isReading ? 180 : 0))
                    .accessibilityLabel("Conversation").accessibilityValue(isReading ? "Open" : "Closed").accessibilityAddTraits(.isButton).accessibilityRemoveTraits(.isImage)
            }
        }
        .frame(minHeight: 44, alignment: .leading).contentShape(.rect).onTapGesture { if canRead { withAnimation(.snappy(duration: 0.3)) { isReading.toggle() } } }
    }
    private var canRead: Bool { !picture.memory.turns.isEmpty }
    /// It's the last thing in the open conversation already.
    private func isToRead(_ reply: Reply) -> Bool { isReading && picture.memory.turns.last.map { [$0.trouble, $0.answer].contains(reply.text) } == true }
    private var shown: URL? {
        let camera = (picture.result?.frames.first ?? picture.frames.last)?.finished
        guard !picture.isPlain, !comparing, let result = picture.result else { return camera }
        return picture.strip != nil ? result.full : result.after
    }

    // MARK: What to do with it

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) { caption; Spacer(minLength: 0); back.allowsHitTesting(!showing) }.frame(minHeight: 36)
                if picture.isReady, !picture.isPlain, !comparing { ForEach((picture.result?.warnings ?? []).filter { $0 != picture.result?.inexact && picture.result?.missed.contains($0) != true }, id: \.self) { trouble($0) } }
            }
            if let reply = picture.reply, !ear.isListening, thinking == nil, !isToRead(reply) || (reply.needsPhoto && canShow) { answer(reply) }
            if isReading, canRead { ConversationView(turns: picture.memory.turns, isDetailed: debugs).frame(height: height == .compact ? 200 : 290).transition(.opacity) } else {
            if let result = picture.result, result.choices.count > 1, picture.isBestOf { rivals(result).allowsHitTesting(!showing) }          // while Gemini sees it, it stays as it is
            HStack(spacing: 8) { shapes; if picture.canChoose { start.padding(.leading, 10) } }.allowsHitTesting(!showing)          // JPG or RAW is another choice, so it sits a little apart
            if !picture.isSeparate { filmRow.allowsHitTesting(!showing) }
            }
            talk
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .allowsHitTesting(model.saving == nil)          // what you saw when you tapped Save is what's saved
    }
    private func trouble(_ words: String) -> some View { Text(words).font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }

    /// What your voice note said.
    private var quote: some View { Text("“\(picture.said ?? "")”").font(.subheadline.weight(.medium)).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("said") }
    /// The two ways back from what you did, beside it.
    @ViewBuilder private var back: some View {
        if picture.canUndo { Tile(title: "Undo", isSmall: true) { picture.undo(); model.room.onEvent?("you tapped Undo, now \(picture.job.log)") } }
        if !picture.job.steps.isEmpty, picture.problem == nil { Tile(title: "Original", spoken: comparing ? "Show edit" : "Show original", isOn: comparing, isSmall: true) { comparing.toggle() } }
    }
    /// Say what you want. With Gemini there are two buttons: one sends only your words, the other the photo too. You choose each time you press.
    private var talk: some View {
        HStack(spacing: 8) {
            if glimpse != nil {
                // What's there is good enough: it stays, and nothing more is sent.
                Tile(title: "Good as it is", icon: "checkmark", spoken: "Stop, keep it as it is", isMain: true) { asking?.cancel(); model.room.onEvent?("you stopped it") }.accessibilityIdentifier("enough")
            } else if ear.isListening {
                Tile(title: "Say what to do", icon: "waveform", spoken: "Done talking", isMain: true) { ear.stop() }.symbolEffect(.variableColor.iterative)
                Tile(title: "Type") { ear.drop(); type() }.frame(width: 90)
            } else {
                Tile(title: "Say it", icon: "mic") { listen() }.accessibilityIdentifier("say")
                if canShow, !picture.isSeparate { Tile(title: "Say it + photo", icon: "eye", spoken: "Say it, and show Gemini the photo") { listen(showing: true) }.disabled(!picture.isReady || picture.problem != nil).accessibilityIdentifier("show") }
            }
        }
    }
    /// What you said and why it isn't done. If that takes seeing the photo, one tap shows it, with the same words.
    private func answer(_ reply: Reply) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                if let said = picture.request?.said.last(where: { !$0.isEmpty }) { Text("“\(said)”").font(.footnote).foregroundStyle(Color.quiet).lineLimit(2) }
                Text(reply.text).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine).accessibilityIdentifier("problem")
            if reply.needsPhoto, canShow, !picture.isSeparate {
                Button { showIt() } label: { Label("Show it", systemImage: "eye").font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 44).foregroundStyle(Color.safelight).background(Color.room, in: .rect(cornerRadius: .corner)).contentShape(.rect) }
                    .buttonStyle(.plain).accessibilityHint("Gemini gets the photo and what you just said").accessibilityIdentifier("show it")
            }
        }
        .padding(.leading, 14).padding(.trailing, reply.needsPhoto && canShow ? 8 : 14).padding(.vertical, 8).background(Color.bench, in: .rect(cornerRadius: .corner))
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func type() { words = ""; typing = true }
    private func listen(showing show: Bool = false) {
        guard !ear.isListening, thinking == nil else { return }
        showing = show; if show { comparing = false }          // what you see is what it sees
        #if DEBUG
        if let words = UserDefaults.standard.string(forKey: "hear") { asking = Task { if await ear.pretend() { await heard([words]) } else if !typing { showing = false } }; return }
        #endif
        guard Ear.canListen else { return type() }
        asking = Task {
            do {
                guard let clip = try await ear.listen() else { if !typing { showing = false }; return }          // you left, or you'd rather type
                thinking = "Thinking"; defer { thinking = nil }
                let said: [String]
                do { defer { Ear.forget(clip) }; said = try await AppleTranscriber.forEdits.transcribe(clip) }          // in words, so the recording goes
                await heard(said)
            } catch { guard !Task.isCancelled else { return }; type(); picture.request = nil; picture.reply = .init(text: error.localizedDescription) }          // you can still type it
        }
    }
    private func heard(_ said: [String]) async {
        guard !Task.isCancelled else { return }
        let isNothing = said.allSatisfy(\.isEmpty); model.room.onEvent?("you tapped \(showing ? "Say it + photo" : "Say it"), \(ear.account)\(isNothing ? ", no words in it" : "")")
        guard isNothing else { return await take(said) }
        showing = false; if picture.reply?.needsPhoto == true { return }          // what it needs is still there to tap
        picture.request = nil; picture.reply = .init(text: ear.spoke ? "I didn't catch that." : "I didn't hear anything.")
    }
    /// Shows the words while it works, so you can tell a mishearing from a misunderstanding.
    private func take(_ said: [String], again: Picture.Request? = nil) async {
        defer { thinking = nil; showing = false; glimpse = nil }
        guard !Task.isCancelled, let words = said.last(where: { !$0.isEmpty }) else { return }
        thinking = "“\(words)”"; await model.tell(picture, said, showing: showing, again: again) { glimpse = $0 }
    }
    /// The same words again, now with the photo, exactly as it's on screen. Tapping this is what allows it.
    private func showIt() {
        guard let request = picture.request, !ear.isListening, thinking == nil else { return }
        showing = true; comparing = false; model.room.onEvent?("you tapped Show it")
        asking = Task { await take(request.said, again: request) }
    }

    @ViewBuilder private var shapes: some View {
        if picture.kind == .stitch, !picture.isBestOf {
            Tile(title: "Separate", isOn: picture.isSeparate) { picture.set([]) }
            Tile(title: "Joined", isOn: picture.isStitch && picture.shape == nil) { join(nil) }
            Tile(title: "XPan", spoken: "Joined, wide", isOn: picture.isStitch && picture.shape == .xpan) { join(.xpan) }
        } else {
            Tile(title: "Full", spoken: "Full photo", isOn: picture.shape == nil) { picture.shape = nil }
            Tile(title: "XPan", spoken: "Wide (XPan)", isOn: picture.shape == .xpan) { picture.shape = .xpan }
        }
        // A shape you asked for in words.
        if let shape = picture.shape, shape != .xpan { Tile(title: shape.title, isOn: true) {} }
    }
    private func join(_ shape: Crop?) {
        if picture.isSeparate { picture.set(shape == .xpan ? [.stitch, .xpan] : [.stitch]) } else { picture.shape = shape }
    }

    @ViewBuilder private var filmRow: some View {
        if model.films.isEmpty {
            Button { importing = true } label: { Label("Add Fuji film looks", systemImage: "film") }.buttonStyle(.big(.plain))
        } else {
            HStack(alignment: .top, spacing: 7) {
                Button { picture.film = nil } label: { look("As shot", on: picture.film == nil) { asShot } }
                    .buttonStyle(.plain).accessibilityLabel("As shot").accessibilityAddTraits(picture.film == nil ? .isSelected : [])
                ForEach(Mood.allCases.filter { !$0.films.filter(model.films.contains).isEmpty }, id: \.self, content: tile)
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge).fixedSize(horizontal: false, vertical: true)          // when space is short, the picture gives way, not the names
        }
    }
    /// What you get without a film, from the JPG or the RAW, whichever you chose.
    @ViewBuilder private var asShot: some View {
        if picture.job.start == .raw, picture.rawShot == nil, let plainRaw { Image(decorative: plainRaw, scale: 1).resizable().aspectRatio(contentMode: .fill) }
        else { Thumbnail(url: picture.job.start == .raw ? picture.rawShot ?? samples.frame?.finished : samples.frame?.finished, size: 180) }
    }
    /// One tap for the look. Tap it again for the other films like it.
    @ViewBuilder private func tile(_ mood: Mood) -> some View {
        let films = mood.films.filter(model.films.contains), film = picture.film.flatMap { films.contains($0) ? $0 : nil }, shown = film ?? favourites[mood] ?? films[0], hasMore = film != nil && films.count > 1
        Button { if hasMore { open = mood } else { picture.film = shown } } label: { look(mood.title, on: film != nil, more: hasMore) { sample(shown) } }
            .buttonStyle(.plain).accessibilityLabel(mood.title).accessibilityValue(film?.title ?? "").accessibilityHint(hasMore ? "Similar films" : shown.feel)
            .accessibilityAddTraits(film != nil ? .isSelected : [])
            .popover(isPresented: .init(get: { open == mood }, set: { if !$0, open == mood { open = nil } }), arrowEdge: height == .compact ? nil : .bottom) { twins(films).presentationCompactAdaptation(.popover).presentationBackground(Color.bench) }
    }
    /// This photo in each of them, side by side.
    private func twins(_ films: [Film]) -> some View {
        let across = films.count == 3 ? 3 : 2, width = across == 3 ? 100.0 : 140.0
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: 10), count: across), spacing: 12) {
            ForEach(films, id: \.self) { film in
                let isOn = picture.film == film
                Button { picture.film = film; open = nil } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Color.room.frame(width: width, height: width * 0.75).overlay { sample(film).allowsHitTesting(false) }.overlay(alignment: .bottomTrailing) { film.maker.label }.clipShape(.rect(cornerRadius: .corner))
                            .overlay { if isOn { RoundedRectangle(cornerRadius: .corner).strokeBorder(Color.safelight, lineWidth: 2) } }
                        Text(film.title).font(.footnote.weight(.medium)).foregroundStyle(isOn ? Color.safelight : .white).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel(film.title).accessibilityValue(film.maker.rawValue).accessibilityHint(film.feel).accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(16).fixedSize().dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
    @ViewBuilder private func sample(_ film: Film) -> some View { if let image = looks[film] { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill) } else { Color.bench } }
    /// Shows this very photo in that look, so you don't need to know the names.
    private func look(_ title: String, on: Bool, more: Bool = false, @ViewBuilder image: () -> some View) -> some View {
        let image = image()
        return VStack(spacing: 5) {
            Color.bench.frame(height: 58).overlay { image.allowsHitTesting(false) }          // a wide preview is cut off at the tile's edge, but would still take its neighbour's taps
               .clipShape(.rect(cornerRadius: .corner))
                .overlay { if on { RoundedRectangle(cornerRadius: .corner).strokeBorder(Color.safelight, lineWidth: 2) } }
                .overlay(alignment: .bottomTrailing) { if more { Image(systemName: "chevron.up").font(.system(size: 10, weight: .heavy)).foregroundStyle(.black).frame(width: 18, height: 18).background(Color.safelight, in: .circle).padding(5) } }
            Text(title).font(.caption.weight(.medium)).foregroundStyle(on ? Color.safelight : .white).lineLimit(1).minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity).contentShape(.rect)
    }

    /// The other good ones. Tap to use one instead.
    private func rivals(_ result: Developed) -> some View {
        HStack(spacing: 10) {
            ForEach(result.choices) { frame in
                let mine = result.frames.contains(frame)
                Button { picture.choose(frame) } label: {
                    Thumbnail(url: frame.finished, size: 240).frame(width: 90, height: 62).clipShape(.rect(cornerRadius: .corner))
                        .overlay { RoundedRectangle(cornerRadius: .corner).strokeBorder(mine ? Color.safelight : .clear, lineWidth: 2) }
                }
                .buttonStyle(.plain).allowsHitTesting(!mine).accessibilityLabel(frame.name).accessibilityAddTraits(mine ? .isSelected : [])
            }
        }
    }

    // MARK: Done

    private var actions: some View { HStack(spacing: 8) { buttons }.disabled(model.saving != nil || ear.isListening || thinking != nil) }          // first what you're asking for
    @ViewBuilder private var buttons: some View {
            // A stitch you made by hand is only an idea, not photos to throw away. Close it instead.
            if picture.frames.count == 1 || picture.said != nil {
                Button { decide(.delete) } label: { Text(picture.frames.count == 1 ? "Delete" : "Delete \(picture.frames.count)") }.buttonStyle(.big(.danger)).frame(width: 104)
            }
            if !isAlone { Button(model.isLibrary ? "Skip" : "Later") { decide(nil) }.buttonStyle(.big(.plain)).frame(width: 76) }
            Button { decide(.keep) } label: {
                if model.saving != nil { ProgressView().tint(.black) } else { Text(!isAlone ? "Keep" : model.isInPhotos(picture) ? "Already in Photos" : "Save to Photos") }
            }
            .buttonStyle(.big(.main)).disabled(picture.problem != nil || !picture.isReady || model.isInPhotos(picture))
    }
}

/// The title, and under it how the photo was taken, small like the print on the edge of a film. Tap for the rest.
private struct Facts: View {
    @Environment(DarkroomModel.self) private var model
    let title: String
    let frame: Frame
    @State private var facts: PhotoFacts?
    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: {
            VStack(spacing: 1) {
                Text(title).font(.headline)
                HStack(spacing: 4) { line.monospacedDigit(); if facts?.line != nil { Image(systemName: "chevron.down").imageScale(.small) } }.font(.caption.weight(.medium)).foregroundStyle(Color.quiet)
            }
            .lineLimit(1).minimumScaleFactor(0.8).frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain).dynamicTypeSize(...DynamicTypeSize.xLarge).disabled(facts?.line == nil)
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(facts?.line ?? "").accessibilityHint("How it was taken").accessibilityAddTraits(.isButton).accessibilityIdentifier("facts")
        .popover(isPresented: $isOpen) { if let facts { card(facts).presentationCompactAdaptation(.popover).presentationBackground(Color.bench) } }
        .task { facts = await model.room.facts(of: frame) }
    }

    /// A shutter speed too slow for the lens stands out.
    private var line: Text {
        guard let facts, let line = facts.line else { return Text(" ") }
        guard facts.warning != nil, let shutter = facts.shutter, let at = line.range(of: shutter) else { return Text(line) }
        return Text("\(Text(line[..<at.lowerBound]))\(Text(shutter).foregroundStyle(.orange))\(Text(line[at.upperBound...]))")
    }
    private func card(_ facts: PhotoFacts) -> some View {
        let settings = [("Lens", facts.lens), ("Aperture", facts.aperture), ("Shutter", facts.shutter), ("ISO", facts.iso)].compactMap { name, value in value.map { (name, $0) } }
        let when = frame.capturedAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute())
        return VStack(alignment: .leading, spacing: 16) {
            if !settings.isEmpty {
                HStack(spacing: 20) {
                    ForEach(settings, id: \.0) { name, value in
                        VStack(alignment: .leading, spacing: 3) { Text(value).font(.title3.weight(.medium)).monospacedDigit(); Text(name).font(.caption).foregroundStyle(Color.quiet) }
                            .accessibilityElement(children: .combine)
                    }
                }
            }
            if let warning = facts.warning { Text(warning).font(.subheadline).foregroundStyle(.orange) }
            VStack(alignment: .leading, spacing: 5) {
                if let camera = facts.camera { Text(camera).foregroundStyle(.white) }
                if let glass = facts.glass { Text(glass).foregroundStyle(.white) }
                if let how = facts.how { Text(how) }
                Text(when)
                Text([facts.file, facts.hasPlace.map { $0 ? "Has a location" : "No location" }].compactMap(\.self).joined(separator: " · "))
            }
            .font(.subheadline).foregroundStyle(Color.quiet)
        }
        .lineLimit(1).padding(20).fixedSize().dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// Several photos at a glance.
private struct PhotoSet: View {
    let frames: [Frame]
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: frames.count > 4 ? 3 : 2), spacing: 4) {
            ForEach(frames) { frame in Color.bench.aspectRatio(1.5, contentMode: .fit).overlay { Thumbnail(url: frame.finished, size: 600) }.clipShape(.rect(cornerRadius: .corner)) }
        }
    }
}

/// The part a crop keeps: everything outside it is dimmed.
private struct Strip: View {
    let shape: Crop
    let position: Double
    /// Not moved yet, so arrows show that it can be.
    let isNew: Bool
    let move: (Double) -> Void

    /// Where it is on a picture of this size, how far it can go, and which way.
    private static func place(_ shape: Crop, _ position: Double, in size: CGSize) -> (box: CGRect, slack: Double, isSideways: Bool) {
        let r = shape.rect(in: CGSize(width: size.width * 10, height: size.height * 10), position: position), box = CGRect(x: r.minX / 10, y: r.minY / 10, width: r.width / 10, height: r.height / 10)
        let isSideways = box.height >= size.height - 1
        return (box, isSideways ? size.width - box.width : size.height - box.height, isSideways)
    }
    static func moved(_ shape: Crop, from position: Double, by: CGPoint, in size: CGSize) -> Double {
        let (_, slack, isSideways) = place(shape, position, in: size)
        return slack > 1 ? min(max(position + (isSideways ? by.x : by.y) / slack, 0), 1) : position
    }
    var body: some View {
        GeometryReader { geo in
            let (box, slack, isSideways) = Self.place(shape, position, in: geo.size)
            Path { $0.addRect(CGRect(origin: .zero, size: geo.size)); $0.addRect(box) }.fill(.black.opacity(0.68), style: FillStyle(eoFill: true))
            Path { $0.addRect(box) }.stroke(Color.safelight, lineWidth: 1.5)
            if isNew, slack > 1 { Image(systemName: isSideways ? "arrow.left.and.right" : "arrow.up.and.down").font(.subheadline.weight(.semibold)).frame(width: 36, height: 36).background(.black.opacity(0.55), in: .circle).position(x: box.midX, y: box.midY) }
        }
        .accessibilityElement().accessibilityLabel(shape == .xpan ? "Panorama strip" : "Crop").accessibilityValue("\(Int(position * 100)) percent")
        .accessibilityAdjustableAction { move(min(max(position + ($0 == .increment ? 0.05 : -0.05), 0), 1)) }
    }
}

/// Says exactly what will happen, and does it when you agree.
private struct SummaryPage: View {
    @Environment(DarkroomModel.self) private var model
    let pictures: [Picture]
    let revisit: (Int) -> Void
    let save: () -> Void

    private var allDone: Bool { pictures.allSatisfy { $0.isDone || $0.decision == nil } && pictures.contains(where: \.isDone) }
    private var kept: Int { pictures.filter { $0.decision == .keep && (!$0.isDone || allDone) }.reduce(0) { $0 + ($1.isSeparate ? $1.frames.count : 1) } }
    private var deleted: Int { pictures.filter { $0.decision == .delete && (!$0.isDone || allDone) }.reduce(0) { $0 + $1.frames.count } }
    private var later: Int { pictures.filter { $0.decision == nil }.count }

    var body: some View {
        VStack(spacing: 14) {
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(Array(pictures.enumerated()), id: \.element.id) { i, picture in Button { revisit(i) } label: { row(picture) }.buttonStyle(.plain).allowsHitTesting(!picture.isDone) }
                    Text("Tap to change.\(deleted == 0 ? "" : model.isLibrary ? " Deleted photos go to Recently Deleted." : " Deleted photos stay on the camera.")").font(.footnote).foregroundStyle(Color.quiet).padding(.top, 6)
                }
                .padding(.horizontal, 16)
            }
            .disabled(model.saving != nil)
            VStack(spacing: 10) {
                if later > 0 { Text(model.isLibrary ? "\(later) won't be saved" : "\(later) \(later == 1 ? "stays" : "stay") for later").font(.subheadline).foregroundStyle(Color.quiet) }
                Button(action: save) {
                    if let saving = model.saving { HStack(spacing: 10) { ProgressView().tint(.black); Text("Saving \(saving.done + 1) of \(saving.of)") } }
                    else { Text(kept > 0 && deleted > 0 ? "Save \(kept), delete \(deleted)" : kept > 0 ? "Save \(kept) to Photos" : deleted > 0 ? "Delete \(deleted) \(deleted == 1 ? "photo" : "photos")" : "Nothing to save") }
                }
                .buttonStyle(.big(kept > 0 ? .main : .danger)).disabled(kept + deleted == 0 || model.saving != nil || allDone)
            }
            .padding(.horizontal, 16).padding(.bottom, 8)
        }
    }

    private func row(_ picture: Picture) -> some View {
        HStack(spacing: 14) {
            Group {
                if let strip = picture.strip, let shape = picture.shape, let result = picture.result, picture.decision == .keep { Thumbnail(url: result.full, size: 900, fill: false, crop: (shape, strip)) }
                else { Thumbnail(url: picture.decision == .keep && !picture.isPlain ? picture.result?.after ?? picture.frames.last?.finished : picture.frames.last?.finished, size: 400, fill: false) }
            }
            .frame(width: 130, height: 84).opacity(picture.decision == .delete ? 0.45 : 1)
            VStack(alignment: .leading, spacing: 5) {
                switch picture.decision {
                case .keep where picture.isDone: Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.white)
                case .delete where picture.isDone: Label("Deleted", systemImage: "trash.fill").foregroundStyle(Color.quiet)
                case .keep: Label("Keep", systemImage: "checkmark.circle.fill").foregroundStyle(.white)
                case .delete: Label("Delete", systemImage: "trash.fill").foregroundStyle(Color.stop)
                case nil: Label(model.isLibrary ? "Not saved" : "Later", systemImage: model.isLibrary ? "minus.circle" : "clock").foregroundStyle(.white)
                }
                Text(picture.inWords.isEmpty ? "As shot" : picture.inWords).font(.subheadline.weight(.regular)).foregroundStyle(.white).multilineTextAlignment(.leading)
            }
            .font(.headline)
            Spacer(minLength: 0)
        }
        .padding(10).background(Color.bench, in: .rect(cornerRadius: .corner)).contentShape(.rect)
    }
}
