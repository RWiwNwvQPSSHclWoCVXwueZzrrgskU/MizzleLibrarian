// App.swift: the window and its pages.
import SwiftUI
import AppKit

/// SwiftUI's @State under another name. From the macOS 27 SDK on, "@State" is a macro whose plug-in comes only with
/// Xcode, so the command line tools can't build it. The type behind it is the same.
typealias ViewState<Value> = SwiftUI.State<Value>

@main
struct LibrarianApp: App {
    @StateObject private var library = Librarian()
    @StateObject private var names = NameModel()
    @StateObject private var ear = Listener()
    var body: some Scene {
        Window("Mizzle Librarian", id: "main") {
            MainView().environmentObject(library).environmentObject(names).environmentObject(ear).frame(minWidth: 1000, minHeight: 560)
        }
    }
}

enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview", long = "One-long-file albums", doubles = "Doubles", broken = "Damaged songs"
    case holes = "Missing tracks", missing = "Missing details", genres = "Genres", changed = "What\u{2019}s changed", shopping = "Shopping list", names = "Name Fixer"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .overview: return "books.vertical"
        case .long: return "scissors"
        case .doubles: return "square.on.square"
        case .broken: return "exclamationmark.triangle"
        case .missing: return "questionmark.square.dashed"
        case .holes: return "list.number"
        case .genres: return "guitars"
        case .shopping: return "cart"
        case .changed: return "clock.arrow.circlepath"
        case .names: return "character.cursor.ibeam"
        }
    }
}

func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
func many(_ n: Int, _ one: String, _ more: String? = nil) -> String { "\(n.formatted()) \(n == 1 ? one : more ?? one + "s")" }

struct MainView: View {
    @EnvironmentObject var ear: Listener
    @EnvironmentObject var library: Librarian
    @EnvironmentObject var names: NameModel
    @ViewState private var page: Page = .overview
    /// The pages that Back goes through, the latest last.
    @ViewState private var trail: [Page] = []

    private func go(_ next: Page) {
        guard next != page else { return }
        trail.append(page)
        page = next
    }
    private func back() { page = trail.popLast() ?? .overview }
    @ViewBuilder private var backButton: some View {
        if page != .overview || !trail.isEmpty {
            Button { back() } label: { Label("Back", systemImage: "chevron.left") }
                .keyboardShortcut("[", modifiers: .command)
                .help("Back to \((trail.last ?? .overview).rawValue)")
        }
    }

