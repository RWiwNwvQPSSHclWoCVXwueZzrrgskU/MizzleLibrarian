// Checks.swift: looks through the collection and works out what's in the lists. Nothing in here changes a music file.
// The only thing it writes is Librarian's own list of what it saw last time.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// MARK: - Looking

struct Look: Sendable {
    var root = ""
    var songs: [Song] = []                  // by path
    var pictures: Set<String> = []          // folders with a picture in them
    var cues: [String] = []
    var unreadable: [String] = []           // folders that couldn't be listed
    var stopped = false
    var lost = false                        // the drive went away on the way
}

enum Looker {
    static let system: Set<String> = [".Spotlight-V100", ".Trashes", ".Trash", ".fseventsd", ".DocumentRevisions-V100", ".TemporaryItems"]

    /// `known` is what was seen last time. A song that hasn't changed since isn't opened again.
    /// `opens` asks macOS whether it can play a file, and answers with the reason if it can't.
    static func look(_ root: String, known: [String: Song], opens: @escaping @Sendable (String) -> String?,
                     progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }, stop: @escaping @Sendable () -> Bool = { false }) -> Look {
        var out = Look()
        out.root = root
        guard listFolder(root) != nil else { out.lost = true; return out }
        var todo: [Song] = []
        var stack = [""]
        while let folder = stack.popLast() {
            if stop() { out.stopped = true; return out }
            guard let entries = listFolder(full(root, folder)) else { out.unreadable.append(folder); continue }
            for e in entries {
                if e.name.hasPrefix(".") { continue }
                let path = folder.isEmpty ? e.name : folder + "/" + e.name
                let ending = SongKind.ending(e.name)
                switch e.kind {
                case .folder: if !Rules.packages.contains(ending) { stack.append(path) }
                case .file:
                    if SongKind.pictures.contains(ending) { out.pictures.insert(folder) }
                    else if ending == "cue" { out.cues.append(path) }
                    else if SongKind.endings.contains(ending) {
                        var st = stat()
                        guard lstat(full(root, path), &st) == 0 else { out.unreadable.append(path); continue }
                        var song = Song()
                        song.path = path
                        song.size = Int64(st.st_size)
                        #if canImport(Darwin)
                        song.modified = Double(st.st_mtimespec.tv_sec)
                        song.away = st.st_flags & 0x4000_0000 != 0      // SF_DATALESS
                        #else
                        song.modified = Double(st.st_mtim.tv_sec)
                        #endif
                        todo.append(song)
                    }
                case .other: break
                }
            }
            progress(0, todo.count)
        }
        todo.sort { $0.path < $1.path }
        let songs = todo, total = songs.count
        let box = Results(songs)
        // Four at a time: enough to keep a drive busy without making it jump about.
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            while !stop(), let i = box.next() {
                var song = songs[i]
                if let old = known[song.path], old.size == song.size, old.modified == song.modified, old.trouble == nil, old.disc != nil, !old.away, !song.away {
                    box.put(i, old, progress, total)
                    continue
                }
                if !song.away { read(&song, full(root, song.path), opens) }
                box.put(i, song, progress, total)
            }
        }
        out.songs = box.songs
        out.stopped = stop()
        // A drive that was unplugged half way makes every song look broken. Say that instead.
        out.lost = listFolder(root) == nil
        return out
    }

    static func read(_ song: inout Song, _ path: String, _ opens: (String) -> String?) {
        let (place, size, modified) = (song.path, song.size, song.modified)
        do {
            song = try Reader.read(path).song
            if song.trouble == nil { song.trouble = opens(path) }
        } catch let fault as Fault {
            song.trouble = fault.certain ? fault.text : opens(path).map { _ in fault.text }
        } catch { song.trouble = "It couldn\u{2019}t be read" }
        (song.path, song.size, song.modified) = (place, size, modified)
        song.disc = song.disc ?? 0
        song.total = song.total ?? 0
    }

    static func full(_ root: String, _ path: String) -> String { path.isEmpty ? root : (root == "/" ? "" : root) + "/" + path }

    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var songs: [Song]
        private var at = 0, done = 0
        init(_ songs: [Song]) { self.songs = songs }
        func next() -> Int? { lock.lock(); defer { lock.unlock() }; guard at < songs.count else { return nil }; at += 1; return at - 1 }
        func put(_ i: Int, _ song: Song, _ progress: (Int, Int) -> Void, _ total: Int) {
            lock.lock(); songs[i] = song; done += 1; let n = done; lock.unlock()
            if n % 200 == 0 || n == total { progress(n, total) }
        }
    }
}

