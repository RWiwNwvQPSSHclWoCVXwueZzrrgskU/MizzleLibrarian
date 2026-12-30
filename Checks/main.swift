// Tests for the parts with no window. Run with: bash check.sh
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

var passed = 0
func check(_ ok: Bool, _ what: String) { if ok { passed += 1; print("PASS  \(what)") } else { print("FAIL  \(what)"); exit(1) } }
let fm = FileManager.default
let T = NSTemporaryDirectory() + "librarian-check-\(getpid())"
try? fm.removeItem(atPath: T)
try fm.createDirectory(atPath: T, withIntermediateDirectories: true)
func folder(_ p: String) { try! fm.createDirectory(atPath: T + "/" + p, withIntermediateDirectories: true) }
func put(_ p: String, _ d: Data) { folder((p as NSString).deletingLastPathComponent); fm.createFile(atPath: T + "/" + p, contents: d) }
let sleeve = Array("\u{89}PNG picture".unicodeScalars.map { UInt8($0.value) })

/// Made-up music.
final class Tune: Samples {
    let rate, channels, bits, count: Int
    let seed: Int
    init(_ count: Int, rate: Int = 44100, channels: Int = 2, bits: Int = 16, seed: Int = 1) { self.count = count; self.rate = rate; self.channels = channels; self.bits = bits; self.seed = seed }
    func at(_ i: Int, _ c: Int) -> Int32 {
        let top = Double(1 << (bits - 1)) - 1, t = Double(i) / Double(rate)
        if (i / 30000) % 5 == 4 { return 0 }                                         // silence
        if (i / 30000) % 5 == 3 { var h = UInt64(i &* 31 &+ c &+ seed) &* 0x9E3779B97F4A7C15; h ^= h >> 29; h = h &* 0xBF58476D1CE4E5B9; return Int32(truncatingIfNeeded: Int64(h >> 32) % Int64(top)) * (h & 1 == 0 ? 1 : -1) }     // noise
        if (i / 30000) % 5 == 2 && i % 700 < 300 { return i % 2 == 0 ? Int32(top) : Int32(-top - 1) }        // as loud as it goes
        return Int32(top * (0.4 * sin(2 * .pi * (220 + Double(seed)) * t) + 0.3 * sin(2 * .pi * (331 + Double(c)) * t)))
    }
    func read(_ a: Int, _ n: Int) throws -> [[Int32]] { (0..<channels).map { c in (a..<min(count, a + n)).map { at($0, c) } } }
}
func flac(_ p: String, _ t: Samples, _ tags: [(String, String)] = [], picture: Bool = false) { folder((p as NSString).deletingLastPathComponent); try! FlacWriter.write(T + "/" + p, t, 0..<t.count, tags: tags, picture: picture ? ("image/png", sleeve) : nil) }
func song(_ p: String) -> Song { try! Reader.read(T + "/" + p).song }
func fault(_ p: String) -> String? { do { return try Reader.read(T + "/" + p).song.trouble } catch { return (error as? Fault)?.text } }
func look(_ known: [Song] = [], opens: @escaping @Sendable (String) -> String? = { _ in nil }) -> Look { Looker.look(T, known: Dictionary(uniqueKeysWithValues: known.map { ($0.path, $0) }), opens: opens) }
func clear() { for n in try! fm.contentsOfDirectory(atPath: T) { try! fm.removeItem(atPath: T + "/" + n) } }