    var body: some View {
        // Two plain columns. They're held to the window's exact size, so a long list can't push anything out of it.
        GeometryReader { room in
            HStack(spacing: 0) {
                VStack(spacing: 2) {
                    ForEach(Page.allCases) { p in entry(p) }
                    Spacer()
                }
                .padding(10).frame(width: 262).background(Color(nsColor: .controlBackgroundColor))
                Divider()
                VStack(spacing: 0) {
                    if page == .names {
                        HStack { backButton; Spacer() }.padding(.horizontal, 12).padding(.top, 12)
                        NameFixerView()
                    } else {
                        bar
                        Divider()
                        content.frame(maxWidth: .infinity, maxHeight: .infinity)
                        if ear.path != nil { Divider(); ListenBar() }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: room.size.width, height: room.size.height)
        }
        .alert(library.message?.title ?? "", isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
            Button("OK") { library.message = nil }
        } message: { Text(library.message?.text ?? "") }
        .onAppear { names.start = library.root }
        .onChange(of: library.root) { names.start = $0 }
    }

    private func entry(_ p: Page) -> some View {
        Button { go(p) } label: {
            HStack(spacing: 9) {
                Image(systemName: p.symbol).foregroundColor(page == p ? .white : .accentColor).frame(width: 22)
                Text(p.rawValue).foregroundColor(page == p ? .white : .primary).lineLimit(1)
                Spacer()
                if let n = count(p), n > 0 { Text(n.formatted()).font(.callout.monospacedDigit()).foregroundColor(page == p ? .white : .secondary) }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(page == p ? Color.accentColor : Color.clear).cornerRadius(7).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func count(_ p: Page) -> Int? {
        switch p {
        case .overview, .missing, .names: return nil
        case .long: return library.long.count
        case .doubles: return library.doubles.count
        case .broken: return library.broken.count
        case .holes: return library.holes.count
        case .genres: return library.genres.count
        case .shopping: return library.wants.filter { !library.skipped.contains($0.id) }.count
        case .changed: return library.history.first.map { $0.gone.count }
        }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            backButton
            Button("Choose Music Folder\u{2026}") { library.chooseFolder() }.disabled(library.busy != nil)
            if let busy = library.busy {
                if let part = library.part { ProgressView(value: min(max(part, 0), 1)).frame(width: 140) } else { ProgressView().controlSize(.small) }
                Text(busy).lineLimit(1).truncationMode(.middle).monospacedDigit()
                Button("Stop") { library.stop() }
            } else if let root = library.root {
                Button("Look Again") { library.look() }
                Text(finderName(root)).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
        }
        .padding(12)
    }

    @ViewBuilder private var content: some View {
        if library.memory == nil {
            VStack(spacing: 10) {
                Image(systemName: "books.vertical").font(.system(size: 46)).foregroundColor(.secondary)
                Text(library.busy == nil ? (library.root == nil ? "Choose the folder that holds your music" : "Click Look Again to begin") : "Looking through your music").font(.title2)
                Text("Looking never changes anything. The first look reads every song once, so a big collection takes a while. After that it\u{2019}s much quicker.")
                    .foregroundColor(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            }
        } else {
            switch page {
            case .overview, .names: Overview(go: go)
            case .long: LongPage()
            case .doubles: DoublesPage()
            case .broken: BrokenPage()
            case .missing: MissingPage()
            case .changed: ChangedPage()
            case .holes: HolesPage()
            case .genres: GenresPage()
            case .shopping: ShoppingPage()
            }
        }
    }
}

/// The words at the top of a page, with a button that saves its list.
struct Heading: View {
    @EnvironmentObject var library: Librarian
    let title: String, text: String
    var lines: (() -> [String])?
    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title2.bold())
                Text(text).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let lines { Button("Save List\u{2026}") { library.save(title, lines()) } }
        }
        .padding(16)
    }
}
/// A list that scrolls under its heading and keeps to the width of the window.
struct Rows<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @ViewBuilder var row: (Item) -> Row
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(items) { item in
                    row(item).padding(.horizontal, 16).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                    Divider().padding(.leading, 16)
                }
            }
        }
    }
}
/// The song or folder on top, where it is underneath.
struct Where: View {
    let path: String
    var note = ""
    var body: some View {
        let parts = path.split(separator: "/").map { finderName(String($0)) }
        VStack(alignment: .leading, spacing: 2) {
            Text(parts.last ?? "Top of the music folder").fixedSize(horizontal: false, vertical: true)
            Text((note.isEmpty ? "" : note + " \u{00B7} ") + parts.dropLast().joined(separator: " \u{203A} "))
                .font(.callout).foregroundColor(.secondary).lineLimit(2).truncationMode(.head).fixedSize(horizontal: false, vertical: true)
        }
        .help(place(path))
    }
}
struct Nothing: View {
    let text: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle").font(.system(size: 40)).foregroundColor(.green)
            Text(text).font(.title3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
struct Reveal: View {
    @EnvironmentObject var library: Librarian
    let path: String
    var body: some View {
        Button { library.reveal(path) } label: { Image(systemName: "magnifyingglass") }.help("Show in Finder")
    }
}

/// Plays one song right here.
struct Listen: View {
    @EnvironmentObject var library: Librarian
    @EnvironmentObject var ear: Listener
    let path: String
    var body: some View {
        Button { if let root = library.root { ear.toggle(path, root: root) } } label: { Image(systemName: ear.path == path ? "stop.fill" : "play.fill").frame(width: 14) }
            .help(ear.path == path ? "Stop" : "Play")
    }
}
/// What's playing, along the bottom.
struct ListenBar: View {
    @EnvironmentObject var ear: Listener
    private func time(_ s: Double) -> String { let n = Int(max(0, s)); return "\(n / 60):" + String(format: "%02d", n % 60) }
    var body: some View {
        HStack(spacing: 12) {
            Button { ear.stop() } label: { Image(systemName: "stop.fill") }.help("Stop")
            Text(finderName((ear.path ?? "").split(separator: "/").last.map(String.init) ?? "")).lineLimit(1).truncationMode(.middle).frame(maxWidth: 260, alignment: .leading)
            if let trouble = ear.trouble { Text(trouble).foregroundColor(.red); Spacer() } else {
                Text(time(ear.at)).font(.callout.monospacedDigit()).foregroundColor(.secondary)
                Slider(value: Binding(get: { min(ear.at, max(ear.length, 1)) }, set: { ear.seek($0) }), in: 0...max(ear.length, 1))
                Text(time(ear.length)).font(.callout.monospacedDigit()).foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }
}

struct HolesPage: View {
    @EnvironmentObject var library: Librarian
    var body: some View {
        VStack(spacing: 0) {
            Heading(title: "Missing tracks", text: "Albums with gaps in their track numbers. If you\u{2019}ve kept fewer than half the songs, Librarian takes it that you chose them, and leaves the album out.") {
                library.holes.map { "\(place($0.folder)): \(words($0))" }
            }
            if library.holes.isEmpty { Nothing(text: "No gaps") } else {
                Rows(items: library.holes) { h in
                    HStack {
                        Where(path: h.folder, note: words(h))
                        Spacer()
                        Reveal(path: h.folder)
                    }
                }
            }
        }
    }
    private func words(_ h: Hole) -> String {
        (h.disc > 0 ? "Disc \(h.disc), track" : "Track") + (h.numbers.count == 1 ? " " : "s ") + h.words + " missing" + (h.said ? ", going by its tags" : "")
    }
}

struct GenresPage: View {
    @EnvironmentObject var library: Librarian
    var body: some View {
        VStack(spacing: 0) {
            Heading(title: "Genres", text: "The same genre spelt in different ways, so it shows more than once on the iPhone. The most used is first. To tidy up, change the others in Mizzle Audio with Edit tags, then look again. Librarian doesn\u{2019}t change tags.") {
                library.genres.flatMap { g in g.ways.flatMap { w in ["\(w.name) (\(many(w.songs, "song")))"] + (w == g.ways[0] ? [] : w.folders.map { "    " + place($0) }) } + [""] }
            }
            if library.genres.isEmpty { Nothing(text: "Every genre is spelt one way") } else {
                Rows(items: library.genres) { g in
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(g.ways) { w in way(w, w == g.ways[0]) }
                    }
                }
            }
        }
    }
    private func way(_ w: Spelling, _ most: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(w.name).font(most ? .headline : .body)
                Text("\(many(w.songs, "song")) in \(many(w.folders.count, "folder"))").font(.callout).foregroundColor(.secondary)
            }
            if !most {
                ForEach(w.folders.prefix(8).map { Spot(path: $0) }) { f in
                    HStack(spacing: 6) {
                        Text(place(f.path)).font(.callout).foregroundColor(.secondary).lineLimit(1).truncationMode(.head)
                        Reveal(path: f.path).buttonStyle(.borderless)
                    }
                }
                if w.folders.count > 8 { Text("And \((w.folders.count - 8).formatted()) more. Save List has them all.").font(.callout).foregroundColor(.secondary) }
            }
        }
        .padding(.leading, most ? 0 : 18)
    }
}
struct Spot: Identifiable { let path: String; var id: String { path } }

struct ShoppingPage: View {
    @EnvironmentObject var library: Librarian
    @ViewState private var hidden = false
    var body: some View {
        let on = library.wants.filter { !library.skipped.contains($0.id) }, off = library.wants.count - on.count
        let shown = hidden ? library.wants.filter { library.skipped.contains($0.id) } : on
        VStack(spacing: 0) {
            Heading(title: "Shopping list", text: "Every damaged, wrong or missing song in one place. Take off the ones you don\u{2019}t want. A song leaves by itself once it\u{2019}s been replaced and you\u{2019}ve looked again.", lines: { Shopping.text(on) })
            HStack {
                Button("Print\u{2026}") { library.printList("Shopping list", Shopping.text(on)) }.disabled(on.isEmpty)
                if off > 0 || hidden { Button(hidden ? "Back to the list" : "Show the \(off.formatted()) taken off") { hidden = !hidden } }
                Spacer()
            }
            .padding(.horizontal, 16).padding(.bottom, 10)
            if shown.isEmpty { Nothing(text: hidden ? "Nothing taken off" : "Nothing to buy") } else {
                Rows(items: shown) { w in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(w.title).fixedSize(horizontal: false, vertical: true)
                            Text("\(w.why.rawValue) \u{00B7} \(w.detail)").font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                            if !w.have.isEmpty { Text("You already have it in \u{201C}\(w.have)\u{201D}").font(.callout).foregroundColor(.green) }
                        }
                        Spacer()
                        Button(hidden ? "Put Back" : "Take Off") { library.skip(w) }
                        Reveal(path: w.path)
                    }
                }
            }
        }
    }
}

