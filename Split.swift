// Split.swift: turns a disc kept as one long file into one FLAC per song. The long file and its .cue are never touched.
// Every new song is read back and compared with the original, sample by sample, before the folder gets its name.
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

/// Music as whole numbers, one list for each channel.
protocol Samples: AnyObject {
    var rate: Int { get }
    var channels: Int { get }
    var bits: Int { get }           // 16 or 24
    var count: Int { get }
    func read(_ at: Int, _ n: Int) throws -> [[Int32]]
}

enum Splitter {
    static func folder(for song: String) -> String { Rules.split(song, isFolder: false).stem + " (split)" }

    struct Piece: Equatable { var name: String; var from: Int; var to: Int; var tags: [(String, String)]
        static func == (a: Piece, b: Piece) -> Bool { a.name == b.name && a.from == b.from && a.to == b.to } }

    static func plan(_ sheet: CueSheet, rate: Int, count: Int) throws -> [Piece] {
        var used = Set<String>()
        var out: [Piece] = []
        for (i, t) in sheet.tracks.enumerated() {
            // Anything before the first song stays with it, so no sound is lost.
            let from = i == 0 ? 0 : t.start * rate / 75
            let to = i + 1 < sheet.tracks.count ? sheet.tracks[i + 1].start * rate / 75 : count
            guard from < to, to <= count else { throw Fault("The .cue sheet doesn\u{2019}t fit the music, so nothing was made.") }
            let title = t.title.isEmpty ? "Track \(t.number)" : t.title
            var name = Rules.propose(String(format: "%02d ", t.number) + title.replacingOccurrences(of: "/", with: "-") + ".flac", isFolder: false).name
            while name.utf8.count > 240 { name = Rules.shorten(name, isFolder: false, by: 10) ?? String(format: "%02d.flac", t.number) }
            name = Rules.numbered(name, isFolder: false, avoiding: used)
            used.insert(Rules.key(name))
            var tags = [("TITLE", title), ("ARTIST", t.artist.isEmpty ? sheet.artist : t.artist), ("ALBUM", sheet.album), ("ALBUMARTIST", sheet.artist),
                        ("TRACKNUMBER", "\(t.number)"), ("TRACKTOTAL", "\(sheet.tracks.count)"), ("DATE", sheet.year), ("GENRE", sheet.genre), ("DISCNUMBER", sheet.disc)]
            tags.removeAll { $0.1.isEmpty }
            out.append(Piece(name: name, from: from, to: to, tags: tags))
        }
        return out
    }

    /// `open` gives the samples in a file. On the Mac that's macOS's own decoder, for the original and for checking.
    static func split(_ album: LongAlbum, root: String, picture: (type: String, bytes: [UInt8])?, open: (String) throws -> Samples,
                      progress: (Double) -> Void = { _ in }, stop: () -> Bool = { false }) throws -> String {
        let source = Looker.full(root, album.song.path), target = Looker.full(root, folder(for: album.song.path))
        guard kindOnDisk(target) == nil else { throw Fault("There is already a folder called \u{201C}\((target as NSString).lastPathComponent)\u{201D}.") }
        // One reading for writing and another for checking. Both run straight through from start to end.
        let music = try open(source), proof = try open(source)
        guard music.bits == 16 || music.bits == 24, (1...8).contains(music.channels) else { throw Fault("Its sound is in a form that can\u{2019}t be kept exactly, so Librarian leaves it alone.") }
        var sheet = album.sheet
        if sheet.album.isEmpty { sheet.album = album.song.album }
        if sheet.artist.isEmpty { sheet.artist = album.song.artist }
        if sheet.genre.isEmpty, !album.song.genre.hasPrefix("(") { sheet.genre = album.song.genre }
        let pieces = try plan(sheet, rate: music.rate, count: music.count)
        // Work in a folder of our own, and only give it its proper name when all of it is right.
        let work = target + " being made"
        guard mkdir(work, 0o755) == 0 else { throw Fault("The new folder couldn\u{2019}t be made: \(errnoText())") }
        var made: [String] = []
        func tidy() { for m in made { unlink(m) }; rmdir(work) }        // only files made here, and only an empty folder
        do {
            for piece in pieces {
                let path = work + "/" + piece.name
                guard kindOnDisk(path) == nil else { throw Fault("\u{201C}\(piece.name)\u{201D} is already there.") }
                made.append(path)
                try FlacWriter.write(path, music, piece.from..<piece.to, tags: piece.tags, picture: picture, stop: stop) { progress((Double($0) * 0.7 + Double(piece.from)) / Double(music.count)) }
                let copy = try open(path)
                guard copy.count == piece.to - piece.from, copy.rate == music.rate, copy.channels == music.channels, copy.bits == music.bits else { throw Fault("\u{201C}\(piece.name)\u{201D} didn\u{2019}t come out the same, so nothing was kept.") }
                var at = 0
                while at < copy.count {
                    if stop() { throw CancellationError() }
                    let n = min(1 << 16, copy.count - at)
                    guard try copy.read(at, n) == proof.read(piece.from + at, n) else { throw Fault("\u{201C}\(piece.name)\u{201D} didn\u{2019}t come out the same, so nothing was kept.") }
                    at += n
                }
                progress(Double(piece.to) / Double(music.count))
            }
            try renameItem(parent: (target as NSString).deletingLastPathComponent, from: (work as NSString).lastPathComponent, to: (target as NSString).lastPathComponent)
        } catch { tidy(); throw (error as? RenameError).map { Fault($0.message) } ?? error }
        return folder(for: album.song.path)
    }
}

