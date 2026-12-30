// Cue.swift: reads the .cue sheets that say where each song starts in a disc saved as one long file.
import Foundation

struct CueTrack: Equatable, Sendable {
    var number = 0
    var title = "", artist = ""
    var start = 0           // in frames, 75 to a second
}
struct CueSheet: Equatable, Sendable {
    var album = "", artist = "", year = "", genre = "", disc = ""
    var file = ""
    var tracks: [CueTrack] = []

    /// nil unless it describes several songs in one file.
    static func read(_ data: Data) -> CueSheet? {
        guard data.count < 1 << 20 else { return nil }
        let b = [UInt8](data)
        let text: String
        if b.starts(with: [0xFF, 0xFE]) || b.starts(with: [0xFE, 0xFF]) { text = String(data: data, encoding: .utf16) ?? "" }
        else { text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) ?? "" }
        var sheet = CueSheet()
        var files = 0
        for raw in text.replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard let word = parts.first?.uppercased() else { continue }
            let rest = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            func plain(_ s: String) -> String {
                let t = s.trimmingCharacters(in: .whitespaces)
                return t.count > 1 && t.hasPrefix("\"") && t.hasSuffix("\"") ? String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces) : t
            }
            switch word {
            case "FILE":
                files += 1
                // The kind of file comes last: FILE "Name.flac" WAVE
                if let a = rest.firstIndex(of: "\""), let z = rest.lastIndex(of: "\""), a < z { sheet.file = String(rest[rest.index(after: a)..<z]) }
                else { sheet.file = rest.split(separator: " ").dropLast().joined(separator: " ") }
            case "TRACK":
                let p = rest.split(separator: " ")
                if p.count > 1, p[1].uppercased() != "AUDIO" { return nil }
                sheet.tracks.append(CueTrack(number: p.first.flatMap { Int($0) } ?? sheet.tracks.count + 1, start: -1))
            case "TITLE": if sheet.tracks.isEmpty { sheet.album = plain(rest) } else { sheet.tracks[sheet.tracks.count - 1].title = plain(rest) }
            case "PERFORMER": if sheet.tracks.isEmpty { sheet.artist = plain(rest) } else { sheet.tracks[sheet.tracks.count - 1].artist = plain(rest) }
            case "INDEX":
                let p = rest.split(separator: " ")
                if p.count == 2, Int(p[0]) == 1, !sheet.tracks.isEmpty, let t = frames(p[1]) { sheet.tracks[sheet.tracks.count - 1].start = t }
            case "REM":
                let p = rest.split(separator: " ", maxSplits: 1).map(String.init)
                guard p.count == 2 else { continue }
                switch p[0].uppercased() {
                case "DATE": sheet.year = plain(p[1])
                case "GENRE": sheet.genre = plain(p[1])
                case "DISCNUMBER": sheet.disc = plain(p[1])
                default: break
                }
            default: break
            }
        }
        // Mixes made by hand sometimes list two songs at one moment, or leave a start out. The rest still count.
        var last = -1
        sheet.tracks = sheet.tracks.filter { if $0.start > last { last = $0.start; return true }; return false }
        guard files == 1, sheet.tracks.count > 1, sheet.tracks[0].start >= 0,
              zip(sheet.tracks, sheet.tracks.dropFirst()).allSatisfy({ $0.start < $1.start }) else { return nil }
        return sheet
    }
    private static func frames(_ s: Substring) -> Int? {
        let p = s.split(separator: ":").compactMap { Int($0) }
        guard p.count == 3, p.allSatisfy({ $0 >= 0 }), p[1] < 60, p[2] < 100 else { return nil }
        return (p[0] * 60 + p[1]) * 75 + p[2]
    }
}

/// A disc kept as one long file.
struct LongAlbum: Identifiable, Sendable, Equatable {
    var cue: String
    var song: Song
    var sheet: CueSheet
    var already = false         // its songs are there separately too
    var guessed = false         // matched by its place among the discs, not by name
    var id: String { cue }
    /// Splitting an MP3 or AAC would mean squashing the sound a second time, so only these are offered.
    var canSplit: Bool { song.lossless && song.trouble == nil && !song.away && !guessed }
}
enum LongAlbums {
    static func find(_ look: Look, load: (String) -> Data? = { try? Data(contentsOf: URL(fileURLWithPath: $0)) }) -> [LongAlbum] {
        let byFolder = Dictionary(grouping: look.songs, by: \.folder)
        var out: [LongAlbum] = []
        var seen = Set<String>()
        for cue in look.cues.sorted() {
            guard let data = load(Looker.full(look.root, cue)), let sheet = CueSheet.read(data) else { continue }
            let own = cue.lastIndex(of: "/").map { String(cue[..<$0]) } ?? ""
            var here = byFolder[own] ?? []
            var tucked = false
            // Sheets are often put away in a folder called Covers or Info, one below the music.
            if here.isEmpty, let slash = own.lastIndex(of: "/") { here = byFolder[String(own[..<slash])] ?? []; tucked = true }
            let wanted = sheet.file.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? sheet.file
            func stem(_ s: String) -> String { Rules.key(Rules.split(s, isFolder: false).stem) }
            let name = cue.split(separator: "/").last.map(String.init) ?? cue
            // Many sheets still say .wav after the disc was turned into a FLAC.
            let song = here.first { Rules.key($0.name) == Rules.key(wanted) } ?? here.first { stem($0.name) == stem(wanted) }
                ?? here.first { stem($0.name) == stem(name) }
                // A mix alone in its folder needs no matching name.
                ?? (here.count == 1 ? here[0] : nil)
                // Several discs, and as many sheets put away together: the first goes with the first.
                ?? (tucked ? inOrder(cue, here, look.cues) : nil)
            guard let song, seen.insert(song.path).inserted else { continue }
            let end = Double(sheet.tracks.last!.start) / 75
            // The last song has to start before the file ends, or the sheet belongs to something else.
            if song.seconds > 0 && song.seconds <= end { continue }
            let split = Splitter.folder(for: song.path)
            let beside = here.filter { $0.path != song.path && $0.seconds < max(song.seconds / 2, 1) }.count
            let made = (byFolder[split] ?? []).count
            out.append(LongAlbum(cue: cue, song: song, sheet: sheet, already: max(beside, made) >= sheet.tracks.count,
                                 guessed: stem(song.name) != stem(wanted) && stem(song.name) != stem(name) && here.count > 1))
        }
        return out.sorted { $0.song.path.localizedStandardCompare($1.song.path) == .orderedAscending }
    }
    private static func inOrder(_ cue: String, _ songs: [Song], _ cues: [String]) -> Song? {
        func up(_ path: String) -> Substring { path[..<(path.lastIndex(of: "/") ?? path.startIndex)] }
        let sheets = cues.filter { up($0) == up(cue) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard sheets.count == songs.count, let i = sheets.firstIndex(of: cue) else { return nil }
        return songs.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }[i]
    }
}