// MARK: - Doubles

/// The same release twice. `keep` and `extra` hold exactly the same music.
struct Double2: Codable, Identifiable, Sendable, Equatable {
    var keep: String                // a folder, or a song when `loose`
    var extra: String
    var songs: [String]             // the ones in `extra`
    var twins: [String]             // the matching ones in `keep`, in the same order
    var loose: Bool
    var bytes: Int64
    var id: String { extra + "\n" + keep }
}

enum Doubles {
    /// Songs that might hold the same sound. Only these are read all the way through.
    static func suspects(_ songs: [Song]) -> [[Song]] {
        Dictionary(grouping: songs.filter { $0.trouble == nil && !$0.away && !$0.sound.isEmpty }, by: \.sound).values.filter { $0.count > 1 }
    }

    /// Two files only match when their music is the same to the last bit. A FLAC and an MP3 of one album never do,
    /// and neither do two pressings, so different releases are left alone.
    /// Songs that turn up on two different albums, such as a best-of, are only counted.
    static func find(_ songs: [Song], fingerprint: (Song) -> String?, progress: (Int, Int) -> Void = { _, _ in }) -> (doubles: [Double2], shared: Int) {
        let groups = suspects(songs)
        let total = groups.filter { !$0[0].sure }.reduce(0) { $0 + $1.count }
        var done = 0
        var print: [String: String] = [:]           // by path
        for group in groups {
            if group[0].sure { for s in group { print[s.path] = s.sound }; continue }
            for s in group {
                print[s.path] = fingerprint(s)
                done += 1
                progress(done, total)
            }
        }
        return match(songs, print)
    }

