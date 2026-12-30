// Playing.swift: the two things asked of macOS. Can it open a song, and what are the samples in one?
import SwiftUI
import AVFoundation
import AudioToolbox

enum Player {
    /// Why macOS can't open a song, or nil when it can.
    static func trouble(_ path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        var file: AudioFileID?
        if AudioFileOpenURL(url as CFURL, .readPermission, 0, &file) == noErr, let file {
            var format = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            let ok = AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &size, &format) == noErr && format.mSampleRate > 0
            AudioFileClose(file)
            if ok { return nil }
        }
        // A second opinion before calling a song broken.
        if (try? AVAudioFile(forReading: url)) != nil { return nil }
        let done = DispatchSemaphore(value: 0)
        let answer = Answer()
        Task.detached {
            answer.plays = (try? await AVURLAsset(url: url).load(.isPlayable)) ?? false
            done.signal()
        }
        _ = done.wait(timeout: .now() + 20)
        return answer.plays ? nil : "macOS can\u{2019}t open it"
    }
    private final class Answer: @unchecked Sendable { var plays = false }
}

final class FileSamples: Samples {
    let rate: Int, channels: Int, bits: Int, count: Int
    private let file: AVAudioFile
    private let shift: Int32

    init(_ path: String) throws {
        bits = try Reader.read(path).bits
        guard bits == 16 || bits == 24 else { throw Fault("Its sound is in a form that can\u{2019}t be kept exactly, so Librarian leaves it alone.") }
        file = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatInt32, interleaved: false)
        let format = file.fileFormat.streamDescription.pointee
        guard format.mFormatID != kAudioFormatLinearPCM || format.mFormatFlags & kAudioFormatFlagIsFloat == 0 else { throw Fault("Its sound is in a form that can\u{2019}t be kept exactly, so Librarian leaves it alone.") }
        rate = Int(file.processingFormat.sampleRate)
        channels = Int(file.processingFormat.channelCount)
        count = Int(file.length)
        shift = Int32(32 - bits)
    }

    func read(_ at: Int, _ n: Int) throws -> [[Int32]] {
        let fault = Fault("The long file couldn\u{2019}t be read all the way through.")
        if file.framePosition != AVAudioFramePosition(at) { file.framePosition = AVAudioFramePosition(at) }
        var out = [[Int32]](repeating: [], count: channels)
        for c in out.indices { out[c].reserveCapacity(n) }
        var left = n
        while left > 0 {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(left)) else { throw fault }
            try file.read(into: buffer, frameCount: AVAudioFrameCount(left))
            let got = Int(buffer.frameLength)
            guard got > 0, let data = buffer.int32ChannelData else { throw fault }
            var spare: Int32 = 0
            for c in 0..<channels {
                for i in 0..<got { let v = data[c][i]; spare |= v; out[c].append(v >> shift) }
            }
            // Anything below the last bit would be lost, so it mustn't be there.
            guard spare & (1 << shift - 1) == 0 else { throw Fault("Its sound can\u{2019}t be read exactly, so nothing was made.") }
            left -= got
        }
        return out
    }
}

/// Plays a song from one of the lists, to hear which one it really is. Nothing more than that: Mizzle Audio is the player.
@MainActor
final class Listener: ObservableObject {
    @Published private(set) var path: String?
    @Published private(set) var at = 0.0
    @Published private(set) var length = 0.0
    @Published private(set) var trouble: String?
    private var player: AVPlayer?
    private var watch: Task<Void, Never>?

    func toggle(_ next: String, root: String) {
        if path == next { stop(); return }
        stop()
        let player = AVPlayer(url: URL(fileURLWithPath: Looker.full(root, next)))
        self.player = player
        path = next
        player.play()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, !Task.isCancelled, let item = self.player?.currentItem else { return }
                if item.status == .failed { trouble = "macOS can\u{2019}t play it"; return }
                let now = item.currentTime().seconds, all = item.duration.seconds
                if now.isFinite { at = now }
                if all.isFinite { length = all }
                if all.isFinite, all > 0, now >= all - 0.05 { stop(); return }
            }
        }
    }
    func seek(_ to: Double) {
        at = to
        player?.seek(to: CMTime(seconds: to, preferredTimescale: 600))
    }
    func stop() {
        watch?.cancel()
        watch = nil
        player?.pause()
        player = nil
        path = nil
        at = 0
        length = 0
        trouble = nil
    }
}
