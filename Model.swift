// Model.swift: runs the looks and keeps the lists. Only two things here change the disk, and each has its own button:
// `trash` moves a proven double to the Trash, and `split` makes new songs beside a long file.
import SwiftUI
import AppKit

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return on }
    func set() { lock.lock(); on = true; lock.unlock() }
}

@MainActor
final class Librarian: ObservableObject {
    @Published private(set) var root: String?
    @Published private(set) var memory: Memory?
    @Published private(set) var long: [LongAlbum] = []
    @Published private(set) var broken: [Song] = []
    @Published private(set) var holes: [Hole] = []
    @Published private(set) var genres: [GenreMix] = []
    @Published private(set) var wants: [Want] = []
    /// Things on the shopping list the person doesn't want.
    @Published private(set) var skipped = Set(UserDefaults.standard.stringArray(forKey: "skipped") ?? [])
    /// Doubles proper, and pairs where one song has another's music in it.
    @Published private(set) var real: [Double2] = []
    @Published private(set) var wrong: [Double2] = []
    @Published private(set) var gaps: [Detail: [Gap]] = [:]
    @Published private(set) var unreadable: [String] = []
    @Published private(set) var formats: [(name: String, songs: Int, bytes: Int64)] = []
    @Published private(set) var albums = 0
    @Published private(set) var busy: String?           // what it's doing now
    @Published private(set) var part: Double?           // how far through, from 0 to 1
    @Published var message: (title: String, text: String)?
    @Published var first = false                        // this look was the first, so there was nothing to compare with

    private var halt = Flag()
    private let store = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Mizzle Librarian")
    private let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/MizzleLibrarian.log")

    var songs: [Song] { memory?.songs ?? [] }
    var doubles: [Double2] { memory?.doubles ?? [] }
    var history: [Changes] { memory?.history ?? [] }
    var away: Int { songs.filter(\.away).count }

    init() {
        guard let path = UserDefaults.standard.string(forKey: "folder") else { return }
        root = path
        open(path)
    }

    func chooseFolder() {
        guard busy == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder that holds your music. Looking never changes anything."
        panel.directoryURL = URL(fileURLWithPath: root ?? "/Volumes")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        root = url.path
        UserDefaults.standard.set(url.path, forKey: "folder")
        memory = nil; long = []; broken = []; gaps = [:]; unreadable = []; formats = []; albums = 0; first = false; real = []; wrong = []; holes = []; genres = []; wants = []
        look()
    }

    /// Shows what the last look found, without reading the collection again.
    private func open(_ path: String) {
        busy = "Opening the last look\u{2026}"
        let store = store
        Task {
            let found = await Task.detached(priority: .userInitiated) { () -> (Memory, Lists)? in
                Memory.load(path, in: store).map { ($0, Lists($0.look, $0.doubles)) }
            }.value
            busy = nil
            guard root == path, let found else { return }
            memory = found.0
            show(found.1)
        }
    }

    /// Everything that can be worked out from one look.
    struct Lists: Sendable {
        var long: [LongAlbum], broken: [Song], gaps: [Detail: [Gap]], formats: [(name: String, songs: Int, bytes: Int64)], albums: Int, real: [Double2], wrong: [Double2], holes: [Hole], genres: [GenreMix], wants: [Want]
        init(_ look: Look, _ doubles: [Double2] = []) {
            let by = Dictionary(look.songs.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            wrong = doubles.filter { Doubles.twoNames($0, by) }
            real = doubles.filter { !Doubles.twoNames($0, by) }
            long = LongAlbums.find(look)
            broken = look.songs.filter { $0.trouble != nil }
            gaps = Dictionary(uniqueKeysWithValues: Detail.allCases.map { ($0, Gaps.find($0, look.songs, pictures: look.pictures)) })
            formats = Dictionary(grouping: look.songs, by: { $0.codec.isEmpty ? "Unknown" : $0.codec }).map { ($0.key, $0.value.count, $0.value.reduce(0) { $0 + $1.size }) }.sorted { $0.songs > $1.songs }
            albums = Set(look.songs.map(\.folder)).count
            holes = Holes.find(look.songs)
            genres = Genres.find(look.songs)
            wants = Shopping.find(broken: broken, wrong: wrong, holes: holes, songs: look.songs)
        }
    }
    private func show(_ lists: Lists) {
        (long, broken, gaps, formats, albums) = (lists.long, lists.broken, lists.gaps, lists.formats, lists.albums)
        (real, wrong) = (lists.real, lists.wrong)
        (holes, genres, wants) = (lists.holes, lists.genres, lists.wants)
    }