    static func match(_ songs: [Song], _ print: [String: String]) -> (doubles: [Double2], shared: Int) {
        let byFolder = Dictionary(grouping: songs, by: \.folder)
        var places: [String: [Song]] = [:]
        for s in songs { if let p = print[s.path] { places[p, default: []].append(s) } }
        places = places.filter { $0.value.count > 1 }
        var out: [Double2] = []
        var used = Set<String>()                    // songs already in the list as the extra one

        // 1. The same song twice in one folder.
        for (_, same) in places {
            for (_, here) in Dictionary(grouping: same, by: \.folder) where here.count > 1 {
                let order = here.sorted(by: better)
                for extra in order.dropFirst() {
                    out.append(Double2(keep: order[0].path, extra: extra.path, songs: [extra.path], twins: [order[0].path], loose: true, bytes: extra.size))
                    used.insert(extra.path)
                }
            }
        }
        // 2. Whole folders: every song in one is in the other.
        var pairs = Set<[String]>()
        for (_, same) in places {
            let folders = Set(same.map(\.folder)).sorted()
            guard folders.count > 1, folders.count < 20 else { continue }
            for i in folders.indices { for j in folders.indices where i < j { pairs.insert([folders[i], folders[j]]) } }
        }
        func prints(_ folder: String) -> [String: Song] {
            var d: [String: Song] = [:]
            for s in byFolder[folder] ?? [] where !used.contains(s.path) { if let p = print[s.path] { d[p] = s } }
            return d
        }
        var gone = Set<String>()                    // folders already listed as the extra one
        for pair in pairs.sorted(by: { $0[0] == $1[0] ? $0[1] < $1[1] : $0[0] < $1[0] }) {
            let (a, b) = (pair[0], pair[1])
            if gone.contains(a) || gone.contains(b) { continue }
            let inA = (byFolder[a] ?? []).filter { !used.contains($0.path) }, inB = (byFolder[b] ?? []).filter { !used.contains($0.path) }
            let pa = prints(a), pb = prints(b)
            func all(_ songs: [Song], _ other: [String: Song]) -> Bool { !songs.isEmpty && songs.allSatisfy { print[$0.path].map { other[$0] != nil } ?? false } }
            let aIn = all(inA, pb), bIn = all(inB, pa)
            guard aIn || bIn else { continue }
            // One song that is also on an album elsewhere is a single or a best-of, not a double, unless the album names agree.
            let few = min(aIn ? inA.count : .max, bIn ? inB.count : .max)
            // A box set holds whole albums again on purpose, and it's a release of its own. So the names have to agree as well.
            guard sameRelease(a, inA, b, inB, few) else { continue }
            let dropB = aIn && bIn ? !worse(a, b) : bIn
            let (keep, extra) = dropB ? (a, b) : (b, a)
            let left = dropB ? inB : inA, twins = dropB ? pa : pb
            let list = left.sorted { $0.path < $1.path }
            out.append(Double2(keep: keep, extra: extra, songs: list.map(\.path), twins: list.map { twins[print[$0.path]!]!.path }, loose: false,
                               bytes: list.reduce(0) { $0 + $1.size }))
            gone.insert(extra)
            used.formUnion(list.map(\.path))
        }
        let shared = places.values.filter { same in Set(same.filter { !used.contains($0.path) }.map(\.folder)).count > 1 }.count
        out.sort { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
        return (out, shared)
    }
    private static func sameRelease(_ a: String, _ inA: [Song], _ b: String, _ inB: [Song], _ few: Int) -> Bool {
        func tags(_ s: [Song]) -> Set<String> { Set(s.map { plain($0.album) }) }
        func last(_ folder: String) -> String { folder.split(separator: "/").last.map(String.init) ?? "" }
        func disc(_ folder: String) -> Bool { last(folder).range(of: "^(cd|disc|disk)[ _-]*[0-9]+", options: [.regularExpression, .caseInsensitive]) != nil }
        let x = tags(inA), y = tags(inB)
        if x == y { return true }
        // "CD3" of a collection against an album in a folder of its own.
        guard few > 1, inA.count == inB.count, disc(a) == disc(b) else { return false }
        let p = plain(last(a)), q = plain(last(b))
        return p.count > 2 && q.count > 2 && (p.contains(q) || q.contains(p))
    }
    /// The one to keep goes first: "Song.mp3" before "Song 1.mp3" and "Song copy.mp3".
    private static func better(_ a: Song, _ b: Song) -> Bool { a.name.count == b.name.count ? a.path < b.path : a.name.count < b.name.count }
    private static func worse(_ a: String, _ b: String) -> Bool { a.count == b.count ? a > b : a.count > b.count }

    /// Asked again just before anything goes to the Trash: both still there, unchanged, and still the same sound.
    static func stillTrue(_ d: Double2, root: String, songs: [String: Song], stop: () -> Bool = { false }) -> String? {
        for (extra, twin) in zip(d.songs, d.twins) {
            guard extra != twin else { return "These are the same file." }
            for path in [extra, twin] {
                var st = stat()
                guard let known = songs[path], lstat(Looker.full(root, path), &st) == 0, Int64(st.st_size) == known.size else {
                    return "\u{201C}\(path)\u{201D} has changed or gone since the last look. Look again first."
                }
            }
            var a = stat(), b = stat()
            _ = lstat(Looker.full(root, extra), &a); _ = lstat(Looker.full(root, twin), &b)
            if a.st_dev == b.st_dev && a.st_ino == b.st_ino { return "Both names lead to the same file, so there is nothing to gain." }
            guard let x = Reader.fingerprint(Looker.full(root, extra), stop: stop), let y = Reader.fingerprint(Looker.full(root, twin), stop: stop) else { return "One of the songs couldn\u{2019}t be read." }
            // The same FLAC music can be packed in two ways. Its own fingerprint settles that.
            if x != y {
                guard let p = try? Reader.read(Looker.full(root, extra)).song, let q = try? Reader.read(Looker.full(root, twin)).song, p.sure, q.sure, p.sound == q.sound else {
                    return "The two aren\u{2019}t the same any more. Look again first."
                }
            }
        }
        return nil
    }
}

extension Doubles {
    /// "01 - One in Ten.mp3" and "05 - King.mp3" with the same recording inside aren't a double: one of them has the wrong music in it.
    static func twoNames(_ d: Double2, _ songs: [String: Song]) -> Bool {
        guard d.loose, let a = songs[d.keep], let b = songs[d.extra] else { return false }
        // The tags can't be trusted here. When the wrong song was saved under a name, its tag usually came with it.
        // So the file names have to agree, or one has to hold the other, as "King" and "UB40 - King" do.
        let x = plain(a.name), y = plain(b.name)
        return !(x == y || min(x.count, y.count) > 3 && (x.contains(y) || y.contains(x)))
    }
    /// A name without its number at the front, or the "1" or "copy" that Finder adds at the end.
    static func plain(_ name: String) -> String {
        var s = name
        if SongKind.endings.contains(SongKind.ending(s)), let dot = s.lastIndex(of: ".") { s = String(s[..<dot]) }
        s = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        for pattern in ["^[0-9]{1,3}([-.][0-9]{1,3})?[ ._-]+(?=.)", "[ _]*\\([0-9]+\\)$", " copy( [0-9]+)?$", "[ _-][0-9]$"] {
            s = s.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        let letters = s.filter { $0.isLetter || $0.isNumber }
        return letters.isEmpty ? s : letters
    }
}

/// What goes to the Trash for one double, worked out just before it happens.
struct Discard: Equatable, Sendable { var paths: [String]; var folder: Bool; var others: Int }
extension Doubles {
    /// The whole folder goes when nothing in it would be missed. Otherwise only the songs that were compared.
    static func discard(_ d: Double2, root: String) -> Discard {
        let songs = Discard(paths: d.songs, folder: false, others: 0)
        guard !d.loose, !d.extra.isEmpty, let inside = listFolder(Looker.full(root, d.extra)) else { return songs }
        if (d.keep + "/").hasPrefix(d.extra + "/") { return songs }
        let known: Set<String> = ["jpg", "jpeg", "png", "gif", "cue", "log", "txt", "nfo", "m3u", "m3u8", "pdf", "sfv", "md5", "url"]
        let listed = Set(d.songs.map { $0.split(separator: "/").last.map(String.init) ?? $0 })
        var others = 0
        for e in inside where !(e.name.hasPrefix("._") || e.name == ".DS_Store") {
            if e.kind == .file, listed.contains(e.name) { continue }
            guard e.kind == .file, known.contains(SongKind.ending(e.name)) else { return songs }
            others += 1
        }
        return Discard(paths: [d.extra], folder: true, others: others)
    }
}

// MARK: - Missing details

enum Detail: String, CaseIterable, Identifiable, Sendable {
    case cover = "Cover", track = "Track number", album = "Album name", artist = "Artist", title = "Title", genre = "Genre"
    var id: String { rawValue }
}
struct Gap: Identifiable, Sendable, Equatable {
    let folder: String
    let songs: [String]         // the ones without it
    let of: Int                 // out of this many in the folder
    var id: String { folder }
}
enum Gaps {
    static func find(_ detail: Detail, _ songs: [Song], pictures: Set<String>) -> [Gap] {
        var out: [Gap] = []
        for (folder, all) in Dictionary(grouping: songs, by: \.folder) {
            if detail == .cover {
                // A picture beside the songs will do, or one folder up from "Disc 1".
                let above = folder.lastIndex(of: "/").map { String(folder[..<$0]) } ?? ""
                let disc = ["cd", "disc", "disk"].contains { (folder.split(separator: "/").last ?? "").lowercased().hasPrefix($0) }
                if pictures.contains(folder) || disc && pictures.contains(above) { continue }
            }
            let without = all.filter { s in
                if s.trouble != nil || s.away { return false }
                switch detail {
                case .cover: return !s.cover
                case .track: return s.track == 0
                case .album: return s.album.isEmpty
                case .artist: return s.artist.isEmpty
                case .title: return s.title.isEmpty
                case .genre: return s.genre.isEmpty
                }
            }
            if !without.isEmpty { out.append(Gap(folder: folder, songs: without.map(\.path).sorted(), of: all.count)) }
        }
        return out.sorted { $0.folder.localizedStandardCompare($1.folder) == .orderedAscending }
    }
}

// MARK: - What's changed

struct Move: Codable, Equatable, Sendable { var from: String; var to: String }
struct Changes: Codable, Equatable, Identifiable, Sendable {
    var date = Date()
    var before = 0, after = 0
    var gone: [String] = [], new: [String] = [], moved: [Move] = [], edited: [String] = []
    var nothing: Bool { gone.isEmpty && new.isEmpty && moved.isEmpty && edited.isEmpty }
    var id: Date { date }
}
/// What Librarian remembers between looks.
struct Memory: Codable, Sendable {
    var version = 1
    var root = ""
    var date = Date()
    var songs: [Song] = []
    var history: [Changes] = []         // newest first
    var pictures: [String] = []
    var cues: [String] = []
    var doubles: [Double2] = []
    var shared = 0
    var look: Look { Look(root: root, songs: songs, pictures: Set(pictures), cues: cues) }

