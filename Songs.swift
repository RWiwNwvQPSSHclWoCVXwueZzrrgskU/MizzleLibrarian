// Songs.swift: reads what a song file says about itself. Read-only: files are opened for reading and nothing else.
// Only the start, the end and the table of contents are read, never the whole song, so a big collection stays quick.
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct Song: Codable, Equatable, Identifiable, Sendable {
    var path = ""                   // inside the chosen folder, as stored on disk
    var size: Int64 = 0
    var modified = 0.0
    var title = "", artist = "", album = "", genre = ""
    var track = 0                   // 0 when there is none
    var disc: Int?                  // 0 when there is none, nil when nobody has looked
    var total: Int?                 // how many tracks its tag says there are
    var seconds = 0.0
    var codec = ""                  // FLAC, MP3, AAC, ALAC, WAV, AIFF
    var cover = false
    var sound = ""                  // same in two files when they may hold the same sound
    var sure = false                // `sound` alone proves it (FLAC keeps a fingerprint of its music)
    var trouble: String?            // why it won't play
    var away = false                // in iCloud, not on this Mac, so it wasn't opened

    var id: String { path }
    var folder: String { path.lastIndex(of: "/").map { String(path[..<$0]) } ?? "" }
    var name: String { path.lastIndex(of: "/").map { String(path[path.index(after: $0)...]) } ?? path }
    var lossless: Bool { ["FLAC", "ALAC", "WAV", "AIFF"].contains(codec) }
}

enum SongKind {
    static let endings: Set<String> = ["mp3", "m4a", "m4b", "flac", "wav", "aif", "aiff", "aifc", "aac", "caf"]
    static let pictures: Set<String> = ["jpg", "jpeg", "png"]
    static func ending(_ name: String) -> String {
        guard let dot = name.lastIndex(of: ".") else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }
}

/// A file open for reading.
final class Pages {
    private let handle: Int32
    let size: Int64
    init?(_ path: String) {
        handle = open(path, O_RDONLY | O_CLOEXEC)
        guard handle >= 0 else { return nil }
        var st = stat()
        guard fstat(handle, &st) == 0 else { close(handle); return nil }
        size = Int64(st.st_size)
    }
    deinit { close(handle) }

    /// nil when that part of the file isn't there or the drive couldn't read it.
    func read(_ at: Int64, _ count: Int) -> [UInt8]? {
        guard at >= 0, count >= 0, at <= size, Int64(count) <= size - at else { return nil }
        if count == 0 { return [] }
        var out = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = out.withUnsafeMutableBytes { pread(handle, $0.baseAddress! + got, count - got, off_t(at) + off_t(got)) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            got += n
        }
        return out
    }
    func upTo(_ at: Int64, _ count: Int) -> [UInt8] { read(at, Int(max(0, min(Int64(count), size - at)))) ?? [] }
}

struct Fault: Error, Equatable {
    let text: String
    /// False when macOS may still know how to play it, so it should be asked before saying so.
    var certain: Bool { text.contains("cut short") || text.contains("empty") || text.contains("blank") || text.contains("read") }
    init(_ text: String) { self.text = text }
}

/// Everything learnt from one file.
struct Reading {
    var song = Song()
    var sound: Range<Int64> = 0..<0     // where the music itself is
    var picture: (type: String, bytes: Range<Int64>)?
    var pictureBytes: [UInt8]?          // when it had to be unpacked first
    var bits = 0
}

enum Reader {
    static func be(_ b: [UInt8], _ at: Int, _ n: Int) -> Int {
        guard at >= 0, at + n <= b.count else { return 0 }
        var v = 0
        for i in 0..<n { v = v << 8 | Int(b[at + i]) }
        return v
    }
    static func le(_ b: [UInt8], _ at: Int, _ n: Int) -> Int {
        guard at >= 0, at + n <= b.count else { return 0 }
        var v = 0
        for i in 0..<n { v |= Int(b[at + i]) << (8 * i) }
        return v
    }
    static func tag(_ b: [UInt8], _ at: Int, _ n: Int = 4) -> String {
        guard at >= 0, at + n <= b.count else { return "" }
        return String(String.UnicodeScalarView(b[at..<at + n].map { Unicode.Scalar($0) }))
    }
    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\0", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func after(_ s: String) -> String { s.firstIndex(of: "/").map { String(s[s.index(after: $0)...]) } ?? "" }
    /// "7", "7/12" and "07" are all 7.
    static func number(_ s: String) -> Int { Int(clean(s).prefix { $0.isASCII && $0.isNumber }) ?? 0 }

