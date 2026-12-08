import AVFoundation
import UIKit

/// Reads the answers of one check aloud, in Romanian. A paragraph is one question.
/// The voice only reads. Controls are silent, except Volume, which plays a Cue.
@MainActor
final class SpeechPlayer: NSObject, ObservableObject {
    static let shared = SpeechPlayer()

    /// The rows on the Controls tab.
    enum Setting: String, CaseIterable, Identifiable {
        case question, speed, pause, volume, playback
        var id: String { rawValue }
        var title: String {
            switch self {
            case .question: "Question"
            case .speed:    "Speed"
            case .pause:    "Pause between words"
            case .volume:   "Volume"
            case .playback: "Play / pause"
            }
        }
        var icon: String {
            switch self {
            case .question: "text.line.first.and.arrowtriangle.forward"
            case .speed:    "gauge.with.needle"
            case .pause:    "arrow.left.and.right.text.vertical"
            case .volume:   "speaker.wave.2"
            case .playback: "playpause"
            }
        }
    }

    struct Paragraph: Equatable {
        let itemID: Int
        let title: String
        let question: Spoken
        let answer: Spoken
    }

    /// A text as it is on screen and as it is read, and which place in one is which in the other.
    struct Spoken: Equatable {
        let shown: String
        let text: String
        /// For every position in `text`, how much of `shown` comes before it, 0 to 1.
        private let places: [Double]
        /// The part before the first word that is read.
        let start: Double

        init(_ shown: String, skipping prefix: Int = 0) {
            // Line breaks aren't drawn, so they don't count.
            let total = Double(max(1, shown.filter { !$0.isNewline }.count))
            var text = "", places: [Double] = [], count = 0.0, start = 0.0
            for (index, character) in shown.enumerated() {
                if index >= prefix {
                    let said = switch character {
                    case "✓": "Corect: "
                    case "✗": "Greșit: "
                    case "→": ". Răspunsul corect este: "
                    case "\n": ". "
                    default: String(character)
                    }
                    text += said
                    places += Array(repeating: count / total, count: said.utf16.count)
                }
                if !character.isNewline { count += 1 }
                if index < prefix { start = count / total }
            }
            (self.shown, self.text, self.places, self.start) = (shown, text, places + [1], start)
        }

        func place(_ offset: Int) -> Double { places[min(max(offset, 0), places.count - 1)] }
    }

    static let speeds = 1...13, pauses = 0...13, volumes = 1...10
    private static let isOnKey = "speech autoplay"   // its first name, so the choice is kept
    static let answersOnlyKey = "speech answers only"

    @Published private(set) var paragraphs: [Paragraph] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false {
        didSet { KeepAwake.set("speech", isPlaying) }
    }
    /// The sound button. Off: nothing is read, and Next and Previous only move the highlight.
    @Published private(set) var isOn: Bool { didSet { defaults.set(isOn, forKey: Self.isOnKey) } }
    @Published private(set) var speed: Int { didSet { defaults.set(speed, forKey: "speech speed 13") } }
    /// For writing along: 0 reads normally, 1 to 13 wait after every word.
    @Published private(set) var wordPause: Int { didSet { defaults.set(wordPause, forKey: "speech word pause") } }
    @Published private(set) var volume: Int { didSet { defaults.set(volume, forKey: "speech volume") } }

    let progress = ReadingProgress()
    let hasVoice = AVSpeechSynthesisVoice(language: "ro-RO") != nil

    private(set) var captureID: UUID?
    /// More answers are on their way.
    private var isGrowing = false
    /// Past the last answer that is here, until the next one arrives.
    private var isAwaiting = false
    /// Something of this check was read, so Next means the one after it.
    private var hasStarted = false
    private let defaults = UserDefaults.standard
    private let synthesizer = AVSpeechSynthesizer()
    private var current: AVSpeechUtterance?
    /// Where the current paragraph goes on, and where the utterance being read started in it.
    private var offset = 0
    private var base = 0
    /// Set while one word is read at a time: where the next one starts, and how long this one is.
    private var next: (offset: Int, letters: Int)?
    private var waiting: Task<Void, Never>?