    static func compare(_ old: [Song], _ now: Look) -> (Changes, carried: [Song]) {
        var c = Changes()
        c.before = old.count
        let here = Dictionary(now.songs.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let was = Dictionary(old.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        // A folder that couldn't be opened today says nothing about the songs in it.
        func unknown(_ path: String) -> Bool { now.unreadable.contains { $0 == path || path.hasPrefix($0 + "/") } }
        var carried: [Song] = []
        var gone: [Song] = []
        for s in old where here[s.path] == nil { if unknown(s.path) { carried.append(s) } else { gone.append(s) } }
        var new = now.songs.filter { was[$0.path] == nil }
        for s in now.songs { if let o = was[s.path], o.size != s.size || o.modified != s.modified { c.edited.append(s.path) } }
        // Same size and date somewhere else: it was moved or renamed, not lost.
        var spare = Dictionary(grouping: new.indices, by: { "\(new[$0].size)|\(new[$0].modified)" })
        var taken = Set<Int>()
        var left: [Song] = []
        for s in gone {
            let key = "\(s.size)|\(s.modified)"
            let options = spare[key] ?? []
            if let i = options.first(where: { new[$0].name == s.name }) ?? options.first {
                c.moved.append(Move(from: s.path, to: new[i].path))
                taken.insert(i)
                spare[key] = options.filter { $0 != i }
            } else { left.append(s) }
        }
        new = new.enumerated().filter { !taken.contains($0.offset) }.map(\.element)
        c.gone = left.map(\.path)
        c.new = new.map(\.path)
        c.after = now.songs.count + carried.count
        return (c, carried)
    }

    static func file(_ root: String, in folder: URL) -> URL {
        // A short name made from the path, the same every time.
        var h: UInt64 = 14695981039346656037
        for b in root.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return folder.appendingPathComponent("Library-" + String(h, radix: 16) + ".plist")
    }
    static func load(_ root: String, in folder: URL) -> Memory? {
        guard let data = try? Data(contentsOf: file(root, in: folder)), let m = try? PropertyListDecoder().decode(Memory.self, from: data), m.version == 1, m.root == root else { return nil }
        return m
    }
    func save(in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(self).write(to: Memory.file(root, in: folder), options: .atomic)
    }
}