    static func read(_ path: String) throws -> Reading {
        guard let f = Pages(path) else { throw Fault("It couldn\u{2019}t be read: \(errnoText())") }
        guard f.size > 0 else { throw Fault("The file is empty") }
        guard let head = f.read(0, Int(min(f.size, 12))) else { throw Fault("The drive couldn\u{2019}t read it") }
        var r: Reading
        if tag(head, 0) == "fLaC" { r = try flac(f, 0) }
        else if tag(head, 4) == "ftyp" { r = try mp4(f) }
        else if tag(head, 0) == "RIFF" || tag(head, 0) == "RF64" { r = try wave(f) }
        else if tag(head, 0) == "FORM" { r = try aiff(f) }
        else if tag(head, 0) == "caff" { r = Reading(); r.song.codec = "CAF"; r.sound = 0..<f.size }
        else { r = try mp3(f, adts: SongKind.ending(path) == "aac") }
        if r.song.sound.isEmpty && !r.sound.isEmpty { r.song.sound = "\(r.song.codec):\(r.sound.upperBound - r.sound.lowerBound)" }
        return r
    }

    // MARK: FLAC

    static func flac(_ f: Pages, _ start: Int64) throws -> Reading {
        var r = Reading()
        r.song.codec = "FLAC"
        var at = start + 4
        var last = false, first = true
        while !last {
            guard let h = f.read(at, 4) else { throw Fault("The file is cut short") }
            last = h[0] & 0x80 != 0
            let kind = h[0] & 0x7F, size = be(h, 1, 3)
            at += 4
            guard at + Int64(size) <= f.size else { throw Fault("The file is cut short") }
            if first {
                guard kind == 0, size >= 34, let b = f.read(at, 34) else { throw Fault("The start of the file is damaged") }
                let rate = be(b, 10, 3) >> 4
                r.bits = (be(b, 12, 2) >> 4 & 31) + 1
                let samples = (Int(b[13]) & 15) << 32 | be(b, 14, 4)
                guard rate > 0 else { throw Fault("The start of the file is damaged") }
                r.song.seconds = Double(samples) / Double(rate)
                let print = b[18..<34]
                if print.contains(where: { $0 != 0 }) {
                    r.song.sound = "FLAC:" + print.map { String(format: "%02x", $0) }.joined() + ":\(samples)"
                    r.song.sure = true
                }
                first = false
            } else if kind == 4, size < 32 << 20, let b = f.read(at, size) {
                comments(b, &r.song)
            } else if kind == 6, r.picture == nil {
                let b = f.upTo(at, min(size, 4096))
                let mime = be(b, 4, 4), words = be(b, 8 + mime, 4), length = be(b, 28 + mime + words, 4)
                let from = 32 + mime + words
                if length > 0, from + length <= size { r.picture = (tag(b, 8, mime), at + Int64(from)..<at + Int64(from + length)); r.song.cover = true }
            }
            at += Int64(size)
        }
        guard at < f.size else { throw Fault("There is no music in the file") }
        r.sound = at..<f.size
        guard let sync = f.read(at, min(2, Int(f.size - at))), sync.count == 2, sync[0] == 0xFF, sync[1] & 0xFC == 0xF8 else { throw Fault("The music in the file is damaged") }
        return r
    }