// Reading
flac("a.flac", Tune(100_000), [("Title", "Caf\u{E9}"), ("ARTIST", "Enya"), ("ALBUM", "Watermark"), ("TRACKNUMBER", "03/12"), ("GENRE", "New Age")], picture: true)
let a = song("a.flac")
check(a.title == "Caf\u{E9}" && a.artist == "Enya" && a.album == "Watermark" && a.track == 3 && a.genre == "New Age" && a.cover && a.codec == "FLAC" && abs(a.seconds - 2.2676) < 0.01 && a.sure, "Reads a FLAC")
check(Reader.picture(T + "/a.flac")?.bytes == sleeve, "And its picture")
let whole = try Data(contentsOf: URL(fileURLWithPath: T + "/a.flac"))
put("empty.mp3", Data()); put("short.flac", whole.prefix(60)); put("blank.mp3", Data(count: 50_000)); put("text.mp3", Data("This is only writing. ".utf8) + Data(repeating: 65, count: 5000))
check(fault("empty.mp3") == "The file is empty" && fault("short.flac")?.contains("cut short") == true && fault("blank.mp3")?.contains("blank") == true && fault("text.mp3") != nil, "Notices files with nothing to play")
put("head.m4a", Data([0, 0, 0, 16]) + Data("ftypM4A ".utf8) + Data([0, 0, 0, 0, 0, 1, 0, 0]) + Data("mdat".utf8) + Data(count: 100))
check(fault("head.m4a")?.contains("cut short") == true, "And an M4A that stops half way")
clear()

// Looking
flac("Enya/Watermark/01.flac", Tune(50_000, seed: 1), [("TITLE", "One"), ("ALBUM", "Watermark"), ("ARTIST", "Enya"), ("TRACKNUMBER", "1"), ("GENRE", "New Age")])
flac("Enya/Watermark/02.flac", Tune(60_000, seed: 2), [("TITLE", "Two"), ("ALBUM", "Watermark"), ("ARTIST", "Enya")])
flac("Enya/Bare/x.flac", Tune(20_000, seed: 3))
put("Enya/Watermark/cover.jpg", Data([1])); put(".hidden/no.mp3", Data([1])); put("Enya/._01.flac", Data([1])); put("Thing.app/no.mp3", Data([1])); put("bad.mp3", Data())
var l = look()
check(l.songs.map(\.path) == ["Enya/Bare/x.flac", "Enya/Watermark/01.flac", "Enya/Watermark/02.flac", "bad.mp3"] && !l.lost && !l.stopped, "Finds the songs and nothing else")
check(l.songs[3].trouble == "The file is empty" && l.songs[0].trouble == nil, "Lists the one that won\u{2019}t open")
check(look(l.songs, opens: { _ in "opened" }).songs.filter { $0.trouble == "opened" }.isEmpty, "Doesn\u{2019}t open unchanged songs again")
check(look(opens: { $0.hasSuffix("x.flac") ? "macOS can\u{2019}t open it" : nil }).songs[0].trouble != nil, "Asks macOS as well")
check(Looker.look(T + "/none", known: [:], opens: { _ in nil }).lost, "Says when the drive isn\u{2019}t there")
check(Looker.look(T, known: [:], opens: { _ in nil }, stop: { true }).stopped, "Can be stopped")

// Missing details
func gaps(_ d: Detail) -> [String] { Gaps.find(d, l.songs, pictures: l.pictures).flatMap(\.songs) }
check(gaps(.cover) == ["Enya/Bare/x.flac"], "A picture beside the songs counts as a cover")
check(gaps(.track) == ["Enya/Bare/x.flac", "Enya/Watermark/02.flac"] && gaps(.album) == ["Enya/Bare/x.flac"] && gaps(.genre).count == 2 && gaps(.title) == ["Enya/Bare/x.flac"] && gaps(.artist).count == 1, "Finds missing track numbers and names")

// What's changed
let memory = URL(fileURLWithPath: T + "-memory")
try Memory(root: T, songs: l.songs).save(in: memory)
check(Memory.load(T, in: memory)?.songs == l.songs && Memory.load(T + "/Enya", in: memory) == nil, "Remembers what it saw, for each folder")
check(Memory.compare(l.songs, look()).0.nothing, "Nothing changed")
let was = l.songs
try fm.removeItem(atPath: T + "/bad.mp3"); rename(T + "/Enya/Bare/x.flac", T + "/Enya/Bare/y.flac")
flac("New/n.flac", Tune(10_000, seed: 9)); flac("Enya/Watermark/02.flac.tmp", Tune(61_000, seed: 2)); rename(T + "/Enya/Watermark/02.flac.tmp", T + "/Enya/Watermark/02.flac")
let c = Memory.compare(was, look()).0
check(c.gone == ["bad.mp3"] && c.new == ["New/n.flac"] && c.moved == [Move(from: "Enya/Bare/x.flac", to: "Enya/Bare/y.flac")] && c.edited == ["Enya/Watermark/02.flac"] && c.before == 4 && c.after == 4, "Says which song went, which is new, and which only moved")
var locked = look(); locked.songs.removeAll { $0.path.hasPrefix("Enya/") }; locked.unreadable = ["Enya"]
let half = Memory.compare(was, locked)
check(half.0.gone == ["bad.mp3"] && half.carried.count == 3, "A folder that can\u{2019}t be opened isn\u{2019}t called lost")
clear()

