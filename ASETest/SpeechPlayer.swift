import AVFoundation
import UIKit

/// Reads the answers of one check aloud, in Romanian. A paragraph is one question.
/// Everything that changes, from the screen or from a button, is also said aloud.
@MainActor
final class SpeechPlayer: NSObject, ObservableObject {
    static let shared = SpeechPlayer()

    /// What the volume buttons change at the moment. The Action button moves to the next one.
    enum Setting: String, CaseIterable, Identifiable {
        case question, speed, volume, playback
        var id: String { rawValue }
        var title: String {
            switch self {
            case .question: "Question"
            case .speed:    "Speed"
            case .volume:   "Volume"
            case .playback: "Play / pause"
            }
        }
        var icon: String {
            switch self {
            case .question: "text.line.first.and.arrowtriangle.forward"
            case .speed:    "gauge.with.needle"
            case .volume:   "speaker.wave.2"
            case .playback: "playpause"
            }
        }
    }

    struct Paragraph: Equatable {
        let title: String
        let question: String
        let answer: String
    }

    static let levels = 1...10
    static let autoplayKey = "speech autoplay"
    static let answersOnlyKey = "speech answers only"

    @Published private(set) var paragraphs: [Paragraph] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false {
        didSet { KeepAwake.set("speech", isPlaying) }
    }
    @Published private(set) var setting = Setting.question
    @Published private(set) var speed: Int { didSet { defaults.set(speed, forKey: "speech speed") } }
    @Published private(set) var volume: Int { didSet { defaults.set(volume, forKey: "speech volume") } }

    let hasVoice = AVSpeechSynthesisVoice(language: "ro-RO") != nil

    private(set) var captureID: UUID?
    private let defaults = UserDefaults.standard
    private let synthesizer = AVSpeechSynthesizer()
    private var current: AVSpeechUtterance?
    private var isFeedback = false
    /// Where the current paragraph goes on, and where the utterance being read started in it.
    private var offset = 0
    private var base = 0

    private override init() {
        speed = defaults.object(forKey: "speech speed") as? Int ?? 5
        volume = defaults.object(forKey: "speech volume") as? Int ?? 6
        super.init()
        synthesizer.delegate = self
        let center = NotificationCenter.default
        // Leaving the app, a call, or unplugged headphones: stop, and never go on by itself.
        center.addObserver(self, selector: #selector(hush), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification, object: nil)
        center.addObserver(self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification, object: nil)
    }

    /// The system volume for a level. Never 0 or 1: at an end stop iOS doesn't report presses.
    var systemVolume: Float { 0.1 + Float(volume - 1) * 0.8 / 9 }

    // MARK: What to read

    func load(_ capture: Capture) {
        let new = capture.items.filter(\.isComplete).enumerated().map { Self.paragraph($1, at: $0) }
        guard captureID != capture.id || new != paragraphs else { return }
        if captureID != capture.id || index >= new.count {
            silence()
            index = 0
            offset = 0
        }
        captureID = capture.id
        paragraphs = new
    }

    static func paragraph(_ item: AnswerItem, at position: Int) -> Paragraph {
        let number = item.question.firstMatch(of: /^(?:Întrebarea\s+)?(\d{1,3})(?!\d)/).map { String($0.1) }
        let answer = item.answer.isEmpty ? "Fără răspuns." : item.answer
            .replacingOccurrences(of: "✓", with: "Corect: ")
            .replacingOccurrences(of: "✗", with: "Greșit: ")
            .replacingOccurrences(of: "→", with: ". Răspunsul corect este: ")
            .replacingOccurrences(of: "\n", with: ". ")
        // The number is in the title already.
        let question = item.question.replacing(/^(?:Întrebarea\s+)?\d{1,3}\s*[.):–-]*\s*/, with: "")
        return Paragraph(title: "Întrebarea \(number ?? String(position + 1))", question: question, answer: answer)
    }