    func stop() { halt.set(); busy = "Stopping\u{2026}"; part = nil }

    func look() {
        guard busy == nil, let root else { return }
        busy = "Finding your songs\u{2026}"
        part = nil
        let flag = Flag(), store = store, old = memory, model = self
        halt = flag
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Looking through the music")
        Task {
            defer { ProcessInfo.processInfo.endActivity(awake); busy = nil; part = nil }
            let result = await Task.detached(priority: .userInitiated) { () -> (look: Look, memory: Memory, lists: Lists, saved: Bool)? in
                let known = Dictionary((old?.songs ?? []).map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
                var seen = Looker.look(root, known: known, opens: { Player.trouble($0) }, progress: { done, total in
                    Task { @MainActor in model.say(flag, done == 0 ? "Finding your songs\u{2026} \(total.formatted()) so far" : "Reading \(done.formatted()) of \(total.formatted()) songs", done == 0 ? nil : Double(done) / Double(max(total, 1))) }
                }, stop: { flag.isSet })
                if seen.stopped || seen.lost { return (seen, Memory(), Lists(Look()), false) }
                let found = Doubles.find(seen.songs, fingerprint: { flag.isSet ? nil : Reader.fingerprint(Looker.full(root, $0.path), stop: { flag.isSet }) }, progress: { done, total in
                    Task { @MainActor in model.say(flag, "Comparing \(done.formatted()) of \(total.formatted()) possible doubles", Double(done) / Double(max(total, 1))) }
                })
                if flag.isSet { seen.stopped = true; return (seen, Memory(), Lists(Look()), false) }
                if listFolder(root) == nil { seen.lost = true; return (seen, Memory(), Lists(Look()), false) }
                var now = Memory()
                now.root = root
                now.history = old?.history ?? []
                now.songs = seen.songs
                if let old {
                    let (changes, carried) = Memory.compare(old.songs, seen)
                    if !changes.nothing { now.history.insert(changes, at: 0) }
                    now.history = Array(now.history.prefix(10))
                    now.songs = (seen.songs + carried).sorted { $0.path < $1.path }
                }
                now.pictures = seen.pictures.sorted()
                now.cues = seen.cues
                (now.doubles, now.shared) = found
                let saved = (try? now.save(in: store)) != nil
                return (seen, now, Lists(now.look, now.doubles), saved)
            }.value
            guard let result else { return }
            if result.look.lost { message = ("The music folder isn\u{2019}t there", "Is the drive plugged in? Your last look has been kept."); return }
            if result.look.stopped { return }
            first = old == nil
            memory = result.memory
            unreadable = result.look.unreadable
            show(result.lists)
            if !result.saved { message = ("The look couldn\u{2019}t be remembered", "The lists are right, but next time Librarian won\u{2019}t be able to say what has changed. Is this Mac\u{2019}s disk full?") }
        }
    }

    private func say(_ flag: Flag, _ text: String, _ part: Double?) {
        guard flag === halt, !flag.isSet, busy != nil else { return }
        busy = text
        self.part = part
    }

    // MARK: Buttons that change something

    /// Moves one proven double to the Trash, after comparing it with the one that stays all over again.
    func trash(_ double: Double2) {
        guard busy == nil, let root, real.contains(double) else { return }
        busy = "Checking the two are still the same\u{2026}"
        part = nil
        let flag = Flag()
        halt = flag
        let known = Dictionary(songs.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        Task {
            defer { busy = nil; part = nil }
            let (why, gone) = await Task.detached(priority: .userInitiated) { () -> (String?, [String]) in
                if let why = Doubles.stillTrue(double, root: root, songs: known, stop: { flag.isSet }) { return (flag.isSet ? "" : why, []) }
                let what = Doubles.discard(double, root: root)
                var gone: [String] = []
                for path in what.paths {
                    if flag.isSet { return ("", gone) }
                    do {
                        try FileManager.default.trashItem(at: URL(fileURLWithPath: Looker.full(root, path)), resultingItemURL: nil)
                        gone += what.folder ? double.songs : [path]
                    } catch { return ("It couldn\u{2019}t be moved to the Trash: \(error.localizedDescription) Nothing was deleted.", gone) }
                }
                return (nil, gone)
            }.value
            if !gone.isEmpty {
                note("TRASHED", gone.map { Looker.full(root, $0) })
                forget(Set(gone))
            }
            if let why, !why.isEmpty { message = (gone.isEmpty ? "Nothing was moved" : "Only part of it was moved", why) }
        }
    }

    /// Takes songs that went to the Trash off the lists, so they aren't reported as missing next time.
    private func forget(_ gone: Set<String>) {
        guard var m = memory else { return }
        m.songs.removeAll { gone.contains($0.path) }
        m.doubles.removeAll { d in (d.songs + d.twins).contains { gone.contains($0) } }
        memory = m
        broken.removeAll { gone.contains($0.path) }
        real = real.filter { m.doubles.contains($0) }
        wrong = wrong.filter { m.doubles.contains($0) }
        long.removeAll { gone.contains($0.song.path) }
        let store = store
        Task.detached { try? m.save(in: store) }
        let look = m.look, id = m.date, pairs = m.doubles
        Task {
            let lists = await Task.detached { Lists(look, pairs) }.value
            if memory?.date == id, busy == nil { show(lists) }
        }
    }

    func split(_ album: LongAlbum) {
        guard busy == nil, let root, album.canSplit, !album.already else { return }
        busy = "Splitting \u{201C}\(finderName(album.song.name))\u{201D}\u{2026}"
        part = 0
        let flag = Flag(), model = self
        halt = flag
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Splitting an album")
        Task {
            defer { ProcessInfo.processInfo.endActivity(awake); busy = nil; part = nil }
            let result = await Task.detached(priority: .userInitiated) { () -> Result<String, Error> in
                var last = 0.0
                return Result { try Splitter.split(album, root: root, picture: Reader.picture(Looker.full(root, album.song.path)), open: { try FileSamples($0) }, progress: { p in
                    if p - last > 0.005 || p >= 1 { last = p; Task { @MainActor in model.say(flag, "Splitting \u{201C}\(finderName(album.song.name))\u{201D}\u{2026}", p) } }
                }, stop: { flag.isSet }) }
            }.value
            switch result {
            case .success(let folder):
                note("SPLIT", [Looker.full(root, album.song.path), Looker.full(root, folder)])
                if let i = long.firstIndex(where: { $0.id == album.id }) { long[i].already = true }
                reveal(folder)
                message = ("\(album.sheet.tracks.count) songs made", "They\u{2019}re in \u{201C}\(finderName((folder as NSString).lastPathComponent))\u{201D}, and each one was checked against the original. The long file is still where it was.")
            case .failure(let error):
                if !(error is CancellationError) { message = ("It wasn\u{2019}t split", (error as? Fault)?.text ?? error.localizedDescription) }
            }
        }
    }

    // MARK: Small things

    func skip(_ want: Want) {
        if skipped.remove(want.id) == nil { skipped.insert(want.id) }
        UserDefaults.standard.set(Array(skipped), forKey: "skipped")
    }
    func printList(_ title: String, _ lines: [String]) {
        let page = NSTextView(frame: NSRect(x: 0, y: 0, width: 468, height: 648))
        page.appearance = NSAppearance(named: .aqua)
        page.string = ([title, ""] + lines).joined(separator: "\n")
        page.font = NSFont.systemFont(ofSize: 11)
        page.textColor = .black
        page.sizeToFit()
        // Kept to the width of the paper.
        let paper = NSPrintInfo.shared
        paper.horizontalPagination = .fit
        paper.isVerticallyCentered = false
        NSPrintOperation(view: page, printInfo: paper).run()
    }

    func reveal(_ path: String) {
        guard let root else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Looker.full(root, path))])
    }

    func save(_ title: String, _ lines: [String]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Mizzle Librarian - \(title).txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = (["Mizzle Librarian: \(title)", root.map(finderName) ?? "", Date().formatted(date: .long, time: .shortened), ""] + lines).joined(separator: "\n") + "\n"
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { message = ("The list wasn\u{2019}t saved", error.localizedDescription) }
    }

    private func note(_ action: String, _ paths: [String]) {
        let when = ISO8601DateFormatter().string(from: Date())
        let data = Data(paths.map { "\(when)\t\(action)\t\($0)\n" }.joined().utf8)
        if let handle = try? FileHandle(forWritingTo: log) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else { try? data.write(to: log) }
    }
}
