import SwiftUI

/// How the answers are read. Try it with Test.
struct ControlsView: View {
    let canTest: Bool
    let onTest: () -> Void
    @ObservedObject private var player = SpeechPlayer.shared
    @AppStorage(SpeechPlayer.autoplayKey) private var autoplay = true
    @AppStorage(SpeechPlayer.answersOnlyKey) private var answersOnly = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(SpeechPlayer.Setting.allCases) { SettingRow(setting: $0) }
                    if !player.hasVoice {
                        Text("This iPhone has no Romanian voice. Add one in Settings → Accessibility → Spoken Content → Voices.")
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Reading")
                } footer: {
                    Text("The pause between words is for writing along. It grows with the length of each word: at 5, about 1 second after a 3-letter word and 2.8 seconds after a 10-letter one.")
                }

                Section {
                    Toggle("Read answers when they're ready", isOn: $autoplay)
                        .onChange(of: autoplay) { _, on in (on ? Cue.more : .less).play() }
                    Toggle("Read only the answers", isOn: $answersOnly)
                        .onChange(of: answersOnly) { _, on in (on ? Cue.more : .less).play() }
                }

                Section {
                    help("camera", "Volume up or down", "On Live and Debug: take a picture")
                    help("camera.shutter.button", "Camera Control", "On Debug: take a picture")
                    help("plus.forwardslash.minus", "Volume up / down", "On the answers and here: next / previous question")
                    help("button.programmable", "Action button", "Next question")
                } header: {
                    Text("Buttons")
                } footer: {
                    Text("To set up the Action button, open iPhone Settings → Action Button, swipe to Shortcut, choose this app and then \"Next question\". The buttons work while the app is open with the screen on.")
                }

                Section {
                    help("arrow.up.arrow.down", "High or low beep", "More or less, next or previous")
                    help("exclamationmark.circle", "Two low beeps", "Already at the end")
                    help("checkmark.circle", "Three rising notes", "The answers are ready")
                    help("xmark.circle", "One long low note", "Something didn't work")
                } header: {
                    Text("Sounds")
                } footer: {
                    Text("The voice only reads the answers.")
                }
            }
            .navigationTitle("Controls")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Test", action: onTest).disabled(!canTest)
                }
            }
        }
        .questionButtons()
    }

    private func help(_ icon: String, _ button: LocalizedStringKey, _ action: LocalizedStringKey) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(button)
                Text(action).font(.footnote).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon)
        }
    }
}

private struct SettingRow: View {
    let setting: SpeechPlayer.Setting
    @ObservedObject private var player = SpeechPlayer.shared

    var body: some View {
        HStack {
            Label(setting.title, systemImage: setting.icon)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            Text(value).monospacedDigit().foregroundStyle(.secondary)
            if setting == .playback {
                button(player.isPlaying ? "pause.fill" : "play.fill", player.isPlaying ? "Pause" : "Play") { player.toggle() }
            } else {
                button("minus", "Less") { player.change(setting, by: -1) }
                button("plus", "More") { player.change(setting, by: 1) }
            }
        }
        .buttonStyle(.borderless)
    }

    private var value: String {
        switch setting {
        case .question: player.paragraphs.isEmpty ? "–" : "\(player.index + 1)"
        case .speed:    "\(player.speed)"
        case .pause:    player.wordPause == 0 ? "Off" : "\(player.wordPause)"
        case .volume:   "\(player.volume)"
        case .playback: player.isPlaying ? "Reading" : "Paused"
        }
    }

    private func button(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 44, height: 44).background(.quaternary, in: Circle())
        }
        .accessibilityLabel("\(label), \(setting.title)")
    }
}

/// At the bottom of the answers: only previous and next question.
struct SpeechBar: View {
    private let player = SpeechPlayer.shared

    var body: some View {
        HStack(spacing: 12) {
            button("Previous", "backward.end.fill", -1)
            button("Next", "forward.end.fill", 1)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func button(_ title: LocalizedStringKey, _ icon: String, _ direction: Int) -> some View {
        Button { player.step(direction) } label: {
            Label(title, systemImage: icon).font(.headline).frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.bordered)
    }
}
