import AVFoundation
import UIKit

/// Short sounds for the controls, so they work without looking. The voice only reads answers.
enum Cue {
    case more, less
    /// Already at the lowest or highest value, or the first or last question.
    case limit
    case play, pause
    case picture, removed, sending, ready, error

    /// (pitch in Hz, seconds). Pitch 0 is silence.
    private var notes: [(Double, Double)] {
        switch self {
        case .more:           [(880, 0.07)]
        case .less:           [(587, 0.07)]
        case .limit:          [(294, 0.07), (0, 0.05), (294, 0.07)]
        case .play:           [(523, 0.06), (784, 0.08)]
        case .pause:          [(784, 0.06), (523, 0.08)]
        case .picture:        [(1175, 0.05)]
        case .removed:        [(440, 0.05), (0, 0.03), (330, 0.08)]
        case .sending:        [(659, 0.07), (988, 0.12)]
        case .ready:          [(659, 0.1), (831, 0.1), (988, 0.18)]
        case .error:          [(220, 0.35)]
        }
    }

    @MainActor private static var players: [AVAudioPlayer] = []

    @MainActor static func stopAll() {
        players.forEach { $0.stop() }
        players = []
    }

    @MainActor func play() {
        guard UIApplication.shared.applicationState != .background else { return }
        AudioSession.activate()
        Self.players.removeAll { !$0.isPlaying }
        guard let player = try? AVAudioPlayer(data: wav) else { return }
        player.volume = 0.5
        player.play()
        Self.players.append(player)   // it stops if nobody keeps it
    }

    private var wav: Data {
        let rate = 44_100.0
        var samples: [Int16] = []
        for (pitch, seconds) in notes {
            let count = Int(seconds * rate)
            for i in 0..<count {
                // Soft edges, or every note would click.
                let edge = min(1, Double(min(i, count - i)) / (0.008 * rate))
                samples.append(Int16(sin(2 * .pi * pitch * Double(i) / rate) * edge * 20_000))
            }
        }
        var data = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let size = UInt32(samples.count * 2)
        data.append(Data("RIFF".utf8)); add(36 + size); data.append(Data("WAVEfmt ".utf8))
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate) * 2); add(UInt16(2)); add(UInt16(16))
        data.append(Data("data".utf8)); add(size)
        samples.forEach { add($0) }
        return data
    }
}