// Doubles
for i in 1...3 {
    flac("A/Album/0\(i).flac", Tune(20_000 + i, seed: i), [("ALBUM", "Album")])
    flac("B/Album again/\(i).flac", Tune(20_000 + i, seed: i), [("ALBUM", "Other tags"), ("TITLE", "Changed")], picture: true)
    flac("C/Album remaster/\(i).flac", Tune(20_000 + i, seed: i + 20), [("ALBUM", "Album")])
}
flac("Best of/1.flac", Tune(20_001, seed: 1), [("ALBUM", "Best of")]); flac("Best of/2.flac", Tune(9_000, seed: 40), [("ALBUM", "Best of")])
flac("Loose/Song.flac", Tune(8_000, seed: 50)); flac("Loose/Song 1.flac", Tune(8_000, seed: 50))
put("B/Album again/cover.jpg", Data([1]))
l = look()
let print1 = { (s: Song) in Reader.fingerprint(T + "/" + s.path) }
let d = Doubles.find(l.songs, fingerprint: print1)
check(d.doubles.count == 2, "Finds the doubles and leaves the remaster and the best-of alone")
let pair = d.doubles.first { !$0.loose }!, single = d.doubles.first { $0.loose }!
check(pair.keep == "A/Album" && pair.extra == "B/Album again" && pair.songs == ["B/Album again/1.flac", "B/Album again/2.flac", "B/Album again/3.flac"] && pair.twins == ["A/Album/01.flac", "A/Album/02.flac", "A/Album/03.flac"], "Different tags don\u{2019}t hide a double")
check(single.keep == "Loose/Song.flac" && single.extra == "Loose/Song 1.flac" && d.shared == 1, "Keeps the plain name, and only counts songs shared by two albums")
let by = Dictionary(uniqueKeysWithValues: l.songs.map { ($0.path, $0) })
check(Doubles.stillTrue(pair, root: T, songs: by) == nil && Doubles.stillTrue(single, root: T, songs: by) == nil, "Checked again before anything goes")
check(Doubles.discard(pair, root: T) == Discard(paths: ["B/Album again"], folder: true, others: 1) && Doubles.discard(single, root: T) == Discard(paths: ["Loose/Song 1.flac"], folder: false, others: 0), "A folder of doubles goes as a whole")
put("B/Album again/bonus.ogg", Data([1]))
check(Doubles.discard(pair, root: T) == Discard(paths: pair.songs, folder: false, others: 0), "But not if something else is in it")
flac("A/Album/02.flac.tmp", Tune(20_002, seed: 77)); rename(T + "/A/Album/02.flac.tmp", T + "/A/Album/02.flac")
check(Doubles.stillTrue(pair, root: T, songs: by) != nil, "Refuses when the one to keep has changed")
try fm.removeItem(atPath: T + "/A/Album/01.flac"); check(Doubles.stillTrue(pair, root: T, songs: by) != nil, "Refuses when the one to keep has gone")
try fm.removeItem(atPath: T + "/Loose/Song 1.flac"); link(T + "/Loose/Song.flac", T + "/Loose/Song 1.flac")
check(Doubles.stillTrue(single, root: T, songs: by) != nil, "Refuses two names for one file")
clear()