    private override init() {
        // There used to be 10 speeds. The 3 new ones are slower, so the old ones moved up.
        speed = defaults.object(forKey: "speech speed 13") as? Int ?? (defaults.object(forKey: "speech speed") as? Int ?? 5) + 3
        isOn = defaults.object(forKey: Self.isOnKey) as? Bool ?? true
        wordPause = defaults.integer(forKey: "speech word pause")
        volume = defaults.object(forKey: "speech volume") as? Int ?? 6
        super.init()
        synthesizer.delegate = self
        let center = NotificationCenter.default
        // Leaving the app, a call, or unplugged headphones: stop, and never go on by itself.
        center.addObserver(self, selector: #selector(hush), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification, object: nil)
        center.addObserver(self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification, object: nil)
    }

    /// The system volume for a level, in iOS's own steps of 1/16. Never near 0 or 1: at an
    /// end stop iOS doesn't report presses.
    var systemVolume: Float { (2 + Float(volume - 1) * 12 / 9).rounded() / 16 }

    // MARK: What to read

    func load(_ capture: Capture) {
        let new = capture.readable.enumerated().map { Self.paragraph($1, at: $0) }
        let isSame = captureID == capture.id
        guard !isSame || new != paragraphs || isGrowing != capture.isLoading else { return }
        isGrowing = capture.isLoading
        if !isSame || index >= max(new.count, 1) || (new.isEmpty && !paragraphs.isEmpty) {
            silence()
            index = 0
            offset = 0
            hasStarted = false
        }
        captureID = capture.id
        paragraphs = new
        if isAwaiting, isPlaying { readNext() }
    }

    static func paragraph(_ item: AnswerItem, at position: Int) -> Paragraph {
        let number = item.question.firstMatch(of: /^(?:Întrebarea\s+)?(\d{1,3})(?!\d)/).map { String($0.1) }
        // The number is in the title already.
        let prefix = item.question.prefixMatch(of: /(?:Întrebarea\s+)?\d{1,3}\s*[.):–-]*\s*/).map { $0.0.count } ?? 0
        return Paragraph(itemID: item.id, title: "Întrebarea \(number ?? String(position + 1))",
                         question: Spoken(item.question, skipping: prefix),
                         answer: item.answer.isEmpty ? Spoken("Fără răspuns.") : Spoken(item.answer))
    }

    /// The current paragraph in parts. Only the ones to write down get pauses.
    private var parts: [(text: String, isDictated: Bool)] {
        let p = paragraphs[index]
        let question = defaults.bool(forKey: Self.answersOnlyKey) || p.question.text.isEmpty ? "" : "\(p.question.text). "
        return [("\(p.title). ", false), (question, true), ("Răspuns: ", false), (p.answer.text, true)]
    }

    /// Moves the highlight over the words being said now.
    private func show(_ range: NSRange) {
        let p = paragraphs[index]
        if progress.itemID != p.itemID { progress.start(p.itemID) }
        let lengths = parts.map { $0.text.utf16.count }
        var offset = range.location, part = 0
        while part < lengths.count - 1, offset >= lengths[part] {
            offset -= lengths[part]
            part += 1
        }
        // About 11 letters a second at normal speed.
        let seconds = Double(range.length) * 0.09 * pow(0.5 / Double(Self.rate(speed)), 1.3)
        switch part {
        case 0: if lengths[1] > 0 { progress.move(.question, to: p.question.start, over: seconds) }
        case 1: progress.move(.question, to: p.question.place(offset + range.length), over: seconds)
        case 2: progress.move(.answer, to: 0, over: 0.2)
        default: progress.move(.answer, to: p.answer.place(offset + range.length), over: seconds)
        }
    }

    /// What to read from `offset` on with pauses: one word, or a whole label.
    /// A sign on its own, like a dash, belongs to the word before it.
    static func piece(of parts: [(text: String, isDictated: Bool)], from offset: Int) -> (text: String, end: Int, letters: Int)? {
        var start = 0
        for part in parts {
            let text = part.text as NSString
            defer { start += text.length }
            guard offset < start + text.length else { continue }
            let rest = text.substring(from: max(0, offset - start))
            guard part.isDictated else { return (rest, start + text.length, 0) }
            guard let word = rest.firstMatch(of: /^\s*\S*[\p{L}\p{N}]\S*(?:\s+[^\p{L}\p{N}\s]+(?=\s|$))*\s*/) else { continue }
            let found = String(word.0)
            return (found, start + text.length - (rest as NSString).length + (found as NSString).length,
                    found.filter { $0.isLetter || $0.isNumber }.count)
        }
        return nil
    }

