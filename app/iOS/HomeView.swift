import AVFoundation
import HeyDarkroomCore
import SwiftUI

/// Your photos. Voice notes on top, everything else one tap away.
struct HomeView: View {
    @Environment(DarkroomModel.self) private var model
    @State private var choosing = false
    @State private var editing: Editing?
    @State private var judging = false
    @State private var films = false
    @State private var settings = false
    @State private var explaining = false
    @State private var isSelecting = false
    @State private var picked: Set<String> = []
    @State private var cardWarning: String?

    private var chosen: [Frame] { model.photos.filter { picked.contains($0.id) } }
    private var isCovered: Bool { editing != nil || judging || films || settings || choosing || explaining }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.room.ignoresSafeArea()
                switch model.phase {
                case .empty: welcome
                case .working(let what): working(what)
                case .ready: album
                }
            }
            .navigationTitle(model.phase != .ready ? "" : !isSelecting ? "HeyDarkroom" : picked.isEmpty ? "Tap photos" : "\(picked.count) selected")
            .navigationBarTitleDisplayMode(isSelecting ? .inline : .automatic)
            .toolbar { if model.phase == .ready { toolbar } }
        }
        .fullScreenCover(item: $editing, onDismiss: { model.tidy() }) { EditorView($0) }
        .fullScreenCover(isPresented: $judging) { ClosedEyesView() }
        .sheet(isPresented: $films) { FilmsView() }
        .sheet(isPresented: $settings, onDismiss: { model.askBackup() }) { SettingsView() }
        .sheet(isPresented: $explaining) { HowView() }
        #if DEBUG
        .onChange(of: model.phase) { showForScreenshot() }
        #endif
        .sheet(isPresented: $choosing) { ConnectView { url in stopSelecting(); Task { await model.open(url) } } }
        .modifier(Troubles(isOnTop: !isCovered))
        .alert("Don't wipe the card yet", isPresented: .init(get: { cardWarning != nil }, set: { if !$0 { cardWarning = nil } })) { Button("OK") {} } message: { Text(cardWarning ?? "") }
    }

    #if DEBUG
    /// `-show photo|review|summary|select|stitch|films|eyes`, with `-edit "XPan, Acros"`, opens a screen for screenshots.
    private func showForScreenshot() {
        guard model.phase == .ready, let screen = UserDefaults.standard.string(forKey: "show") else { return }
        switch screen {
        case "photo", "stitch":
            guard let last = model.photos.first else { return }
            let picture = screen == "photo" ? model.picture(of: [last]) : model.picture(of: Array(model.photos.suffix(4)), [.stitch])
            if let words = UserDefaults.standard.string(forKey: "edit") { Task { _ = await model.tell(picture, [words]) } }
            editing = Editing(pictures: [picture])
        case "review": editing = Editing(pictures: model.asked)
        case "summary":
            for (i, picture) in model.asked.enumerated() { picture.decision = [.keep, .delete, nil][i % 3] }
            editing = Editing(pictures: model.asked, at: model.asked.count)
        case "select": isSelecting = true; picked = Set(model.photos.prefix(3).map(\.id))
        case "films": films = true
        case "settings": settings = true
        case "how": explaining = true
        case "eyes": model.checkEyes(); Task { while model.eyesLeft > 0 { try? await Task.sleep(for: .seconds(1)) }; judging = !model.blinks.isEmpty }
        default: break
        }
    }
    #endif

    // MARK: Bars

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .topBarLeading) { Button("Cancel") { stopSelecting() }.tint(.white) }
            if !model.isLibrary { ToolbarItem(placement: .topBarTrailing) {          // nobody wants all of Photos at once
                let new = Set(model.untouched.map(\.id))
                Button(picked == new ? "Select none" : new.count == model.photos.count ? "Select all" : "All unsaved") { picked = picked == new ? [] : new }.disabled(new.isEmpty).tint(.white)
            } }
        } else {
            if model.isSample || model.isLibrary { ToolbarItem(placement: .topBarTrailing) { Button("Connect my camera", systemImage: "camera") { choosing = true }.tint(.white) } }
            ToolbarItem(placement: .topBarTrailing) { Button("Select") { isSelecting = true }.disabled(model.photos.isEmpty).tint(.white) }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    if !model.isSample, !model.isLibrary { Button("Choose another card", systemImage: "camera") { choosing = true } }
                    if !model.isLibrary { Button("My photos", systemImage: "photo.on.rectangle") { showLibrary() } }
                    Button("How it works", systemImage: "questionmark.circle") { explaining = true }
                    Button("Film looks", systemImage: "film") { films = true }
                    Button("Settings", systemImage: "gearshape") { settings = true }
                    Button(model.isSample ? "Start the samples over" : "Look for new photos", systemImage: "arrow.clockwise") { Task { await model.reload() } }
                    if !model.isSample, DarkroomModel.samples != nil { Button("Play with sample pictures", systemImage: "photo.on.rectangle") { Task { await model.openSamples() } } }
                }
                .tint(.white)
            }
        }
    }
    private func stopSelecting() { isSelecting = false; picked = [] }
    private func showLibrary() { stopSelecting(); Task { await model.openLibrary(byHand: true) } }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            // Down here you see it wherever you've scrolled to, and Undo is under your thumb.
            if let news = model.news, model.saving == nil {
                Notice(icon: news.saved ? "checkmark.circle.fill" : "trash", color: news.saved ? .green : .white, text: news.text) {
                    if news.canUndo { Button("Undo") { Task { await model.undo() } } } else if news.saved { Link("Open Photos", destination: URL(string: "photos-redirect://")!) }
                }
            }
            if let saving = model.saving, editing == nil {
                HStack(spacing: 12) { ProgressView(); Text("Saving \(min(saving.done + 1, saving.of)) of \(saving.of)").font(.headline) }.frame(minHeight: 56)
            } else if isSelecting { selectBar } else if !model.asked.isEmpty {
                Button { editing = Editing(pictures: model.asked) } label: { Text("Review ^[\(model.asked.count) voice note](inflect: true)") }.buttonStyle(.big(.main))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity)
        .background { Color.room.opacity(0.96).ignoresSafeArea() }
    }
    @ViewBuilder private var selectBar: some View {
        let few = picked.count < 2, many = picked.count > Stitcher.most
        HStack(spacing: 8) {
            Tile(title: "Stitch", icon: "pano") { edit(chosen, [.stitch]) }.disabled(few || many)
            if !model.isLibrary { Tile(title: "Best one", icon: "eye") { edit(chosen, [.pickEyes]) }.disabled(few) }
            Tile(title: picked.count > 1 ? "Edit each" : "Edit", icon: "slider.horizontal.3") { let each = chosen.map { model.picture(of: [$0]) }; stopSelecting(); editing = Editing(pictures: each) }.disabled(picked.isEmpty)
            if model.isLibrary { Tile(title: "Delete", icon: "trash") { let gone = chosen; Task { if await model.delete(gone) { stopSelecting() } } }.disabled(picked.isEmpty) }
        }
        if many { Text("Stitch takes up to \(Stitcher.most)").font(.footnote).foregroundStyle(Color.quiet) }
        if !model.isLibrary { HStack(spacing: 10) {
            Button { let gone = chosen; stopSelecting(); Task { await model.delete(gone) } } label: { Text("Delete") }.buttonStyle(.big(.danger)).frame(width: 104)
            Button { let keep = chosen; stopSelecting(); Task { await model.save(keep); cardWarning = model.takeCardWarning() } } label: { Text(picked.isEmpty ? "Save to Photos" : "Save \(picked.count) to Photos") }.buttonStyle(.big(.main))
        }
        .disabled(picked.isEmpty) }
    }
    private func edit(_ frames: [Frame], _ steps: [Step]) { stopSelecting(); editing = Editing(pictures: [model.picture(of: frames, steps)]) }

    // MARK: The album

    private var album: some View {
        ScrollViewReader { scroll in ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !isSelecting { notices }
                if !model.asked.isEmpty, !isSelecting { voiceNotes }
                if !model.photos.isEmpty { grid } else {
                    ContentUnavailableView {
                        Label(model.isLibrary ? "No photos here yet" : model.isCard ? "No photos on this card" : "This isn't a camera card", systemImage: model.isCard || model.isLibrary ? "photo" : "questionmark.folder")
                    } description: { Text(model.isCard || model.isLibrary ? "Take a few, then pull down." : "Choose the camera itself, not a folder.") } actions: {
                        VStack(spacing: 10) {
                            Button(model.isLibrary ? "Connect my camera" : "Choose again") { choosing = true }.buttonStyle(.big(.main))
                            if !model.isLibrary { Button("My photos") { showLibrary() }.buttonStyle(.big(.plain)) }
                            if DarkroomModel.samples != nil { Button("Play with sample pictures") { Task { await model.openSamples() } }.buttonStyle(.big(.plain)) }
                        }
                    }
                }
            }
            .padding(.bottom, 12)
        }
        .refreshable { await model.reload() }
        .onChange(of: model.lastSeen) { if let last = model.lastSeen { scroll.scrollTo(last, anchor: .center) } }          // you turned pages; behind them, the grid comes along
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if isSelecting || !model.asked.isEmpty || model.saving != nil || model.news != nil { bottomBar } }
    }

    private var voiceNotes: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Voice notes").font(.title3.weight(.semibold))
                Spacer()
                Button("How it works") { explaining = true }.font(.subheadline)
            }
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(model.asked.enumerated()), id: \.element.id) { i, picture in
                        Button { editing = Editing(pictures: [picture]) } label: { NoteCard(picture: picture) }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var grid: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !isSelecting, !model.isLibrary {
                HStack(alignment: .firstTextBaseline) { Text("Photos").font(.title3.weight(.semibold)); Spacer(); Text(counts).font(.subheadline).foregroundStyle(Color.quiet).accessibilityIdentifier("counts") }.padding(.horizontal, 16)
            }
            let noted = Set(model.asked.flatMap { $0.frames.map(\.id) })
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 3)], spacing: 3) {
                ForEach(model.photos) { frame in
                    Cell(frame: frame, mark: model.marks[frame.id], hasNote: noted.contains(frame.id), isPicked: isSelecting ? picked.contains(frame.id) : nil)
                        .onTapGesture { if isSelecting { toggle(frame) } else { editing = Editing(pictures: [model.picture(of: [frame])]) } }
                        .onLongPressGesture { isSelecting = true; picked.insert(frame.id) }
                }
            }
            if model.isLibrary, model.photos.count == PhotoLibrary.most { Text("The newest \(PhotoLibrary.most.formatted())").font(.footnote).foregroundStyle(Color.quiet).frame(maxWidth: .infinity).padding(.vertical, 12) }
        }
    }
    private func toggle(_ frame: Frame) { if picked.contains(frame.id) { picked.remove(frame.id) } else { picked.insert(frame.id) } }
    private var counts: String {
        let all = model.photos.count, new = model.untouched.count, gone = model.marks.values.filter { $0 == .deleted }.count, saved = all - new - gone
        guard new < all else { return "\(all) \(all == 1 ? "photo" : "photos")" }
        return [saved > 0 ? "\(saved) saved" : nil, gone > 0 ? "\(gone) deleted" : nil, "\(new) left"].compactMap { $0 }.joined(separator: ", ")
    }

    // MARK: Things to know

    @ViewBuilder private var notices: some View {
        VStack(spacing: 10) {
            if model.isSample { Notice(icon: "photo.on.rectangle", text: "Sample pictures") {} }
            if model.isLibrary {}
            else if !model.isCard, !model.photos.isEmpty { Notice(icon: "exclamationmark.triangle", color: .orange, text: "You opened a folder inside the card. For voice notes, choose the camera itself.") { Button("Choose again") { choosing = true } } }
            else if !model.isSample, model.reading.notes.isEmpty, model.reading.others.isEmpty, model.asking == 0, !model.photos.isEmpty { Notice(icon: "waveform", text: "No voice notes here. Two cards in the camera? Try the other.") { Button("How it works") { explaining = true } } }
            if !model.isSample, !model.reading.others.isEmpty {
                let n = model.reading.others.count
                Notice(icon: "video", text: n == 1 ? "1 video doesn't sound like a voice note" : "\(n) videos don't sound like voice notes") { Button("Listen") { model.listenToOthers() } }
            }
            if let why = model.reading.speechProblem { Notice(icon: "waveform.slash", color: .orange, text: "\(why) Type your notes, or set up a backup.") { Button("Set up") { settings = true } } }
            if model.asking > 0 { Notice(icon: "waveform", text: "Listening to \(model.asking) \(model.asking == 1 ? "video" : "videos")") { ProgressView() } }
            if let why = model.reading.readerProblem { Notice(icon: "exclamationmark.bubble", color: .orange, text: "\(why) The phone read your notes by itself.") { Button("Open Settings") { settings = true } } }
            if !model.blinks.isEmpty {
                Notice(icon: "eye.slash", text: "\(model.blinks.count) \(model.blinks.count == 1 ? "photo" : "photos") with closed eyes\(model.eyesLeft > 0 ? ", still checking \(model.eyesLeft)" : "")") { Button("Look") { judging = true } }
            } else if model.eyesLeft > 0 { Notice(icon: "eye", text: "Checking for closed eyes: \(model.eyesLeft) to go") { ProgressView() } }
            else if model.canCheckEyes { Notice(icon: "eye", text: "Look for closed eyes?") { Button("Check") { model.checkEyes() } } }
            if model.eyesFailed > 0 { Notice(icon: "exclamationmark.triangle", color: .orange, text: "Couldn't check \(model.eyesFailed) \(model.eyesFailed == 1 ? "photo" : "photos") for closed eyes") {} }
            ForEach(model.toAnswer) { QuestionCard(note: $0) }
            if !model.needFilm.isEmpty { Notice(icon: "film", color: .orange, text: "\(model.needFilm.count) \(model.needFilm.count == 1 ? "note needs" : "notes need") Fuji's film colours") { Button("Import") { films = true } } }
            ForEach(model.reading.warnings, id: \.self) { Notice(icon: "exclamationmark.triangle", color: .orange, text: $0) {} }
        }
        .padding(.horizontal, 16)
    }

    private var welcome: some View {
        VStack(spacing: 26) {
            Spacer()
            LensCap().frame(width: 140, height: 140)
            VStack(spacing: 8) {
                Text("HeyDarkroom").font(.largeTitle.weight(.semibold))
                Text("Talk to your camera. Your phone does the editing.").foregroundStyle(Color.quiet).multilineTextAlignment(.center)
            }
            Spacer()
            VStack(spacing: 10) {
                Button { choosing = true } label: { Text("Connect my camera") }.buttonStyle(.big(.main))
                Button("Show my photos") { showLibrary() }.buttonStyle(.big(.plain))
                if DarkroomModel.samples != nil { Button("Play with sample pictures") { Task { await model.openSamples() } }.buttonStyle(.big(.plain)) }
            }
        }
        .padding(20)
    }

    private func working(_ what: String) -> some View {
        VStack(spacing: 24) {
            LensCap(glowing: true).frame(width: 120, height: 120)
            Text(what).font(.headline).contentTransition(.opacity).animation(.default, value: what)
        }
    }
}

