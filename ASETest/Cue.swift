import AVFoundation
import UIKit

/// The beep of the Volume buttons on the Controls tab, the app's only sound besides the voice.
enum Cue {
    case more, less
    /// Already at the lowest or highest level.
    case limit

    /// (pitch in Hz, seconds). Pitch 0 is silence.
    private var notes: [(Double, Double)] {
        switch self {
        case .more:           [(880, 0.07)]
        case .less:           [(587, 0.07)]
        case .limit:          [(294, 0.07), (0, 0.05), (294, 0.07)]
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