    static func comments(_ b: [UInt8], _ song: inout Song) {
        var at = 4 + le(b, 0, 4)
        let count = le(b, at, 4)
        at += 4
        var all: [String: String] = [:]
        for _ in 0..<min(count, 10_000) {
            guard at + 4 <= b.count else { break }
            let n = le(b, at, 4)
            at += 4
            guard n >= 0, at + n <= b.count else { break }
            if n < 1 << 16, let eq = b[at..<at + n].firstIndex(of: 61) {
                let key = String(decoding: b[at..<eq], as: UTF8.self).uppercased()
                if all[key] == nil { all[key] = clean(String(decoding: b[(eq + 1)..<(at + n)], as: UTF8.self)) }
            } else if n > 1 << 16, String(decoding: b[at..<at + 22], as: UTF8.self).uppercased() == "METADATA_BLOCK_PICTURE" { song.cover = true }
            at += n
        }
        song.title = all["TITLE"] ?? ""
        song.artist = all["ARTIST"] ?? all["ALBUMARTIST"] ?? ""
        song.album = all["ALBUM"] ?? ""
        song.genre = all["GENRE"] ?? ""
        let track = all["TRACKNUMBER"] ?? all["TRACK"] ?? ""
        song.track = number(track)
        song.total = number(all["TRACKTOTAL"] ?? all["TOTALTRACKS"] ?? after(track))
        song.disc = number(all["DISCNUMBER"] ?? "")
    }

    // MARK: MP3 (and raw AAC)

    static func unsync(_ b: ArraySlice<UInt8>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(b.count)
        var before: UInt8 = 0
        for x in b {
            if before == 0xFF && x == 0 { before = 0; continue }
            out.append(x)
            before = x
        }
        return out
    }
    static func seven(_ b: [UInt8], _ at: Int) -> Int {
        guard at + 4 <= b.count else { return 0 }
        return b[at..<at + 4].reduce(0) { $0 << 7 | Int($1 & 0x7F) }
    }
    static func text(_ b: ArraySlice<UInt8>) -> String {
        guard let kind = b.first else { return "" }
        let body = Array(b.dropFirst())
        switch kind {
        case 1, 2:
            var big = kind == 2, from = 0
            if body.count >= 2, body[0] == 0xFF, body[1] == 0xFE { big = false; from = 2 }
            else if body.count >= 2, body[0] == 0xFE, body[1] == 0xFF { big = true; from = 2 }
            var units: [UInt16] = []
            var i = from
            while i + 1 < body.count {
                let u = big ? UInt16(body[i]) << 8 | UInt16(body[i + 1]) : UInt16(body[i + 1]) << 8 | UInt16(body[i])
                if u == 0 { break }
                units.append(u)
                i += 2
            }
            return clean(String(decoding: units, as: UTF16.self))
        case 3: return clean(String(decoding: body.prefix { $0 != 0 }, as: UTF8.self))
        default: return clean(tag(Array(body.prefix { $0 != 0 }), 0, body.prefix { $0 != 0 }.count))
        }
    }