    /// Time to write a word, in seconds: longer words get longer pauses.
    /// At level 5 that is 1 s after a 3-letter word and 2.75 s after a 10-letter one.
    static func wait(letters: Int, level: Int) -> Double {
        // The last three levels are for writing slowly: up to a second per letter.
        letters == 0 ? 0 : Double(letters + 1) * (level <= 10 ? Double(level) * 0.05 : [0.65, 0.8, 1][level - 11])
    }

    /// The voice's speed: 0.5 is normal. Levels 1 to 3 are for dictation.
    static func rate(_ speed: Int) -> Float {
        speed <= 3 ? [0.2, 0.27, 0.33][speed - 1] : 0.5 + Float(speed - 8) * 0.03
    }

    // MARK: Controls, for the screen and the buttons

    func toggle() { isPlaying ? pause() : play() }

    /// `reads`: also start with the current question, if there is one.
    func setOn(_ on: Bool, reads: Bool = false) {
        guard on != isOn else { return }
        isOn = on
        if !on { silence() }
        if on, reads, !paragraphs.isEmpty { play() }
    }

    func play() {
        guard !paragraphs.isEmpty else { return }
        isOn = true
        isPlaying = true
        if isAwaiting { readNext() } else { speakParagraph() }
    }

    func pause() {
        isPlaying = false
        stop()
    }

    /// Where the answers to these pictures start, if any can be read yet.
    func firstIndex(inBatch batch: Int) -> Int? {
        paragraphs.firstIndex { Capture.batch(of: $0.itemID) == batch }
    }

    /// Reads from this question on.
    func start(at first: Int) {
        guard paragraphs.indices.contains(first) else { return }
        index = first
        offset = 0
        isAwaiting = false
        isPlaying = true
        hasStarted = true
        progress.start(paragraphs[first].itemID)
        speak(after: 0.25)   // a voice that was just stopped can swallow the next text
    }

    /// Next or previous question, for the buttons and the answers screen. There is no Play
    /// there, so it also starts reading, unless the sound is off.
    func step(_ direction: Int) { move(direction, reads: true) }

    private func move(_ direction: Int, reads: Bool) {
        guard !paragraphs.isEmpty else { return }
        var new = index + direction
        if reads, !hasStarted {
            new = index
        } else if isAwaiting {
            new = direction > 0 ? index + 1 : index
        } else if reads, !isPlaying {
            new = max(new, 0)   // Previous on the first question reads it again
        }
        if new == paragraphs.count, isGrowing, !isAwaiting, isOn || !reads {
            // Not here yet. It is read when it arrives.
            stop()
            isAwaiting = true
            if reads { isPlaying = true }
            progress.start(nil)
            return
        }
        guard paragraphs.indices.contains(new) else { return }
        if reads {
            hasStarted = true
            isPlaying = isOn
        }
        go(to: new)
    }

    /// The plus and minus buttons on the Controls tab.
    func change(_ setting: Setting, by step: Int) {
        switch setting {
        case .question: move(step, reads: false)
        case .speed:    setSpeed(speed + step)
        case .pause:    setPause(wordPause + step)
        case .volume:   setVolume(volume + step)
        case .playback: toggle()
        }
    }

    private func go(to new: Int) {
        stop()
        isAwaiting = false
        index = new
        offset = 0
        progress.start(paragraphs[index].itemID)
        // After a moment, so that several quick presses only read the last question, and
        // because a voice that was just stopped can swallow the next text.
        if isPlaying { speak(after: 0.25) }
    }

    func setSpeed(_ new: Int) {
        if change(&speed, to: new, in: Self.speeds) { readOn() }
    }

    func setPause(_ new: Int) {
        if change(&wordPause, to: new, in: Self.pauses) { readOn() }
    }

    func setVolume(_ new: Int) {
        // Lets the new level be heard.
        let cue: Cue = !Self.volumes.contains(new) ? .limit : new > volume ? .more : .less
        cue.play()
        _ = change(&volume, to: new, in: Self.volumes)
    }

    private func change(_ value: inout Int, to new: Int, in levels: ClosedRange<Int>) -> Bool {
        guard levels.contains(new) else { return false }
        value = new
        return true
    }

    /// The voice can't change in the middle of a text, so it starts again at the current
    /// word, once the value has stopped changing. Between single words it isn't needed.
    private func readOn() {
        if isPlaying, current != nil, next == nil { speak(after: 0.3) }
    }