// Missing tracks
func tracks(_ folder: String, _ numbers: [Int], album: String = "Album", disc: Int = 0, total: Int = 0) -> [Song] {
    numbers.map { n in var s = Song(); s.path = "\(folder)/\(disc)-\(n) x.mp3"; s.album = album; s.artist = "Me"; s.track = n; s.disc = disc; s.total = total; return s }
}
func holes(_ s: [Song]) -> [String] { Holes.find(s).map { ($0.disc > 0 ? "d\($0.disc) " : "") + $0.words } }
check(holes(tracks("A", [1, 2, 4, 5])) == ["3"] && holes(tracks("A", [1, 2, 3, 4])).isEmpty && holes(tracks("A", [1, 3, 4, 8, 9, 10, 12, 13])) == ["2, 5 to 7 and 11"], "Finds gaps in the track numbers")
check(holes(tracks("A", [1, 2, 3, 4], total: 6)) == ["5 and 6"] && holes(tracks("A", [1, 2, 3, 4], total: 4)).isEmpty, "And songs missing from the end, when the tags say how many there are")
check(holes(tracks("A", [2, 9, 14])).isEmpty && holes(tracks("A", [7])).isEmpty, "A few favourites aren\u{2019}t a fault")
check(holes(tracks("A", [1, 2, 3], disc: 1) + tracks("A", [1, 2, 4], disc: 2)) == ["d2 3"], "Each disc on its own")
check(holes(tracks("A/CD2", [13, 14, 15, 17])) == ["16"] && holes(tracks("A", [101, 102, 103, 201, 202, 204])) == ["d2 3"], "Sets that number straight on, and 101 for disc 1 track 1")
check(holes(["01 - a.mp3", "02 - b.mp3", "04 - c.mp3"].map { var s = Song(); s.path = "B/" + $0; return s }) == ["3"], "Goes by the file name when there\u{2019}s no tag")

// Genres
func kinds(_ g: [(String, Int)]) -> [GenreMix] { Genres.find(g.enumerated().flatMap { i, x in (0..<x.1).map { n in var s = Song(); s.path = "G\(i)/\(n).mp3"; s.genre = x.0; return s } }) }
let mixes = kinds([("Hip-Hop", 5), ("Hip Hop", 3), ("hip-hop", 1), ("R&B", 2), ("RnB", 1), ("Rock", 4), ("(17)", 2), ("rock", 1), ("Drum & Bass", 2), ("Drum 'n' Bass", 1), ("House", 1), ("Deep House", 1)])
check(mixes.map(\.key) == ["hiphop", "drumandbass", "randb"] && mixes[0].ways.map(\.name) == ["Hip-Hop", "Hip Hop"] && mixes[0].ways[0].songs == 6, "Finds one genre spelt two ways, whatever the capitals")

// The shopping list
func one(_ p: String, _ artist: String, _ title: String, _ album: String, _ trouble: String? = nil) -> Song { var s = Song(); s.path = p; s.artist = artist; s.title = title; s.album = album; s.trouble = trouble; return s }
let shop = [one("L/09 - Mesmerizing.mp3", "Liz Phair", "Mesmerizing", "Exile", "short"), one("Best/3.mp3", "Liz Phair", "Mesmerizing", "Best"),
            one("R/11 Dancing.mp3", "Taylor", "Dancing", "Rep"), one("R/13 Nice Things.mp3", "Taylor", "Dancing", "Rep")]
let wants = Shopping.find(broken: [shop[0]], wrong: [Double2(keep: shop[2].path, extra: shop[3].path, songs: [shop[3].path], twins: [shop[2].path], loose: true, bytes: 1)], holes: Holes.find(tracks("A", [1, 2, 4])), songs: shop)
check(wants.map(\.title) == ["Liz Phair \u{2013} Mesmerizing", "Taylor \u{2013} Nice Things", "Me \u{2013} Album"] && wants[2].detail == "track 3", "Puts it all on one list, with the song that\u{2019}s really missing")
check(wants[0].have == "Best" && wants[1].have.isEmpty, "And says when there\u{2019}s a good copy already")
check(Shopping.text(wants).contains("[ ]  Taylor \u{2013} Nice Things  (Rep)"), "Ready to print")