    /// Reads the ID3 tag at `at` and returns where it ends.
    static func id3(_ f: Pages, _ at: Int64, _ r: inout Reading) -> Int64 {
        guard let h = f.read(at, 10), tag(h, 0, 3) == "ID3", h[3] >= 2, h[3] <= 4 else { return at }
        let size = seven(h, 6)
        let end = min(f.size, at + 10 + Int64(size) + (h[5] & 0x10 != 0 ? 10 : 0))
        let old = h[3] == 2, whole = h[5] & 0x80 != 0 && h[3] < 4
        func take(_ id: String, _ body: ArraySlice<UInt8>, _ place: Range<Int64>?) {
            switch id {
            case "TIT2", "TT2": if r.song.title.isEmpty { r.song.title = text(body) }
            case "TPE1", "TP1": if r.song.artist.isEmpty { r.song.artist = text(body) }
            case "TALB", "TAL": if r.song.album.isEmpty { r.song.album = text(body) }
            case "TCON", "TCO": if r.song.genre.isEmpty { r.song.genre = text(body) }
            case "TRCK", "TRK": if r.song.track == 0 { r.song.track = number(text(body)); r.song.total = number(after(text(body))) }
            case "TPOS", "TPA": if r.song.disc == nil { r.song.disc = number(text(body)) }
            case "APIC", "PIC":
                guard !r.song.cover, body.count > 8 else { return }
                r.song.cover = true
                let b = Array(body.prefix(2000))
                var i = 1, mime = ""
                if id == "PIC" { mime = tag(b, 1, 3).uppercased() == "PNG" ? "image/png" : "image/jpeg"; i = 4 }
                else { while i < b.count, b[i] != 0 { mime.unicodeScalars.append(Unicode.Scalar(b[i])); i += 1 }; i += 1 }
                i += 1      // what the picture is of
                if b[0] == 1 || b[0] == 2 { while i + 1 < b.count, b[i] != 0 || b[i + 1] != 0 { i += 2 }; i += 2 }
                else { while i < b.count, b[i] != 0 { i += 1 }; i += 1 }
                guard i < body.count else { return }
                if let place { r.picture = (mime, place.lowerBound + Int64(i)..<place.upperBound) }
                else { r.picture = (mime, 0..<0); r.pictureBytes = Array(body.dropFirst(i)) }
            default: break
            }
        }
        if whole {
            // The whole tag was packed to hide false starts. Unpack it all first.
            let b = unsync((f.read(at + 10, Int(min(Int64(size), f.size - at - 10, 64 << 20))) ?? [])[...])
            var i = h[5] & 0x40 != 0 && !old ? 4 + be(b, 0, 4) : 0
            while i + (old ? 6 : 10) <= b.count, b[i] != 0 {
                let n = old ? be(b, i + 3, 3) : be(b, i + 4, 4), from = i + (old ? 6 : 10)
                guard n > 0, from + n <= b.count else { break }
                take(tag(b, i, old ? 3 : 4), b[from..<from + n], nil)
                i = from + n
            }
            return end
        }
        var i = at + 10
        if h[5] & 0x40 != 0 && !old, let x = f.read(i, 4) { i += h[3] == 4 ? Int64(seven(x, 0)) : Int64(4 + be(x, 0, 4)) }
        let headSize = old ? 6 : 10
        while i + Int64(headSize) < end, let x = f.read(i, headSize), x[0] != 0 {
            var n = old ? be(x, 3, 3) : h[3] == 4 ? seven(x, 4) : be(x, 4, 4)
            // Some programs write version 4 sizes the old way.
            if h[3] == 4, n > 127, let y = f.read(i + 10 + Int64(n), 4), !(y[0] == 0 || y.allSatisfy { ($0 > 47 && $0 < 58) || ($0 > 64 && $0 < 91) }), i + 10 + Int64(be(x, 4, 4)) <= end { n = be(x, 4, 4) }
            let from = i + Int64(headSize)
            guard n > 0, from + Int64(n) <= end else { break }
            let id = tag(x, 0, old ? 3 : 4)
            if id == "APIC" || id == "PIC" || id.hasPrefix("T") && n < 1 << 16 {
                var skip = 0
                var packed = false
                if !old { if h[3] == 4 { packed = x[9] & 2 != 0; if x[9] & 1 != 0 { skip = 4 } } }
                let squeezed = !old && (h[3] == 4 ? x[9] & 0x0C != 0 : x[9] & 0xC0 != 0)
                if !squeezed, n > skip, let b = f.read(from + Int64(skip), packed && id == "APIC" ? n - skip : min(n - skip, 1 << 16)) {
                    if packed { take(id, unsync(b[...])[...], nil) } else { take(id, b[...], from + Int64(skip)..<from + Int64(n)) }
                } else if squeezed && id == "APIC" { r.song.cover = true }
            }
            i = from + Int64(n)
        }
        return end
    }