/// What you said, over what came of it.
private struct NoteCard: View {
    let picture: Picture
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Color.bench
                if picture.isReady, let result = picture.result { Thumbnail(url: result.after, size: 700, fill: false).padding(6) }
                else { Thumbnail(url: picture.frames.last?.finished, size: 320).opacity(0.5); if picture.problem == nil { ProgressView().tint(.white) } else { Image(systemName: "exclamationmark.triangle").font(.title2).foregroundStyle(.orange) } }
            }
            .frame(width: 250, height: 140).clipShape(.rect(cornerRadius: .corner))
            Text("“\(picture.said ?? "")”").font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
            Text(picture.inWords).font(.subheadline).foregroundStyle(Color.quiet).lineLimit(2).multilineTextAlignment(.leading)
        }
        .frame(width: 250, alignment: .topLeading).contentShape(.rect)
        .accessibilityElement(children: .combine).accessibilityIdentifier("note")
    }
}

private struct Cell: View {
    let frame: Frame
    let mark: DarkroomModel.Mark?
    /// You said something about this one, and it's waiting for you.
    let hasNote: Bool
    /// nil when you aren't selecting.
    let isPicked: Bool?
    var body: some View {
        Color.bench.aspectRatio(1, contentMode: .fit)
            .overlay { Thumbnail(url: frame.finished, size: 320).opacity(mark == .deleted ? 0.25 : 1) }.clipped()
            .overlay { if isPicked == true { Rectangle().strokeBorder(Color.safelight, lineWidth: 4) } }
            .overlay(alignment: .bottomTrailing) {
                if let isPicked { Image(systemName: isPicked ? "checkmark.circle.fill" : "circle").symbolRenderingMode(.palette).foregroundStyle(isPicked ? .black : .white, Color.safelight).font(.title2).shadow(radius: 3).padding(6) }
            }
            .overlay(alignment: .bottomLeading) {
                if let badge = frame.versions?.badge { Badge(words: badge) }
            }
            .overlay(alignment: .topLeading) {
                if mark == nil, hasNote { Image(systemName: "waveform.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.black, Color.safelight).font(.title3).shadow(radius: 3).padding(5) }
                if let mark { Image(systemName: mark == .deleted ? "trash.circle.fill" : "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, mark == .deleted ? Color.red : .green).font(.title3).shadow(radius: 3).padding(5) }
            }
            .contentShape(.rect)
            .accessibilityElement().accessibilityLabel(frame.name).accessibilityIdentifier("photo-\(frame.name)")
            .accessibilityValue(mark == nil ? frame.versions?.badge ?? "" : mark == .deleted ? "Deleted" : "Saved").accessibilityAddTraits(isPicked == true ? [.isButton, .isSelected] : .isButton)
    }
}

/// One line worth knowing, with at most one thing to do about it.
private struct Notice<Action: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    let icon: String
    var color = Color.white
    let text: String
    @ViewBuilder let action: Action
    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(spacing: 12) { Image(systemName: icon).foregroundStyle(color); Text(text).font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading) }
            action.font(.subheadline.weight(.semibold)).buttonStyle(.borderless).fixedSize().frame(minHeight: 28)
        }
        .padding(.vertical, 6).frame(minHeight: 40)
    }
}