struct Overview: View {
    @EnvironmentObject var library: Librarian
    let go: (Page) -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(many(library.songs.count, "song")).font(.system(size: 34, weight: .bold)).monospacedDigit()
                    Text("in \(many(library.albums, "folder")) \u{00B7} \(size(library.songs.reduce(0) { $0 + $1.size })) \u{00B7} last look \(library.memory?.date.formatted(date: .abbreviated, time: .shortened) ?? "")")
                        .foregroundColor(.secondary)
                }
                VStack(spacing: 0) {
                    row(.long, library.long.isEmpty ? "None" : many(library.long.count, "disc"), library.long.isEmpty)
                    row(.doubles, doubles, library.doubles.isEmpty)
                    row(.broken, library.broken.isEmpty ? "None" : many(library.broken.count, "song"), library.broken.isEmpty)
                    row(.holes, library.holes.isEmpty ? "None" : many(library.holes.count, "album"), library.holes.isEmpty)
                    row(.missing, missing, missing == "None")
                    row(.genres, library.genres.isEmpty ? "All tidy" : "\(many(library.genres.count, "genre")) spelt more than one way", library.genres.isEmpty)
                    row(.changed, changed, library.history.first?.gone.isEmpty ?? true)
                    row(.shopping, shopping, shopping == "Empty")
                }
                .background(Color(nsColor: .controlBackgroundColor)).cornerRadius(10)
                Text(library.formats.map { "\($0.name) \($0.songs.formatted())" }.joined(separator: "  \u{00B7}  ")).foregroundColor(.secondary)
                if library.away > 0 {
                    Text("\(many(library.away, "song")) in iCloud and not on this Mac, so not opened.").foregroundColor(.secondary)
                }
                if !library.unreadable.isEmpty {
                    Text("\(many(library.unreadable.count, "folder")) couldn\u{2019}t be opened. Their songs aren\u{2019}t counted as lost.").foregroundColor(.red)
                        .help(library.unreadable.prefix(50).map(place).joined(separator: "\n"))
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private var shopping: String {
        let n = library.wants.filter { !library.skipped.contains($0.id) }.count
        return n == 0 ? "Empty" : many(n, "thing") + " to find"
    }
    private var doubles: String {
        let real = library.real, wrong = library.wrong.count
        let parts = [real.isEmpty ? nil : "\(real.count.formatted()), using \(size(real.reduce(0) { $0 + $1.bytes }))",
                     wrong == 0 ? nil : "\(wrong.formatted()) with the same music under different names"].compactMap { $0 }
        return parts.isEmpty ? "None" : parts.joined(separator: ", ")
    }
    private var missing: String {
        let covers = library.gaps[.cover]?.count ?? 0, numbers = library.gaps[.track]?.count ?? 0, albums = library.gaps[.album]?.count ?? 0
        let parts = [covers > 0 ? "\(many(covers, "album folder")) without covers" : nil, numbers > 0 ? "\(numbers.formatted()) without track numbers" : nil, albums > 0 ? "\(albums.formatted()) without album names" : nil].compactMap { $0 }
        return parts.isEmpty ? "None" : parts.joined(separator: ", ")
    }
    private var changed: String {
        if library.first { return "Starting point saved" }
        guard let c = library.history.first else { return "Nothing so far" }
        return "\(c.before.formatted()) \u{2192} \(c.after.formatted()), \(c.date.formatted(date: .abbreviated, time: .omitted))"
    }
    private func row(_ p: Page, _ text: String, _ fine: Bool) -> some View {
        Button { go(p) } label: {
            HStack(spacing: 12) {
                Image(systemName: fine ? "checkmark.circle.fill" : p.symbol).foregroundColor(fine ? .green : .orange).frame(width: 24)
                Text(p.rawValue)
                Spacer()
                Text(text).foregroundColor(.secondary).monospacedDigit().multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct LongPage: View {
    @EnvironmentObject var library: Librarian
    @ViewState private var asking: LongAlbum?
    var body: some View {
        VStack(spacing: 0) {
            Heading(title: "One-long-file albums", text: "Discs saved as one file, with a .cue sheet that says where each song starts. They play fine as they are. Split one only if you\u{2019}d like its songs separately.") {
                library.long.map { "\(place($0.song.path)) (\($0.sheet.tracks.count) songs)" }
            }
            if library.long.isEmpty { Nothing(text: "No discs in one long file") } else {
                Rows(items: library.long) { a in
                    HStack(spacing: 10) {
                        Where(path: a.song.path, note: "\(a.sheet.tracks.count) songs \u{00B7} \(a.song.codec)")
                        Spacer()
                        if a.already { Text("Already split").foregroundColor(.secondary) }
                        else if a.canSplit { Button("Split\u{2026}") { asking = a }.disabled(library.busy != nil) }
                        else {
                            Text("\(a.song.codec), left whole").foregroundColor(.secondary)
                                .help("Splitting an \(a.song.codec) would squash its sound a second time, so Librarian doesn\u{2019}t offer it.")
                        }
                        Reveal(path: a.song.path)
                    }
                }
            }
        }
        .alert("Split this disc into songs?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { a in
            Button("Split") { library.split(a) }
            Button("Cancel", role: .cancel) { }
        } message: { a in
            Text("\(a.sheet.tracks.count) new FLAC songs go in a folder beside \u{201C}\(finderName(a.song.name))\u{201D}, with exactly the same sound. They need about \(size(a.song.size)) of space. The long file and its .cue stay as they are.")
        }
    }
}

struct DoublesPage: View {
    @EnvironmentObject var library: Librarian
    @ViewState private var asking: Double2?
    @ViewState private var wrong = false
    private var shared: String {
        let n = library.memory?.shared ?? 0
        return n > 0 ? " \(many(n, "song")) also on another album, such as a best-of or a box set. That\u{2019}s normal, so not listed." : ""
    }
    private var text: String {
        wrong ? "Two songs with different names that hold exactly the same recording. One of each pair probably has the wrong music in it, so the song it\u{2019}s named after is missing. The tags may be wrong too. Listen to both, then replace the wrong one. Librarian doesn\u{2019}t offer to remove either."
              : "The very same recording twice under the same name, or a whole album twice. Different releases, and FLAC and MP3 versions of one album, are left alone." + shared
    }
    private var shown: [Double2] { wrong ? library.wrong : library.real }
    var body: some View {
        VStack(spacing: 0) {
            Heading(title: "Doubles", text: text) {
                shown.map { "\(place($0.extra))\n    same as \(place($0.keep)) (\(many($0.songs.count, "song")), \(size($0.bytes)))" }
            }
            Picker("Show", selection: $wrong) {
                Text("Doubles (\(library.real.count))").tag(false)
                Text("Same music, different names (\(library.wrong.count))").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 520).padding(.horizontal, 16).padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading)
            if shown.isEmpty { Nothing(text: wrong ? "Every song has its own music" : "No doubles") } else {
                Rows(items: shown) { d in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 8) {
                            line(wrong ? "This" : "Stays", d.keep)
                            line(wrong ? "And this" : "Double", d.extra)
                        }
                        Spacer(minLength: 0)
                        VStack(alignment: .trailing, spacing: 6) {
                            Text("\(many(d.songs.count, "song")) \u{00B7} \(size(d.bytes))").font(.callout).foregroundColor(.secondary)
                            if !wrong { Button("Move Double to Trash\u{2026}") { asking = d }.disabled(library.busy != nil) }
                        }
                        .fixedSize()
                    }
                }
            }
        }
        .alert("Move this double to the Trash?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { d in
            Button("Move to Trash", role: .destructive) { library.trash(d) }
            Button("Cancel", role: .cancel) { }
        } message: { d in Text(warning(d)) }
    }
    private func line(_ word: String, _ path: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(word).font(.callout).foregroundColor(.secondary).frame(width: 60, alignment: .leading)
            Where(path: path)
            if SongKind.endings.contains(SongKind.ending(path)) { Listen(path: path) }
            Reveal(path: path).buttonStyle(.borderless)
        }
    }
    private func warning(_ d: Double2) -> String {
        let what = library.root.map { Doubles.discard(d, root: $0) }
        var s = "\u{201C}\(place(d.extra))\u{201D}\n\n"
        if d.loose { s += "This song goes to the Trash. " }
        else if what?.folder == true { s += "The folder goes to the Trash with its \(many(d.songs.count, "song"))" + ((what?.others ?? 0) > 0 ? " and \(many(what!.others, "other file")), such as covers. " : ". ") }
        else { s += "Its \(many(d.songs.count, "song")) go to the Trash. The folder stays, because there are other things in it. " }
        return s + "The two are compared once more first. Playlists that use this copy will need the other one. You can put it back from the Trash until you empty it."
    }
}