    static func mp3(_ f: Pages, adts: Bool) throws -> Reading {
        var r = Reading()
        r.song.codec = adts ? "AAC" : "MP3"
        var from: Int64 = 0
        while from < f.size { let next = id3(f, from, &r); if next == from { break }; from = next }
        if let h = f.read(from, 4), tag(h, 0) == "fLaC" { var x = try flac(f, from); if x.song.title.isEmpty { x.song.title = r.song.title }; return x }
        var to = f.size
        var old: [UInt8]?
        while true {                    // tags at the end, in any order
            if let b = f.read(to - 128, 3), tag(b, 0, 3) == "TAG", to - 128 >= from { old = f.read(to - 128, 128); to -= 128; continue }
            if let b = f.read(to - 32, 32), tag(b, 0, 8) == "APETAGEX" {
                let n = Int64(le(b, 12, 4)) + (b[23] & 0x80 != 0 ? 32 : 0)
                if n >= 32, to - n >= from { ape(f.upTo(to - n, Int(min(n, 16 << 20))), &r.song); to -= n; continue }
            }
            if let b = f.read(to - 15, 15), tag(b, 6, 9) == "LYRICS200", let n = Int(tag(b, 0, 6)), to - 15 - Int64(n) >= from { to -= 15 + Int64(n); continue }
            break
        }
        if let b = old {
            func field(_ at: Int, _ n: Int) -> String { clean(tag(Array(b[at..<at + n].prefix { $0 != 0 }), 0, b[at..<at + n].prefix { $0 != 0 }.count)) }
            if r.song.title.isEmpty { r.song.title = field(3, 30) }
            if r.song.artist.isEmpty { r.song.artist = field(33, 30) }
            if r.song.album.isEmpty { r.song.album = field(63, 30) }
            if r.song.track == 0, b[125] == 0 { r.song.track = Int(b[126]) }
            if r.song.genre.isEmpty, b[127] < 192 { r.song.genre = "(\(b[127]))" }
        }
        guard to > from else { throw Fault("There is no music in the file") }
        // Find where the sound starts: two frames in a row, so a stray pair of bytes isn't taken for one.
        // Nearly always it's right at the start, so look at a little first and only read more if it isn't there.
        var b: [UInt8] = [], i = 0
        for much in [16 << 10, 512 << 10] {
            b = f.upTo(from, Int(min(to - from, Int64(much))))
            i = 0
            while i + 6 <= b.count {
                if let n = frame(b, i, adts), from + Int64(i + n + 6) > to || frame(b, i + n, adts) != nil { break }
                i += 1
            }
            if i + 6 <= b.count || Int64(b.count) == to - from { break }
        }
        guard i + 6 <= b.count, let n = frame(b, i, adts) else {
            throw Fault(b.contains { $0 != 0 } ? "There is no music in it that can be recognised" : "The file is blank inside")
        }
        r.sound = from + Int64(i)..<to
        if !adts {
            // A count written by the encoder is best. Otherwise go by the speed of the first frame.
            let one = b[i + 1] >> 3 & 3 == 3
            let mono = b[i + 3] >> 6 == 3
            let info = i + 4 + (one ? (mono ? 17 : 32) : (mono ? 9 : 17))
            let rate = Double([44100, 48000, 32000][Int(b[i + 2] >> 2 & 3)]) / (one ? 1 : b[i + 1] >> 3 & 3 == 2 ? 2 : 4)
            let each = one ? 1152.0 : 576.0
            if ["Xing", "Info"].contains(tag(b, info)), be(b, info + 4, 4) & 3 == 3 {
                // The encoder also wrote how long the file should be.
                let should = Int64(be(b, info + 12, 4)), there = r.sound.upperBound - r.sound.lowerBound
                if should > there + there / 20, should < 1 << 31 { r.song.trouble = "It stops early: about \(Int(100 - 100 * there / should))% of it is missing" }
            }
            if ["Xing", "Info"].contains(tag(b, info)), be(b, info + 4, 4) & 1 != 0 { r.song.seconds = Double(be(b, info + 8, 4)) * each / rate }
            else if tag(b, i + 36) == "VBRI" { r.song.seconds = Double(be(b, i + 50, 4)) * each / rate }
            else { r.song.seconds = Double(to - r.sound.lowerBound) / Double(n) * each / rate }
        }
        return r
    }