/// Writes FLAC, which keeps every sample exactly.
enum FlacWriter {
    static let block = 4096

    static func write(_ path: String, _ music: Samples, _ range: Range<Int>, tags: [(String, String)], picture: (type: String, bytes: [UInt8])?,
                      stop: () -> Bool = { false }, progress: (Int) -> Void = { _ in }) throws {
        let out = create(path)
        guard out >= 0 else { throw Fault("A new song couldn\u{2019}t be written: \(errnoText())") }
        defer { close(out) }
        func put(_ b: [UInt8]) throws {
            var at = 0
            while at < b.count {
                let n = b.withUnsafeBytes { send(out, $0.baseAddress! + at, b.count - at) }
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Fault(errno == ENOSPC ? "The drive is full." : "A new song couldn\u{2019}t be written: \(errnoText())") }
                at += n
            }
        }
        var head: [UInt8] = Array("fLaC".utf8) + [0, 0, 0, 34] + [UInt8](repeating: 0, count: 34)
        var words: [UInt8] = []
        func le(_ n: Int) -> [UInt8] { (0..<4).map { UInt8(n >> (8 * $0) & 255) } }
        func be(_ n: Int) -> [UInt8] { (0..<4).map { UInt8(n >> (24 - 8 * $0) & 255) } }
        let maker = Array("Mizzle Librarian".utf8)
        words += le(maker.count) + maker + le(tags.count)
        for (k, v) in tags { let b = Array((k + "=" + v).utf8); words += le(b.count) + b }
        let pic = picture.flatMap { $0.bytes.isEmpty || $0.bytes.count > 15 << 20 ? nil : $0 }
        head += [pic == nil ? 0x84 : 4] + be(words.count).dropFirst() + words
        if let pic {
            let type = Array((pic.type.contains("/") ? pic.type : "image/jpeg").utf8)
            let body = be(3) + be(type.count) + type + be(0) + be(0) + be(0) + be(0) + be(0) + be(pic.bytes.count) + pic.bytes
            head += [0x86] + be(body.count).dropFirst() + body
        }
        try put(head)
        var md5 = Insecure.MD5()
        let width = music.bits / 8
        var at = range.lowerBound, number = 0, least = Int.max, most = 0
        while at < range.upperBound {
            if stop() { throw CancellationError() }
            // Many blocks at a time, so a slow drive isn't asked for tiny pieces.
            let big = try music.read(at, min(block * 32, range.upperBound - at))
            guard big.count == music.channels, let n = big.first?.count, n > 0, big.allSatisfy({ $0.count == n }) else { throw Fault("The long file couldn\u{2019}t be read all the way through.") }
            var raw = [UInt8](repeating: 0, count: n * width * big.count)
            var p = 0
            for i in 0..<n { for c in big { let v = c[i]; for k in 0..<width { raw[p] = UInt8(truncatingIfNeeded: v >> Int32(8 * k)); p += 1 } } }
            md5.update(data: Data(raw))
            var i = 0
            while i < n {
                let m = min(block, n - i)
                let f = frame(big.map { Array($0[i..<i + m]) }, music.bits, number)
                try put(f)
                least = min(least, f.count); most = max(most, f.count)
                number += 1
                i += m
            }
            at += n
            progress(at - range.lowerBound)
        }
        let total = range.count
        var info = Bits()
        info.put(block, 16); info.put(block, 16); info.put(least, 24); info.put(most, 24)
        info.put(music.rate, 20); info.put(music.channels - 1, 3); info.put(music.bits - 1, 5); info.put(total >> 18, 18); info.put(total & 0x3FFFF, 18)
        let start = info.bytes + Array(md5.finalize())
        guard start.count == 34, start.withUnsafeBytes({ pwrite(out, $0.baseAddress!, 34, 8) }) == 34, fsync(out) == 0 else { throw Fault("A new song couldn\u{2019}t be finished: \(errnoText())") }
    }
    /// Never replaces anything.
    private static func create(_ path: String) -> Int32 { open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644) }

    struct Bits {
        var bytes: [UInt8] = []
        private var hold: UInt64 = 0, held = 0
        mutating func put(_ value: Int, _ n: Int) {
            guard n > 0 else { return }
            hold = hold << UInt64(n) | UInt64(truncatingIfNeeded: value) & (1 << UInt64(n) - 1)
            held += n
            while held >= 8 { held -= 8; bytes.append(UInt8(truncatingIfNeeded: hold >> UInt64(held))) }
        }
        mutating func unary(_ zeros: Int) { var z = zeros; while z > 24 { put(0, 24); z -= 24 }; put(1, z + 1) }
        mutating func fill() { if held > 0 { put(0, 8 - held) } }
    }

    static func frame(_ music: [[Int32]], _ bits: Int, _ number: Int) -> [UInt8] {
        let n = music[0].count
        var b = Bits()
        b.put(0xFFF8, 16)
        b.put(n == block ? 12 : 7, 4)           // 4,096 samples, or the length written below
        b.put(0, 4)                             // the rate is at the start of the file
        // Two channels are often nearly alike, so storing the difference takes less room.
        var kinds = music.map { (samples: $0.map(Int64.init), bits: bits) }
        var layout = music.count - 1
        if music.count == 2 {
            let l = kinds[0].samples, r = kinds[1].samples
            var side = [Int64](repeating: 0, count: n), mid = side
            for i in 0..<n { side[i] = l[i] - r[i]; mid[i] = (l[i] + r[i]) >> 1 }
            let costs = [l, r, mid, side].map { best($0).cost }
            let options = [(costs[0] + costs[1], 1), (costs[0] + costs[3], 8), (costs[3] + costs[1], 9), (costs[2] + costs[3], 10)]
            layout = options.min { $0.0 < $1.0 }!.1
            if layout == 8 { kinds = [(l, bits), (side, bits + 1)] }
            if layout == 9 { kinds = [(side, bits + 1), (r, bits)] }
            if layout == 10 { kinds = [(mid, bits), (side, bits + 1)] }
        }
        b.put(layout, 4)
        b.put(0, 4)                             // so is the size of a sample
        if number < 0x80 { b.put(number, 8) }
        else {
            var more = 1
            while number >> (6 * more + 6 - more) > 0 { more += 1 }
            b.put((0xFF << (7 - more) & 0xFF) | number >> (6 * more), 8)
            for k in stride(from: more - 1, through: 0, by: -1) { b.put(0x80 | number >> (6 * k) & 0x3F, 8) }
        }
        if n != block { b.put(n - 1, 16) }
        b.put(Int(crc8(b.bytes)), 8)
        for k in kinds { part(k.samples, k.bits, &b) }
        b.fill()
        b.put(Int(crc16(b.bytes)), 16)
        return b.bytes
    }

    private static func differences(_ s: [Int64], _ order: Int) -> [Int64] {
        var d = s
        for k in 0..<order { var i = d.count - 1; while i > k { d[i] -= d[i - 1]; i -= 1 } }
        return d
    }
    /// The best of the five ways FLAC has for guessing the next sample from the last few.
    private static func best(_ s: [Int64]) -> (order: Int, cost: Double) {
        var sums = [Double](repeating: 0, count: 5)
        var a: Int64 = 0, b: Int64 = 0, c: Int64 = 0, d: Int64 = 0
        for (i, x) in s.enumerated() {
            let e1 = x - a, e2 = e1 - b, e3 = e2 - c, e4 = e3 - d
            if i >= 4 { sums[0] += Double(abs(x)); sums[1] += Double(abs(e1)); sums[2] += Double(abs(e2)); sums[3] += Double(abs(e3)); sums[4] += Double(abs(e4)) }
            a = x; b = e1; c = e2; d = e3
        }
        let order = s.count < 5 ? 0 : sums.indices.min { sums[$0] < sums[$1] }!
        return (order, Double(s.count) * log2(1 + sums[order] / Double(max(1, s.count))))
    }

    private static func part(_ s: [Int64], _ bits: Int, _ b: inout Bits) {
        if s.allSatisfy({ $0 == s[0] }) { b.put(0, 8); b.put(Int(s[0]), bits); return }
        let order = best(s).order
        let d = differences(s, order)
        let z = d.map { UInt64(bitPattern: $0 << 1 ^ $0 >> 63) }
        // Cut the block into as many pieces as pays, each with its own setting.
        var chosen: (parts: Int, ks: [Int], cost: Int)?
        for parts in 0...6 where s.count % (1 << parts) == 0 && s.count >> parts > order {
            let size = s.count >> parts
            var ks: [Int] = [], cost = 0
            for p in 0..<(1 << parts) {
                let r = max(p * size, order)..<(p + 1) * size
                var sum: UInt64 = 0
                for i in r { sum += z[i] }
                var k = 0
                while k < 29, UInt64(r.count) << UInt64(k + 1) < sum { k += 1 }
                func price(_ k: Int) -> Int { var t = r.count * (k + 1); for i in r { t += Int(z[i] >> UInt64(k)) }; return t }
                var here = price(k)
                if k > 0 { let down = price(k - 1); if down < here { here = down; k -= 1 } }
                ks.append(k); cost += here + 5
            }
            if chosen == nil || cost < chosen!.cost { chosen = (parts, ks, cost) }
        }
        guard let c = chosen, c.cost + order * bits < s.count * bits else {
            b.put(2, 8)                         // noise: stored as it is
            for x in s { b.put(Int(x), bits) }
            return
        }
        b.put((8 | order) << 1, 8)
        for i in 0..<order { b.put(Int(s[i]), bits) }
        b.put(1, 2); b.put(c.parts, 4)
        let size = s.count >> c.parts
        for (p, k) in c.ks.enumerated() {
            b.put(k, 5)
            for i in max(p * size, order)..<(p + 1) * size { b.unary(Int(z[i] >> UInt64(k))); b.put(Int(z[i] & (1 << UInt64(k) - 1)), k) }
        }
    }

    private static let table8: [UInt8] = (0..<256).map { var c = UInt8($0); for _ in 0..<8 { c = c & 0x80 != 0 ? c << 1 ^ 7 : c << 1 }; return c }
    private static let table16: [UInt16] = (0..<256).map { var c = UInt16($0) << 8; for _ in 0..<8 { c = c & 0x8000 != 0 ? c << 1 ^ 0x8005 : c << 1 }; return c }
    static func crc8(_ b: [UInt8]) -> UInt8 { b.reduce(0) { table8[Int($0 ^ $1)] } }
    static func crc16(_ b: [UInt8]) -> UInt16 { b.reduce(0) { $0 << 8 ^ table16[Int($0 >> 8) ^ Int($1)] } }
}
private func send(_ f: Int32, _ p: UnsafeRawPointer, _ n: Int) -> Int { write(f, p, n) }