struct BrokenPage: View {
    @EnvironmentObject var library: Librarian
    var body: some View {
        VStack(spacing: 0) {
            Heading(title: "Damaged songs", text: "Songs that can\u{2019}t be opened, or that play but stop early because part of the file is missing. Damage in the middle of a song doesn\u{2019}t show here. Every look tries these again.") {
                library.broken.map { "\(place($0.path)): \($0.trouble ?? "")" }
            }
            if library.broken.isEmpty { Nothing(text: "No damaged songs") } else {
                Rows(items: library.broken) { s in
                    HStack {
                        Where(path: s.path, note: s.trouble ?? "")
                        Spacer()
                        Listen(path: s.path)
                        Reveal(path: s.path)
                    }
                }
            }
        }
    }
}

struct MissingPage: View {
    @EnvironmentObject var library: Librarian
    @ViewState private var detail = Detail.cover
    var body: some View {
        let gaps = library.gaps[detail] ?? []
        VStack(spacing: 0) {
            Heading(title: "Missing details", text: "Fill these in with Edit tags in Mizzle Audio, then look again. A picture in the album\u{2019}s folder counts as its cover.") {
                gaps.flatMap { g in ["\(place(g.folder)) (\(g.songs.count) of \(g.of))"] + g.songs.map { "    " + finderName($0.split(separator: "/").last.map(String.init) ?? $0) } }
            }
            Picker("Missing", selection: $detail) {
                ForEach(Detail.allCases) { d in Text("\(d.rawValue) (\((library.gaps[d]?.count ?? 0).formatted()))").tag(d) }
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 16).padding(.bottom, 12)
            if gaps.isEmpty { Nothing(text: "Nothing missing here") } else {
                Rows(items: gaps) { g in
                    HStack {
                        Where(path: g.folder, note: g.songs.count == g.of ? "All \(many(g.of, "song"))" : "\(g.songs.count.formatted()) of \(many(g.of, "song"))")
                        .help(g.songs.prefix(30).map { finderName($0.split(separator: "/").last.map(String.init) ?? $0) }.joined(separator: "\n"))
                        Spacer()
                        Reveal(path: g.songs[0])
                    }
                }
            }
        }
    }
}