    // MARK: Speaking

    /// Stops reading and forgets the highlight.
    func silence() {
        isPlaying = false
        isAwaiting = false
        progress.start(nil)
        stop()
    }

    private func stop() {
        waiting?.cancel()
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func speak(after seconds: Double) {
        waiting?.cancel()
        waiting = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled, isPlaying { speakParagraph() }
        }
    }

    private func speakParagraph() {
        let parts = parts
        if wordPause > 0, let piece = Self.piece(of: parts, from: offset) {
            base = offset
            speak(piece.text)
            next = (piece.end, piece.letters)
            return
        }
        let text = parts.map(\.text).joined() as NSString
        base = min(offset, text.length)
        speak(text.substring(from: base))
    }

    private func speak(_ string: String) {
        guard UIApplication.shared.applicationState != .background else { return silence() }
        AudioSession.activate()
        waiting?.cancel()
        next = nil
        hasStarted = true
        let utterance = AVSpeechUtterance(string: string)
        utterance.voice = AVSpeechSynthesisVoice(language: "ro-RO")
        utterance.rate = Self.rate(speed)
        // Replaced before stopping, so the old one's callbacks are ignored.
        current = utterance
        synthesizer.stopSpeaking(at: .immediate)
        synthesizer.speak(utterance)
    }

    private func finished(_ id: ObjectIdentifier) {
        guard let current, ObjectIdentifier(current) == id else { return }
        self.current = nil
        guard isPlaying else { return }
        // Nothing to wait for without `next`: the whole paragraph was read in one go.
        let wait = next.map { Self.wait(letters: $0.letters, level: wordPause) } ?? 0
        if let next, Self.piece(of: parts, from: next.offset) != nil {
            offset = next.offset
        } else if index + 1 < paragraphs.count {
            index += 1
            offset = 0
        } else {
            offset = 0
            isAwaiting = true
            return readNext()
        }
        // Any control can cancel the wait, so they react at once.
        if wait > 0 { speak(after: wait) } else { speakParagraph() }
    }

    /// The app was left: no sound at all until it is open again.
    @objc private func hush() {
        silence()
        Cue.stopAll()
        AudioSession.deactivate()
    }

    /// Goes on with the answer it was waiting for, or ends if none is coming.
    private func readNext() {
        if index + 1 < paragraphs.count {
            isAwaiting = false
            index += 1
            offset = 0
            progress.start(paragraphs[index].itemID)
            speakParagraph()
        } else {
            progress.start(nil)
            guard !isGrowing else { return }
            isAwaiting = false
            isPlaying = false
        }
    }

    @objc nonisolated private func interrupted(_ note: Notification) {
        guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
        Task { @MainActor in self.silence() }
    }

    @objc nonisolated private func routeChanged(_ note: Notification) {
        guard note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
        Task { @MainActor in self.silence() }
    }
}

extension SpeechPlayer: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        DispatchQueue.main.async { self.finished(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange,
                                       utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        DispatchQueue.main.async {
            guard let current = self.current, ObjectIdentifier(current) == id, self.isPlaying else { return }
            self.offset = self.base + range.location
            self.show(NSRange(location: self.offset, length: range.length))
        }
    }
}

/// One audio setup for speech and for watching the volume buttons. It plays with the
/// silent switch on, next to other apps' music, and only while the app is open.
enum AudioSession {
    static func activate() {
        let audio = AVAudioSession.sharedInstance()
        if audio.category != .playback { try? audio.setCategory(.playback, options: .mixWithOthers) }
        try? audio.setActive(true)
    }

    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// The screen stays on while anything needs it: the buttons stop working when it locks.
@MainActor
enum KeepAwake {
    private static var reasons: Set<String> = []
    private static var expiry: Task<Void, Never>?

    static func set(_ reason: String, _ isOn: Bool) {
        if isOn { reasons.insert(reason) } else { reasons.remove(reason) }
        UIApplication.shared.isIdleTimerDisabled = !reasons.isEmpty
    }

    /// For the button controls: ends by itself, so a forgotten phone still locks.
    static func extendControls() {
        set("controls", true)
        expiry?.cancel()
        expiry = Task {
            try? await Task.sleep(for: .seconds(600))
            if !Task.isCancelled { set("controls", false) }
        }
    }

    static func endControls() {
        expiry?.cancel()
        set("controls", false)
    }
}