    /// The length of the frame that starts here, or nil if none does.
    static func frame(_ b: [UInt8], _ i: Int, _ adts: Bool) -> Int? {
        guard i >= 0, i + 6 <= b.count, b[i] == 0xFF, b[i + 1] & 0xE0 == 0xE0 else { return nil }
        if adts {
            guard b[i + 1] & 0xF6 == 0xF0, b[i + 2] >> 2 & 15 < 13 else { return nil }
            let n = (Int(b[i + 3]) & 3) << 11 | Int(b[i + 4]) << 3 | Int(b[i + 5]) >> 5
            return n > 7 ? n : nil
        }
        let version = b[i + 1] >> 3 & 3, layer = b[i + 1] >> 1 & 3, speed = Int(b[i + 2] >> 4), rate = Int(b[i + 2] >> 2 & 3)
        guard version != 1, layer == 1, speed > 0, speed < 15, rate < 3 else { return nil }
        let one = version == 3
        let kbps = one ? [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320][speed] : [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160][speed]
        let hz = [44100, 48000, 32000][rate] / (one ? 1 : version == 2 ? 2 : 4)
        return (one ? 144_000 : 72_000) * kbps / hz + Int(b[i + 2] >> 1 & 1)
    }

    static func ape(_ b: [UInt8], _ song: inout Song) {
        var i = tag(b, 0, 8) == "APETAGEX" ? 32 : 0
        while i + 9 < b.count - 32 {
            let n = le(b, i, 4), kind = b[i + 4] >> 1 & 3
            var j = i + 8
            while j < b.count, b[j] != 0 { j += 1 }
            guard n >= 0, j + 1 + n <= b.count else { return }
            let key = tag(b, i + 8, j - i - 8).uppercased()
            if kind == 0, n < 1 << 16 {
                let value = clean(String(decoding: b[(j + 1)..<(j + 1 + n)], as: UTF8.self))
                switch key {
                case "TITLE": if song.title.isEmpty { song.title = value }
                case "ARTIST": if song.artist.isEmpty { song.artist = value }
                case "ALBUM": if song.album.isEmpty { song.album = value }
                case "GENRE": if song.genre.isEmpty { song.genre = value }
                case "TRACK": if song.track == 0 { song.track = number(value) }
                default: break
                }
            } else if key.hasPrefix("COVER ART") { song.cover = true }
            i = j + 1 + n
        }
    }

    // MARK: M4A