struct ChangedPage: View {
    @EnvironmentObject var library: Librarian
    @ViewState private var chosen: Date?
    var body: some View {
        let c = library.history.first { $0.date == chosen } ?? library.history.first
        VStack(spacing: 0) {
            Heading(title: "What\u{2019}s changed", text: c.map { "\($0.before.formatted()) songs before, \($0.after.formatted()) after. The last 10 looks that found a change are kept." } ?? "", lines: c.map { c in { lines(c) } })
            if let c {
                if library.history.count > 1 {
                    Picker("Look", selection: Binding(get: { c.date }, set: { chosen = $0 })) {
                        ForEach(library.history) { h in Text(h.date.formatted(date: .abbreviated, time: .shortened)).tag(h.date) }
                    }
                    .frame(maxWidth: 320).padding(.horizontal, 16).padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        group("Gone", c.gone.map(place), nil)
                        group("New", c.new.map(place), c.new)
                        group("Moved or renamed", c.moved.map { "\(place($0.from))  \u{2192}  \(place($0.to))" }, c.moved.map(\.to))
                        group("Edited", c.edited.map(place), c.edited)
                    }
                }
            } else {
                Nothing(text: library.first ? "This is the starting point. Next time you\u{2019}ll see what\u{2019}s different." : "Nothing has changed")
            }
        }
    }
    private func lines(_ c: Changes) -> [String] {
        let moved: [String] = c.moved.map { "\(place($0.from)) \u{2192} \(place($0.to))" }
        let parts: [(String, [String])] = [("Gone", c.gone.map(place)), ("New", c.new.map(place)), ("Moved or renamed", moved), ("Edited", c.edited.map(place))]
        var out: [String] = []
        for (name, list) in parts where !list.isEmpty {
            out.append("\(name) (\(list.count))")
            out += list.map { "    " + $0 }
            out.append("")
        }
        return out
    }
    @ViewBuilder private func group(_ title: String, _ words: [String], _ paths: [String]?) -> some View {
        if !words.isEmpty {
            Text("\(title) (\(words.count.formatted()))").font(.headline).padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
            ForEach(0..<min(words.count, 500), id: \.self) { i in
                HStack(alignment: .top) {
                    Text(words[i]).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if let paths { Reveal(path: paths[i]).buttonStyle(.borderless) }
                }
                .padding(.horizontal, 16).padding(.vertical, 5)
            }
            if words.count > 500 { Text("And \((words.count - 500).formatted()) more. Save List has them all.").foregroundColor(.secondary).padding(16) }
        }
    }
}