// Box sets
func disc(_ folder: String, _ album: String, _ n: Int) -> [Song] { (1...n).map { i in var s = Song(); s.path = "\(folder)/\(i).mp3"; s.album = album; s.sound = "x\(i)"; s.sure = true; return s } }
func pairs(_ s: [Song]) -> Int { Doubles.find(s, fingerprint: { _ in nil }).doubles.count }
check(pairs(disc("UB40/1998 - Labour of love III", "Labour of Love III", 5) + disc("UB40/2006 - The Platinum Collection/CD3", "The Platinum Collection", 5)) == 0, "An album in a box set isn\u{2019}t a double")
check(pairs(disc("New/Taylor Swift - 1989 (Deluxe)", "1989 (Deluxe)", 5) + disc("Store/Taylor Swift - 1989 (Deluxe) Mp3 320kbps", "1989", 5)) == 1, "The same album in two places is")

// Two names for one recording
func named(_ p: String, _ title: String) -> Song { var s = Song(); s.path = p; s.title = title; return s }
func two(_ a: Song, _ b: Song) -> Bool { Doubles.twoNames(Double2(keep: a.path, extra: b.path, songs: [b.path], twins: [a.path], loose: true, bytes: 1), [a.path: a, b.path: b]) }
check(two(named("UB40/05 - King.mp3", "King"), named("UB40/01 - One in Ten.mp3", "One in Ten")) && two(named("A/1.mp3", ""), named("A/2.mp3", "")), "Different songs with the same music aren\u{2019}t doubles")
check(!two(named("A/01 - King.mp3", "King"), named("A/01 - King 1.mp3", "King")) && !two(named("A/King.mp3", ""), named("A/King (1).mp3", "")) && !two(named("A/King.mp3", ""), named("A/King copy.mp3", "")) && !two(named("A/03 King.mp3", "x"), named("A/1-03. King.mp3", "y")) && !two(named("A/01 - Angel in the Dark.m4a", ""), named("A/01 - Angel in the Dark-1.m4a", "")) && !two(named("A/King.mp3", ""), named("A/UB40 - King.mp3", "")), "The same song copied is")
check(two(named("R/11 Dancing With Our Hands Tied.mp3", "Dancing With Our Hands Tied"), named("R/13 This Is Why We Can't Have Nice Things.mp3", "Dancing With Our Hands Tied")), "Matching tags don\u{2019}t hide the wrong song under a name")

