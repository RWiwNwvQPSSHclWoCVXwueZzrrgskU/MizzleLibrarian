// Lists.swift: missing tracks, genre spellings and the shopping list. All worked out from what the look already read.
import Foundation

/// A name as Finder shows it. On disk a slash is kept as a colon.
func finderName(_ s: String) -> String { s.replacingOccurrences(of: ":", with: "/") }
/// A path as it reads in Finder.
func place(_ path: String) -> String { path.isEmpty ? "Top of the music folder" : path.split(separator: "/").map { finderName(String($0)) }.joined(separator: " \u{203A} ") }

// MARK: - Missing tracks

/// An album with a gap in its track numbers.
struct Hole: Identifiable, Sendable, Equatable {
    var folder: String
    var album = "", artist = ""
    var disc = 0                // 0 when it has only one
    var numbers: [Int]          // the ones that aren't there
    var have: Int
    var said = false            // the tags say how many there should be, and the last ones are missing
    var id: String { "\(folder)|\(album)|\(disc)" }

    /// "3", "3 and 7", "3, 7 and 9 to 12"
    var words: String {
        var runs: [(Int, Int)] = []
        for n in numbers { if let last = runs.last, last.1 == n - 1 { runs[runs.count - 1].1 = n } else { runs.append((n, n)) } }
        let parts = runs.flatMap { a, b in b == a ? ["\(a)"] : b == a + 1 ? ["\(a)", "\(b)"] : ["\(a) to \(b)"] }
        return parts.count < 2 ? parts.first ?? "" : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
    }
}
enum Holes {
    static func find(_ songs: [Song]) -> [Hole] {
        var out: [Hole] = []
        for (folder, all) in Dictionary(grouping: songs, by: \.folder) where all.count > 2 {
            for (_, album) in Dictionary(grouping: all, by: { Doubles.plain($0.album) }) where album.count > 2 {
                var discs: [Int: [(number: Int, song: Song)]] = [:]
                var unnumbered = 0
                for s in album {
                    var n = s.track, d = s.disc ?? 0
                    if n == 0 { n = inName(s.name) }
                    // 101 and 203 are disc 1 track 1 and disc 2 track 3.
                    if n > 100, n < 1000, n % 100 > 0 { d = n / 100; n %= 100 }
                    if n == 0 || n > 99 { unnumbered += 1 } else { discs[d, default: []].append((n, s)) }
                }
                let several = discs.count > 1 || isDisc(folder)
                for (disc, tracks) in discs where tracks.count > 2 {
                    let there = Set(tracks.map(\.number)), last = there.max()!
                    // How many the tags say there are, when most of them agree.
                    let totals = Dictionary(grouping: tracks.compactMap { $0.song.total }.filter { $0 > 0 && $0 < 100 }, by: { $0 }).mapValues(\.count)
                    let most = totals.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }
                    let said = most.map { $0.value * 2 > tracks.count && $0.key > last ? $0.key : 0 } ?? 0
                    // Some sets number straight on from one disc to the next.
                    let first = several && there.min()! > 3 ? there.min()! : 1
                    let end = first > 1 ? last : max(last, said)
                    let gone = (first...end).filter { !there.contains($0) }
                    // Fewer than half means someone kept the songs they like, and that isn't a fault.
                    guard !gone.isEmpty, gone.count <= tracks.count, unnumbered < gone.count else { continue }
                    let artists = Set(tracks.map(\.song.artist))
                    out.append(Hole(folder: folder, album: tracks[0].song.album, artist: artists.count == 1 ? artists.first! : "", disc: discs.count > 1 ? disc : 0,
                                    numbers: gone, have: there.count, said: gone.last! > last))
                }
            }
        }
        return out.sorted { $0.folder == $1.folder ? $0.disc < $1.disc : $0.folder.localizedStandardCompare($1.folder) == .orderedAscending }
    }
    static func isDisc(_ folder: String) -> Bool {
        (folder.split(separator: "/").last.map(String.init) ?? "").range(of: "^(cd|disc|disk)[ _-]*[0-9]+", options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// The number at the front of "07 - Song.mp3".
    static func inName(_ name: String) -> Int {
        let digits = name.prefix { $0.isASCII && $0.isNumber }
        guard (1...3).contains(digits.count), let next = name.dropFirst(digits.count).first, " -._".contains(next) else { return 0 }
        return Int(digits) ?? 0
    }
}

// MARK: - Genres

struct Spelling: Identifiable, Sendable, Equatable { var name: String; var songs: Int; var folders: [String]; var id: String { name } }
/// One genre written in more than one way, the most used first.
struct GenreMix: Identifiable, Sendable, Equatable { var key: String; var ways: [Spelling]; var id: String { key }; var songs: Int { ways.reduce(0) { $0 + $1.songs } } }
enum Genres {
    /// "Hip-Hop", "Hip Hop" and "HipHop" all come out the same. So do "R&B" and "RnB".
    static func key(_ genre: String) -> String {
        var s = genre.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        s = s.replacingOccurrences(of: "^\\([0-9]+\\)(?=.)", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "&", with: " and ").replacingOccurrences(of: "\u{2019}", with: "'")
        s = s.replacingOccurrences(of: "[ ']+n[ ']+", with: " and ", options: .regularExpression)
        let k = s.filter { $0.isLetter || $0.isNumber }
        switch k {
        case "rnb", "randb", "rhythmandblues": return "randb"
        case "dnb", "dandb", "drumandbass", "drumnbass": return "drumandbass"
        case "altrock", "alternrock", "alternativerock": return "alternativerock"
        default: return k.isEmpty ? s : k
        }
    }
    /// Old tags keep a number: "(17)" is Rock.
    static func name(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if let n = Int(t.trimmingCharacters(in: CharacterSet(charactersIn: "()"))), names.indices.contains(n) { return names[n] }
        return t
    }
    static func find(_ songs: [Song]) -> [GenreMix] {
        var all: [String: [String: [Song]]] = [:]
        for s in songs { let n = name(s.genre); if !n.isEmpty { all[key(n), default: [:]][n, default: []].append(s) } }
        return all.compactMap { key, ways -> GenreMix? in
            // Capitals make no difference on the Genres page, so they don't make one here.
            var merged: [String: [(String, [Song])]] = [:]
            for (n, s) in ways { merged[n.lowercased(), default: []].append((n, s)) }
            guard merged.count > 1 else { return nil }
            let list = merged.values.map { same -> Spelling in
                let best = same.max { $0.1.count == $1.1.count ? $0.0 > $1.0 : $0.1.count < $1.1.count }!.0
                let songs = same.flatMap(\.1)
                return Spelling(name: best, songs: songs.count, folders: Set(songs.map(\.folder)).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
            }
            return GenreMix(key: key, ways: list.sorted { $0.songs == $1.songs ? $0.name < $1.name : $0.songs > $1.songs })
        }.sorted { $0.songs == $1.songs ? $0.key < $1.key : $0.songs > $1.songs }
    }
    static let names = ["Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal",
        "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial", "Alternative", "Ska",
        "Death Metal", "Pranks", "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance",
        "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise", "Alternative Rock", "Bass",
        "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock", "Ethnic", "Gothic", "Darkwave",
        "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta",
        "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave", "Psychedelic", "Rave",
        "Showtunes", "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll",
        "Hard Rock"]
}

// MARK: - Shopping list

struct Want: Identifiable, Sendable, Equatable {
    enum Why: String, CaseIterable, Sendable { case damaged = "Damaged", wrong = "Wrong music inside", missing = "Missing tracks" }
    var why: Why
    var title: String
    var detail: String
    var have = ""               // where a good copy is already
    var path: String            // to show in Finder
    var id: String { why.rawValue + "|" + path + "|" + title }
}
enum Shopping {
    static func label(_ name: String) -> String {
        let stem = Rules.split(name, isFolder: false).stem
        let s = stem.replacingOccurrences(of: "^[0-9]{1,3}([-.][0-9]{1,3})?[ ._-]+(?=.)", with: "", options: .regularExpression)
        return finderName(s)
    }
    static func find(broken: [Song], wrong: [Double2], holes: [Hole], songs: [Song]) -> [Want] {
        let bad = Set(broken.map(\.path) + wrong.flatMap { [$0.keep, $0.extra] })
        let by = Dictionary(songs.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        func key(_ artist: String, _ title: String) -> String { Doubles.plain(artist) + "|" + Doubles.plain(title) }
        var good: [String: Song] = [:]
        for s in songs where !bad.contains(s.path) && !s.title.isEmpty && !s.artist.isEmpty { good[key(s.artist, s.title)] = s }
        func copy(_ artist: String, _ title: String) -> String {
            artist.isEmpty ? "" : good[key(artist, title)].map { finderName($0.folder.split(separator: "/").last.map(String.init) ?? "") } ?? ""
        }
        func full(_ artist: String, _ title: String) -> String { artist.isEmpty ? title : artist + " \u{2013} " + title }
        func from(_ s: Song) -> String { s.album.isEmpty ? place(s.folder) : s.album }
        var out = broken.map { s -> Want in
            let title = s.title.isEmpty ? label(s.name) : s.title
            return Want(why: .damaged, title: full(s.artist, title), detail: from(s), have: copy(s.artist, title), path: s.path)
        }
        for d in wrong {
            guard let a = by[d.keep], let b = by[d.extra] else { continue }
            // The tag says which song it really is, so the other name is the one to look for.
            let real = Doubles.plain(a.title.isEmpty ? b.title : a.title), isA = Doubles.plain(a.name) == real, isB = Doubles.plain(b.name) == real
            if isA != isB {
                let s = isA ? b : a
                out.append(Want(why: .wrong, title: full(s.artist, label(s.name)), detail: from(s), have: copy(s.artist, label(s.name)), path: s.path))
            } else {
                out.append(Want(why: .wrong, title: full(a.artist, label(a.name)) + " or " + label(b.name), detail: from(a), path: a.path))
            }
        }
        out += holes.map { h in
            Want(why: .missing, title: full(h.artist, h.album.isEmpty ? place(h.folder) : h.album),
                 detail: (h.disc > 0 ? "Disc \(h.disc), " : "") + (h.numbers.count == 1 ? "track " : "tracks ") + h.words, path: h.folder)
        }
        return out
    }
    static func text(_ wants: [Want]) -> [String] {
        var lines: [String] = []
        for why in Want.Why.allCases {
            let some = wants.filter { $0.why == why }
            if some.isEmpty { continue }
            lines.append("\(why.rawValue) (\(some.count))")
            for w in some { lines.append("[ ]  \(w.title)  (\(w.detail))" + (w.have.isEmpty ? "" : "  You have it in: \(w.have)")) }
            lines.append("")
        }
        return lines
    }
}