    struct Box { var type: String; var body: Int64; var end: Int64 }
    static func boxes(_ f: Pages, _ from: Int64, _ to: Int64) -> (all: [Box], short: Bool) {
        var out: [Box] = []
        var at = from
        while at + 8 <= to, out.count < 10_000, let h = f.read(at, 8) {
            var n = Int64(be(h, 0, 4)), head: Int64 = 8
            if n == 1, let x = f.read(at + 8, 8) { n = Int64(truncatingIfNeeded: be(x, 0, 8)); head = 16 }
            else if n == 0 { n = to - at }
            guard n >= head else { break }
            let type = tag(h, 4)
            guard n <= to - at else { out.append(Box(type: type, body: at + head, end: to)); return (out, true) }
            out.append(Box(type: type, body: at + head, end: at + n))
            at += n
        }
        return (out, false)
    }
    static func mp4(_ f: Pages) throws -> Reading {
        var r = Reading()
        r.song.codec = "AAC"
        let (top, short) = boxes(f, 0, f.size)
        if short, ["mdat", "moov"].contains(top.last?.type ?? "") { throw Fault("The file is cut short") }
        guard let moov = top.first(where: { $0.type == "moov" }) else { throw Fault("The part that says how to play it is missing") }
        let inside = boxes(f, moov.body, moov.end).all
        if let mvhd = inside.first(where: { $0.type == "mvhd" }) {
            let b = f.upTo(mvhd.body, 32), wide = b.first == 1
            let scale = be(b, wide ? 20 : 12, 4), length = wide ? be(b, 24, 8) : be(b, 16, 4)
            if scale > 0 { r.song.seconds = Double(length) / Double(scale) }
        }
        var sounds = false
        for trak in inside where trak.type == "trak" {
            guard let mdia = boxes(f, trak.body, trak.end).all.first(where: { $0.type == "mdia" }) else { continue }
            let media = boxes(f, mdia.body, mdia.end).all
            guard let hdlr = media.first(where: { $0.type == "hdlr" }), tag(f.upTo(hdlr.body, 12), 8) == "soun",
                  let minf = media.first(where: { $0.type == "minf" }), let stbl = boxes(f, minf.body, minf.end).all.first(where: { $0.type == "stbl" }),
                  let stsd = boxes(f, stbl.body, stbl.end).all.first(where: { $0.type == "stsd" }) else { continue }
            sounds = true
            let b = f.upTo(stsd.body, 256), type = tag(b, 12)
            if type == "alac" { r.song.codec = "ALAC"; r.bits = be(b, 26, 2); if tag(b, 48) == "alac" { r.bits = Int(b[61]) } }
            if type == "drms" { r.song.trouble = "It\u{2019}s copy-protected, so Mizzle Audio can\u{2019}t play it" }
            break
        }
        guard sounds else { throw Fault("There is no music in the file") }
        let sound = top.filter { $0.type == "mdat" }.max { $0.end - $0.body < $1.end - $1.body }
        guard let sound, sound.end > sound.body else { throw Fault("There is no music in the file") }
        r.sound = sound.body..<sound.end
        if let udta = inside.first(where: { $0.type == "udta" }), let meta = boxes(f, udta.body, udta.end).all.first(where: { $0.type == "meta" }) {
            let skip: Int64 = tag(f.upTo(meta.body, 12), 4) == "hdlr" ? 0 : 4
            if let ilst = boxes(f, meta.body + skip, meta.end).all.first(where: { $0.type == "ilst" }) {
                for item in boxes(f, ilst.body, ilst.end).all {
                    guard let data = boxes(f, item.body, item.end).all.first(where: { $0.type == "data" }), data.end - data.body > 8 else { continue }
                    let at = data.body + 8
                    func words() -> String { clean(String(decoding: f.upTo(at, Int(min(data.end - at, 1 << 16))), as: UTF8.self)) }
                    switch item.type {
                    case "\u{A9}nam": r.song.title = words()
                    case "\u{A9}ART": r.song.artist = words()
                    case "aART": if r.song.artist.isEmpty { r.song.artist = words() }
                    case "\u{A9}alb": r.song.album = words()
                    case "\u{A9}gen": r.song.genre = words()
                    case "gnre": if r.song.genre.isEmpty { r.song.genre = "(\(be(f.upTo(at, 2), 0, 2) - 1))" }
                    case "trkn": r.song.track = be(f.upTo(at, 6), 2, 2); r.song.total = be(f.upTo(at, 6), 4, 2)
                    case "disk": r.song.disc = be(f.upTo(at, 4), 2, 2)
                    case "covr":
                        r.song.cover = true
                        let png = f.upTo(at, 4) == [0x89, 0x50, 0x4E, 0x47]
                        r.picture = (png ? "image/png" : "image/jpeg", at..<data.end)
                    default: break
                    }
                }
            }
        }
        return r
    }

    // MARK: WAV and AIFF