// One long file
let text = "REM GENRE \"New Age\"\r\nREM DATE 1988\r\nPERFORMER \"Enya\"\r\nTITLE \"Watermark\"\r\nFILE \"Enya - Watermark.wav\" WAVE\r\n  TRACK 01 AUDIO\r\n    TITLE \"Watermark\"\r\n    INDEX 01 00:00:32\r\n  TRACK 02 AUDIO\r\n    TITLE \"Cursum: Perficio?\"\r\n    PERFORMER \"Enya & Friends\"\r\n    INDEX 00 00:02:00\r\n    INDEX 01 00:02:10\r\n  TRACK 03 AUDIO\r\n    INDEX 01 00:05:00\r\n"
let sheet = CueSheet.read(Data(text.utf8))!
check(sheet.album == "Watermark" && sheet.artist == "Enya" && sheet.year == "1988" && sheet.genre == "New Age" && sheet.tracks.map(\.start) == [32, 160, 375] && sheet.tracks[1].artist == "Enya & Friends", "Reads a .cue sheet")
check(CueSheet.read(Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)!) == sheet && CueSheet.read(text.replacingOccurrences(of: "Friends", with: "Caf\u{E9}").data(using: .isoLatin1)!)?.tracks[1].artist == "Enya & Caf\u{E9}", "In other alphabets too")
check(CueSheet.read(Data("FILE \"1.wav\" WAVE\nTRACK 01 AUDIO\nINDEX 01 00:00:00\nFILE \"2.wav\" WAVE\nTRACK 02 AUDIO\nINDEX 01 00:00:00".utf8)) == nil && CueSheet.read(Data("nonsense".utf8)) == nil, "A sheet for separate songs isn\u{2019}t one long file")
let mixed = "TITLE \"Mix\"\nFILE \"other name.mp3\" MP3\nTRACK 01 AUDIO\nINDEX 01 00:00:00\nTRACK 02 AUDIO\nINDEX 01 71:10:88\nTRACK 03 AUDIO\nINDEX 01 71:10:88\nTRACK 04 AUDIO\nINDEX 01 80:00:00\n"
check(CueSheet.read(Data(mixed.utf8))?.tracks.map(\.number) == [1, 2, 4], "A DJ mix with two songs at one moment")
var alone = Look(); alone.root = "/m"; alone.cues = ["Mix/Set.cue"]; var mix = Song(); mix.path = "Mix/A long set.mp3"; mix.seconds = 6000; mix.codec = "MP3"; alone.songs = [mix]
check(LongAlbums.find(alone) { _ in Data(mixed.utf8) }.map(\.song.path) == ["Mix/A long set.mp3"], "A mix alone in its folder, whatever the sheet calls it")
var tucked = Look(); tucked.root = "/m"; tucked.cues = ["Mos/3CD/Covers/301-bass.cue", "Mos/3CD/Covers/101-dubstep.cue", "Mos/3CD/Covers/201-grime.cue"]
tucked.songs = ["01 - Dubstep mix", "02 - Grime mix", "03 - Bass mix"].map { var s = mix; s.path = "Mos/3CD/\($0).mp3"; s.codec = "FLAC"; return s }
let discs = LongAlbums.find(tucked) { _ in Data(mixed.utf8) }
check(discs.map(\.cue) == ["Mos/3CD/Covers/101-dubstep.cue", "Mos/3CD/Covers/201-grime.cue", "Mos/3CD/Covers/301-bass.cue"] && discs.allSatisfy { !$0.canSplit }, "Sheets put away in Covers, matched in order, and never split on a guess")
tucked.cues.removeLast(); check(LongAlbums.find(tucked) { _ in Data(mixed.utf8) }.isEmpty, "Not when the numbers don\u{2019}t agree")
for (bits, channels, rate) in [(16, 2, 44100), (24, 2, 48000), (16, 1, 44100), (24, 2, 96000)] {
    let tune = Tune(rate * 7 + 123, rate: rate, channels: channels, bits: bits)
    flac("Enya/Enya - Watermark.flac", tune, [], picture: true); put("Enya/Enya - Watermark.cue", Data(text.utf8))
    l = look()
    let long = LongAlbums.find(l)
    check(long.count == 1 && long[0].canSplit && !long[0].already && long[0].sheet.tracks.count == 3, "Finds the disc in one long file (\(bits)-bit, \(channels) ch, \(rate))")
    let before = try Data(contentsOf: URL(fileURLWithPath: T + "/Enya/Enya - Watermark.flac"))
    final class Copy: Samples {     // stands in for the decoder: hands back the part of the tune that was asked for
        let tune: Tune, from: Int, count: Int; var rate: Int { tune.rate }; var channels: Int { tune.channels }; var bits: Int { tune.bits }; var spoil = false
        init(_ t: Tune, _ r: Range<Int>) { tune = t; from = r.lowerBound; count = r.count }
        func read(_ a: Int, _ n: Int) throws -> [[Int32]] { var x = try tune.read(from + a, min(n, count - a)); if spoil { x[0][0] ^= 1 }; return x }
    }
    let cuts = [0, 160 * rate / 75, 375 * rate / 75, tune.count]
    func open(_ p: String, spoil: Bool = false) -> Samples {
        let n = (p as NSString).lastPathComponent
        guard let i = Int(n.prefix(2)) else { return tune }
        let c = Copy(tune, cuts[i - 1]..<cuts[i]); c.spoil = spoil; return c
    }
    let bad = try? Splitter.split(long[0], root: T, picture: nil, open: { open($0, spoil: true) })
    check(bad == nil && (try! fm.contentsOfDirectory(atPath: T + "/Enya")).count == 2, "Keeps nothing if a song comes out different")
    check((try? Splitter.split(long[0], root: T, picture: nil, open: { open($0) }, stop: { true })) == nil && (try! fm.contentsOfDirectory(atPath: T + "/Enya")).count == 2, "Keeps nothing if it\u{2019}s stopped")
    let made = try Splitter.split(long[0], root: T, picture: Reader.picture(T + "/Enya/Enya - Watermark.flac"), open: { open($0) })
    let names = try fm.contentsOfDirectory(atPath: T + "/" + made).sorted()
    check(made == "Enya/Enya - Watermark (split)" && names == ["01 Watermark.flac", "02 Cursum- Perficio.flac", "03 Track 3.flac"], "Makes one song each, with safe names")
    let two = song(made + "/02 Cursum- Perficio.flac")
    check(two.title == "Cursum: Perficio?" && two.artist == "Enya & Friends" && two.album == "Watermark" && two.track == 2 && two.genre == "New Age" && two.cover && abs(two.seconds - 215.0 / 75) < 0.001, "With their names, numbers and cover")
    check(try Data(contentsOf: URL(fileURLWithPath: T + "/Enya/Enya - Watermark.flac")) == before, "The long file is untouched")
    check(LongAlbums.find(look())[0].already && (try? Splitter.split(long[0], root: T, picture: nil, open: { open($0) })) == nil, "And isn\u{2019}t split twice")
    if let out = ProcessInfo.processInfo.environment["KEEP"] {      // for checking with another program
        let to = out + "/\(bits)-\(channels)-\(rate)"
        try? fm.removeItem(atPath: to); try fm.createDirectory(atPath: out, withIntermediateDirectories: true); try fm.copyItem(atPath: T + "/Enya", toPath: to)
        var raw = Data(); for i in 0..<tune.count { for c in 0..<channels { let v = tune.at(i, c); for k in 0..<bits / 8 { raw.append(UInt8(truncatingIfNeeded: v >> Int32(8 * k))) } } }
        try raw.write(to: URL(fileURLWithPath: to + "/raw"))
    }
    clear()
}
if let out = ProcessInfo.processInfo.environment["KEEP"] { try FlacWriter.write(out + "/long.flac", Tune(44100 * 250, seed: 5), 0..<(44100 * 250), tags: [], picture: nil) }