    private var text: NSString {
        let p = paragraphs[index]
        let question = defaults.bool(forKey: Self.answersOnlyKey) || p.question.isEmpty ? "" : "\(p.question). "
        return "\(p.title). \(question)Răspuns: \(p.answer)" as NSString
    }

    // MARK: Controls, for the screen and the buttons

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard !paragraphs.isEmpty else { return say("Nu există răspunsuri de citit") }
        isPlaying = true
        say("Redare")
    }

    func pause() {
        isPlaying = false
        say("Pauză")
    }

    /// Reads from the first question, after a short announcement.
    func start(announcing message: String) {
        index = 0
        offset = 0
        isPlaying = !paragraphs.isEmpty
        say(message)
    }

    func select(_ new: Setting) {
        setting = new
        switch new {
        case .question: say(paragraphs.isEmpty ? "Întrebare" : "Alege întrebarea. " + paragraphs[index].title)
        case .speed:    say("Viteza \(speed)")
        case .volume:   say("Volumul \(volume)")
        case .playback: say(isPlaying ? "Redare sau pauză. Acum citește" : "Redare sau pauză. Acum e pauză")
        }
    }

    func nextSetting() {
        let all = Setting.allCases
        select(all[(all.firstIndex(of: setting)! + 1) % all.count])
    }

    /// Volume up is +1, volume down is -1.
    func change(_ setting: Setting? = nil, by step: Int) {
        switch setting ?? self.setting {
        case .question: go(to: index + step)
        case .speed:    setSpeed(speed + step)
        case .volume:   setVolume(volume + step)
        case .playback: step > 0 ? play() : pause()
        }
    }

    func go(to new: Int) {
        guard !paragraphs.isEmpty else { return say("Nu există răspunsuri de citit") }
        guard paragraphs.indices.contains(new) else {
            return say(new < 0 ? "Aceasta e prima întrebare" : "Aceasta e ultima întrebare")
        }
        index = new
        offset = 0
        // While reading, the paragraph starts with its own number.
        if isPlaying { speakParagraph() } else { say(paragraphs[index].title) }
    }

    func setSpeed(_ new: Int) {
        speed = min(max(new, Self.levels.lowerBound), Self.levels.upperBound)
        say(level("Viteza", speed))
    }

    func setVolume(_ new: Int) {
        volume = min(max(new, Self.levels.lowerBound), Self.levels.upperBound)
        say(level("Volumul", volume))
    }

    private func level(_ name: String, _ value: Int) -> String {
        "\(name) \(value)" + (value == Self.levels.upperBound ? ", maxim" : value == Self.levels.lowerBound ? ", minim" : "")
    }

    // MARK: Speaking

    /// Says something short, then goes on reading where it was.
    func say(_ message: String) {
        speak(message, isFeedback: true)
    }

    /// Stops reading without saying anything.
    func silence() {
        isPlaying = false
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func speakParagraph() {
        let text = text
        base = min(offset, text.length)
        speak(text.substring(from: base), isFeedback: false)
    }

    private func speak(_ string: String, isFeedback: Bool) {
        AudioSession.activate()
        let utterance = AVSpeechUtterance(string: string)
        utterance.voice = AVSpeechSynthesisVoice(language: "ro-RO")
        utterance.rate = 0.5 + Float(speed - 5) * 0.03
        // Replaced before stopping, so the old one's callbacks are ignored.
        current = utterance
        self.isFeedback = isFeedback
        synthesizer.stopSpeaking(at: .immediate)
        synthesizer.speak(utterance)
    }

    private func finished(_ id: ObjectIdentifier) {
        guard let current, ObjectIdentifier(current) == id else { return }
        self.current = nil
        guard isPlaying else { return }
        if isFeedback { return speakParagraph() }
        if index + 1 < paragraphs.count {
            index += 1
            offset = 0
            speakParagraph()
        } else {
            isPlaying = false
            offset = 0
            say("Sfârșit")
        }
    }

    @objc private func hush() { silence() }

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
            guard let current = self.current, ObjectIdentifier(current) == id, !self.isFeedback else { return }
            self.offset = self.base + range.location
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
