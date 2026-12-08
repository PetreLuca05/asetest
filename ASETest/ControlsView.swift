import SwiftUI

/// The reading controls on screen. They do the same as the buttons, and say the same.
struct ControlsView: View {
    @ObservedObject private var player = SpeechPlayer.shared
    @AppStorage(SpeechPlayer.autoplayKey) private var autoplay = true
    @AppStorage(SpeechPlayer.answersOnlyKey) private var answersOnly = false
    @AppStorage(ButtonCamera.key) private var usesCamera = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if player.paragraphs.isEmpty {
                        Text("No answers to read yet. Send a picture, or open a check in History.")
                            .foregroundStyle(.secondary)
                    } else {
                        let paragraph = player.paragraphs[player.index]
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(paragraph.title) · \(player.index + 1) of \(player.paragraphs.count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(paragraph.answer).font(.headline).lineLimit(4)
                        }
                        Transport().frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                    if !player.hasVoice {
                        Text("This iPhone has no Romanian voice. Add one in Settings → Accessibility → Spoken Content → Voices.")
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Reading")
                }

                Section {
                    ForEach(SpeechPlayer.Setting.allCases) { SettingRow(setting: $0) }
                } header: {
                    Text("What the volume buttons change")
                } footer: {
                    Text("Tap a name to choose it, or press the Action button for the next one. Then volume up and down change it.")
                }

                Section {
                    Toggle("Read answers when they're ready", isOn: $autoplay)
                        .onChange(of: autoplay) { _, on in player.say(on ? "Citire automată pornită" : "Citire automată oprită") }
                    Toggle("Read only the answers", isOn: $answersOnly)
                        .onChange(of: answersOnly) { _, on in player.say(on ? "Citește doar răspunsurile" : "Citește și întrebările") }
                    Toggle("Use Camera Control", isOn: $usesCamera)
                        .onChange(of: usesCamera) { _, on in player.say(on ? "Butonul camerei pornit" : "Butonul camerei oprit") }
                } footer: {
                    Text("Camera Control only works while the camera is on, so the green camera dot shows on this screen and on the answers. The picture isn't used.")
                }

                Section("Buttons while reading") {
                    help("button.programmable", "Action button", "Next control")
                    help("plus.forwardslash.minus", "Volume up / down", "More / less, or next / previous question")
                    if usesCamera {
                        help("camera.shutter.button", "Slide on Camera Control", "Change the value. Press lightly twice to switch between question, speed and volume")
                        help("camera.shutter.button.fill", "Click Camera Control", "Same as volume down")
                        help("hand.tap", "Hold volume up", "Next control")
                        help("hand.tap.fill", "Hold volume down or Camera Control", "Play / pause")
                    }
                }
                Section {
                    help("camera", "Volume down or Camera Control", "Take a picture")
                    help("paperplane", "Volume up", "Send the pictures")
                } header: {
                    Text("Buttons while taking pictures")
                } footer: {
                    Text("Camera Control takes pictures only with the phone camera, not with the pen.")
                }
                Section {
                } footer: {
                    Text("To set up the Action button, open iPhone Settings → Action Button, swipe to Shortcut, choose this app and then \"Next control\". The buttons work while the app is open with the screen on.")
                }
            }
            .navigationTitle("Controls")
        }
        .speechButtons()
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
            Button { player.select(setting) } label: {
                Label(setting.title, systemImage: setting.icon)
                    .fontWeight(isSelected ? .bold : .regular)
                    .foregroundStyle(isSelected ? Color.accentColor : .primary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            Text(value).monospacedDigit().foregroundStyle(.secondary)
            if setting == .playback {
                button(player.isPlaying ? "pause.fill" : "play.fill", player.isPlaying ? "Pause" : "Play") { player.toggle() }
            } else {
                button("minus", "Less") { player.change(setting, by: -1) }
                button("plus", "More") { player.change(setting, by: 1) }
            }
        }
        .buttonStyle(.borderless)
        .listRowBackground(isSelected ? Color.accentColor.opacity(0.18) : nil)
    }

    private var isSelected: Bool { player.setting == setting }

    private var value: String {
        switch setting {
        case .question: player.paragraphs.isEmpty ? "–" : "\(player.index + 1)"
        case .speed:    "\(player.speed)"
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

/// Previous, play or pause, next.
struct Transport: View {
    @ObservedObject private var player = SpeechPlayer.shared

    var body: some View {
        HStack(spacing: 28) {
            button("backward.end.fill", "Previous question") { player.change(.question, by: -1) }
            button(player.isPlaying ? "pause.circle.fill" : "play.circle.fill", player.isPlaying ? "Pause" : "Play", size: 46) { player.toggle() }
            button("forward.end.fill", "Next question") { player.change(.question, by: 1) }
        }
        .buttonStyle(.borderless)
    }

    private func button(_ icon: String, _ label: String, size: CGFloat = 24, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size)).frame(minWidth: 48, minHeight: 48)
        }
        .accessibilityLabel(label)
    }
}

/// The controls at the bottom of the answers.
struct SpeechBar: View {
    @ObservedObject private var player = SpeechPlayer.shared

    var body: some View {
        HStack {
            Button { player.nextSetting() } label: {
                Label(player.setting.title, systemImage: player.setting.icon)
                    .font(.footnote.weight(.semibold))
                    .frame(minHeight: 44)
            }
            .accessibilityHint("Chooses what the volume buttons change")
            Spacer()
            Transport()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .background(.bar)
    }
}