/// A note the app isn't sure about.
private struct QuestionCard: View {
    @Environment(DarkroomModel.self) private var model
    let note: NoteResult
    @State private var text = ""
    @State private var editing = false
    @State private var player: AVPlayer?

    var body: some View {
        if case .question(let question, let suggestion) = note.outcome {
            VStack(alignment: .leading, spacing: 12) {
                Text(note.transcript.isEmpty ? "A voice note" : "“\(note.transcript)”").font(.headline)
                Text(question).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                if let suggestion { Button(question.hasPrefix("Did you mean") ? "Yes, do that" : "Yes, use them") { model.accept(note, suggestion) }.buttonStyle(.big(.main)) }
                HStack(spacing: 8) {
                    if let clip = note.clip.listenTo { small("Play", "play.fill") { play(clip) } }
                    small("Type it", "keyboard") { text = note.transcript; editing = true }
                    small("Ignore", "xmark") { withAnimation { model.skip(note) } }
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Color.bench, in: .rect(cornerRadius: .corner))
            .alert("What did you want?", isPresented: $editing) {
                TextField("last one, XPan", text: $text)
                Button("Cancel", role: .cancel) {}
                Button("Done") { model.answer(note, saying: text) }
            } message: { Text("Tap the microphone and speak, or type.") }
        }
    }
    private func small(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, minHeight: 44).background(.white.opacity(0.12), in: .rect(cornerRadius: .corner)) }.buttonStyle(.plain)
    }
    private func play(_ clip: URL) {
        try? AVAudioSession.sharedInstance().setCategory(.playback)      // heard even with the ringer off
        let player = AVPlayer(url: clip)
        player.play(); self.player = player
    }
}