// As big as a real collection
if ProcessInfo.processInfo.environment["BIG"] != nil {
    var big = Look(); big.root = "/x"
    big.songs = (0..<48_606).map { i in var s = Song(); s.path = "Artist \(i / 60)/Album \(i / 13)/\(i % 13) - A song of ordinary length.flac"; s.size = Int64(i); s.modified = Double(i); s.album = "Album \(i / 13)"; s.codec = "FLAC"; s.sound = "FLAC:\(i % 48_000)"; s.sure = true; s.track = i % 13; return s }.sorted { $0.path < $1.path }
    var t = Date(); func lap(_ s: String) { print("   ", s, String(format: "%.2f s", Date().timeIntervalSince(t))); t = Date() }
    let f = Doubles.find(big.songs, fingerprint: { _ in nil }); lap("doubles \(f.doubles.count)")
    for x in Detail.allCases { _ = Gaps.find(x, big.songs, pictures: []) }; lap("missing details")
    var other = big; other.songs.removeAll { $0.path.hasPrefix("Artist 7/") }; let g = Memory.compare(big.songs, other).0; lap("changes \(g.gone.count)")
    var m = Memory(); m.root = "/x"; m.songs = big.songs; try m.save(in: memory); lap("remember"); check(Memory.load("/x", in: memory)?.songs.count == 48_606, "A big collection is remembered"); lap("recall")
}

// Files made by other programs
if let f = ProcessInfo.processInfo.environment["FILES"] {
    for n in try fm.contentsOfDirectory(atPath: f).sorted() where SongKind.endings.contains(SongKind.ending(n)) {
        do { let r = try Reader.read(f + "/" + n); let s = r.song
            print("   ", n, "|", s.codec, r.bits, String(format: "%.2f", s.seconds), "|", s.title, "|", s.artist, "|", s.album, "|", s.genre, "|", s.track, "of", s.total ?? -1, "disc", s.disc ?? -1, "| cover", s.cover, Reader.picture(f + "/" + n)?.bytes.count ?? 0, "|", Reader.fingerprint(f + "/" + n)?.prefix(8) ?? "-", s.trouble ?? "")
        } catch { print("   ", n, "| FAULT", (error as? Fault)?.text ?? "\(error)") }
    }
}
try? fm.removeItem(atPath: T); try? fm.removeItem(at: memory)
print("All \(passed) checks passed.")