    static func wave(_ f: Pages) throws -> Reading {
        var r = Reading()
        r.song.codec = "WAV"
        var at: Int64 = 12, speed = 0, big: Int64?
        while at + 8 <= f.size, let h = f.read(at, 8) {
            let type = tag(h, 0), body = at + 8
            var n = Int64(le(h, 4, 4))
            if type == "ds64" { big = Int64(truncatingIfNeeded: le(f.upTo(body, 24), 8, 8)) }
            if type == "data" {
                if n == 0xFFFF_FFFF { n = big ?? f.size - body }
                if n == 0 && f.size - body > 1 << 16 { n = f.size - body }    // a recorder that never finished its paperwork
                guard n <= f.size - body else { throw Fault("The file is cut short") }
                r.sound = body..<body + n
            } else if type == "fmt " { let b = f.upTo(body, 16); speed = le(b, 8, 4); r.bits = le(b, 14, 2) }
            else if type.lowercased() == "id3 " { _ = id3(f, body, &r) }
            else if type == "LIST", n < 1 << 20 {
                let b = f.upTo(body, Int(n))
                if tag(b, 0) == "INFO" {
                    var i = 4
                    while i + 8 <= b.count {
                        let m = le(b, i + 4, 4)
                        guard i + 8 + m <= b.count else { break }
                        let value = clean(String(decoding: b[(i + 8)..<(i + 8 + m)], as: UTF8.self))
                        switch tag(b, i) {
                        case "INAM": if r.song.title.isEmpty { r.song.title = value }
                        case "IART": if r.song.artist.isEmpty { r.song.artist = value }
                        case "IPRD": if r.song.album.isEmpty { r.song.album = value }
                        case "IGNR": if r.song.genre.isEmpty { r.song.genre = value }
                        case "ITRK", "IPRT": if r.song.track == 0 { r.song.track = number(value) }
                        default: break
                        }
                        i += 8 + m + m % 2
                    }
                }
            }
            at = body + n + n % 2
        }
        guard speed > 0 else { throw Fault("The start of the file is damaged") }
        guard !r.sound.isEmpty else { throw Fault("There is no music in the file") }
        r.song.seconds = Double(r.sound.upperBound - r.sound.lowerBound) / Double(speed)
        return r
    }

    static func aiff(_ f: Pages) throws -> Reading {
        var r = Reading()
        r.song.codec = "AIFF"
        var at: Int64 = 12
        while at + 8 <= f.size, let h = f.read(at, 8) {
            let type = tag(h, 0), body = at + 8, n = Int64(be(h, 4, 4))
            if type == "COMM" {
                let b = f.upTo(body, 18), frames = be(b, 2, 4)
                r.bits = be(b, 6, 2)
                // The sample rate is an 80-bit number.
                let power = (be(b, 8, 2) & 0x7FFF) - 16383
                let rate = power >= 0 && power < 31 ? Double(be(b, 10, 4)) / pow(2, Double(31 - power)) : 0
                guard rate > 0 else { throw Fault("The start of the file is damaged") }
                r.song.seconds = Double(frames) / rate
            } else if type == "SSND" {
                guard n <= f.size - body else { throw Fault("The file is cut short") }
                r.sound = body..<body + n
            } else if type == "ID3 " { _ = id3(f, body, &r) }
            else if type == "NAME", r.song.title.isEmpty { r.song.title = clean(String(decoding: f.upTo(body, Int(min(n, 1000))), as: UTF8.self)) }
            else if type == "AUTH", r.song.artist.isEmpty { r.song.artist = clean(String(decoding: f.upTo(body, Int(min(n, 1000))), as: UTF8.self)) }
            at = body + n + n % 2
        }
        guard !r.sound.isEmpty, r.song.seconds > 0 else { throw Fault("There is no music in the file") }
        return r
    }

    // MARK: Fingerprint

    /// Reads all of the music and nothing else, so two files with different tags but the same sound match. nil if it can't be read.
    static func fingerprint(_ path: String, stop: () -> Bool = { false }) -> String? {
        guard let r = try? read(path), let f = Pages(path) else { return nil }
        var hash = SHA256()
        var at = r.sound.lowerBound
        while at < r.sound.upperBound {
            if stop() { return nil }
            guard let b = f.read(at, Int(min(1 << 20, r.sound.upperBound - at))) else { return nil }
            hash.update(data: Data(b))
            at += Int64(b.count)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func picture(_ path: String) -> (type: String, bytes: [UInt8])? {
        guard let r = try? read(path), let p = r.picture else { return nil }
        if let b = r.pictureBytes { return (p.type, b) }
        guard p.bytes.count < 16 << 20, let b = Pages(path)?.read(p.bytes.lowerBound, p.bytes.count) else { return nil }
        return (p.type, b)
    }
}
