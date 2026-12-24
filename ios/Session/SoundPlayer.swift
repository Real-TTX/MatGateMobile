import AVFoundation
import Foundation

/// Where a session's sound goes (the unit tests give a fake).
protocol SoundOutput: AnyObject, Sendable {
    /// Interleaved 16-bit little-endian samples, from any thread.
    func play(pcm: [UInt8], rate: Int, channels: Int)
    /// Silence, and the loudspeaker is let go; the next samples start it again.
    func stop()
}

/// Plays the computer's sound beside what else this device plays. A small cushion keeps it even when the pieces come unevenly; what piles up is left out
/// – sound late by a second is worse than a gap (Matgate's page: 60 ms ahead, cut back at 250).
final class SoundPlayer: SoundOutput, @unchecked Sendable {
    private let queue = DispatchQueue(label: "info.schmoldt.matgate.sound")
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    /// Seconds handed to the loudspeaker and not heard yet.
    private var waiting = 0.0
    /// + 1 with every start: a piece of an engine that is gone says nothing about the new one.
    private var round = 0
    private var observer: NSObjectProtocol?

    static let cushion = 0.06
    static let longest = 0.3

    init() {
        // headphones in or out, a call over: the engine stopped by itself and is made anew with the next piece
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] _ in
            self?.stop()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        engine?.stop()
    }

    func play(pcm: [UInt8], rate: Int, channels: Int) {
        queue.async { [weak self] in self?.hear(pcm, rate: rate, channels: channels) }
    }

    func stop() {
        queue.async { [weak self] in self?.end() }
    }

    private func end() {
        guard let engine else { return }
        round += 1
        node?.stop()
        engine.stop()
        self.engine = nil
        node = nil
        format = nil
        waiting = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func hear(_ pcm: [UInt8], rate: Int, channels: Int) {
        guard rate >= 8000, rate <= 192_000, channels == 1 || channels == 2, pcm.count >= channels * 2 else { return }
        if let format, Int(format.sampleRate) != rate || Int(format.channelCount) != channels || engine?.isRunning != true { end() }
        guard let node = node ?? start(rate: rate, channels: channels), let format, waiting < Self.longest,
              let buffer = Self.buffer(pcm, format: format) else { return }
        if waiting <= 0, let silence = Self.silence(Self.cushion, format: format) { schedule(silence, on: node) }
        schedule(buffer, on: node)
    }

    private func start(rate: Int, channels: Int) -> AVAudioPlayerNode? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: AVAudioChannelCount(channels)) else { return nil }
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
        } catch {
            // a call holds the loudspeaker: tried again with the next piece
            return nil
        }
        node.play()
        round += 1
        waiting = 0
        self.engine = engine
        self.node = node
        self.format = format
        return node
    }

    private func schedule(_ buffer: AVAudioPCMBuffer, on node: AVAudioPlayerNode) {
        let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
        let round = round
        waiting += seconds
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, self.round == round else { return }
                self.waiting = max(0, self.waiting - seconds)
            }
        }
    }

    /// 16-bit samples as the engine takes them: a row of numbers from -1 to 1 for each channel. A half sample at the end is left out.
    static func buffer(_ pcm: [UInt8], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let channels = Int(format.channelCount)
        let frames = pcm.count / (channels * 2)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)), let rows = buffer.floatChannelData else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<channels {
            let row = rows[channel]
            var at = channel * 2
            for frame in 0..<frames {
                row[frame] = Float(Int16(bitPattern: UInt16(pcm[at]) | UInt16(pcm[at + 1]) << 8)) / 32768
                at += channels * 2
            }
        }
        return buffer
    }

    private static func silence(_ seconds: Double, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(seconds * format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames), let rows = buffer.floatChannelData else { return nil }
        buffer.frameLength = frames
        for channel in 0..<Int(format.channelCount) { rows[channel].update(repeating: 0, count: Int(frames)) }
        return buffer
    }
}
