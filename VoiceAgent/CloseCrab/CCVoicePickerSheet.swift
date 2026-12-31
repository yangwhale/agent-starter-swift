import AVFoundation
import Observation
import SwiftUI

/// 离线试听内置的 TTS 音色样本。不直接改 `AVAudioSession` 类别，沿用 `CCAudioSessionPolicy` 管着的会话。
@MainActor
@Observable
final class CCVoiceDemoPlayer {
    private(set) var playingName: String?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var stopTask: Task<Void, Never>?

    func toggle(_ name: String) {
        if playingName == name { stop(); return }
        stop()
        guard let url = Self.demoURL(for: name) else { return }
        #if os(iOS)
            if CCAudioSessionPolicy.shared.isYielded {
                CCAudioSessionPolicy.shared.reclaimIfYielded(source: "试听声音")
            }
        #endif
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.prepareToPlay()
            guard p.play() else { return }
            player = p
            playingName = name
            let dur = p.duration
            stopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(dur + 0.1))
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        } catch {
            print("[CCVoiceDemo] 放不了 \(name)：\(error.localizedDescription)")
        }
    }

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        player?.stop()
        player = nil
        playingName = nil
    }

    static func demoURL(for name: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: "mp3", subdirectory: "VoiceDemos")
            ?? Bundle.main.url(forResource: name, withExtension: "mp3")
    }
}

/// 长按 / 右键 bot 弹出的「换声音」页面。名单与试听音频打在 App 包内，离线可听。
struct CCVoicePickerSheet: View {
    let room: String

    @Environment(\.dismiss) private var dismiss
    @State private var preview = CCVoiceDemoPlayer()
    @State private var saving: String?
    @State private var errorMessage: String?

    private static let catalog: CCBotProfileRules.VoiceCatalog = loadCatalog()

    private var currentVoice: String? { CCRoomDirectory.shared.voices[room] }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(verbatim: errorMessage)
                            .font(.system(size: 13))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.orange.opacity(0.12))
                }
                List {
                    if let unlisted = CCBotProfileRules.unlistedCurrentVoice(current: currentVoice, in: Self.catalog) {
                        Section {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: unlisted)
                                        .font(.system(size: 16, weight: .medium))
                                    Text(verbatim: "不在可选名单中，切换后无法选回")
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        } header: {
                            Text(verbatim: "当前声音")
                        }
                    }
                    section(title: "女声 \(Self.catalog.female.count) 个", items: Self.catalog.female)
                    section(title: "男声 \(Self.catalog.male.count) 个", items: Self.catalog.male)
                }
                #if os(iOS)
                    .listStyle(.insetGrouped)
                #else
                    .listStyle(.inset)
                #endif
            }
            .navigationTitle(Text(verbatim: "\(CCBotName.display(room)) 的声音"))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button { dismiss() } label: { Text(verbatim: "完成") }
                    }
                }
        }
        .frame(minWidth: 320, idealWidth: 360, minHeight: 460, idealHeight: 540)
        .onDisappear { preview.stop() }
        .task {
            if CCRoomDirectory.shared.voices[room] == nil {
                await CCRoomDirectory.shared.refresh()
            }
        }
    }

    private func section(title: String, items: [CCBotProfileRules.VoiceOption]) -> some View {
        Section {
            ForEach(items) { voice in
                row(voice)
            }
        } header: {
            Text(verbatim: title)
        }
    }

    private func row(_ voice: CCBotProfileRules.VoiceOption) -> some View {
        let selected = CCBotProfileRules.isSameVoice(currentVoice, voice.name)
        let playing = preview.playingName == voice.name
        return HStack(spacing: 12) {
            Button {
                select(voice.name)
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: voice.name)
                            .font(.system(size: 16, weight: .medium))
                        Text(verbatim: voice.trait)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if saving == voice.name {
                        ProgressView().controlSize(.small)
                    } else if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(saving != nil)

            Button {
                preview.toggle(voice.name)
            } label: {
                Image(systemName: playing ? "stop.circle.fill" : "play.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(playing ? Color.accentColor : .secondary)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text(verbatim: playing ? "停止试听 \(voice.name)" : "试听 \(voice.name)"))
        }
    }

    private func select(_ name: String) {
        if CCBotProfileRules.isSameVoice(currentVoice, name) {
            preview.stop()
            dismiss()
            return
        }
        guard saving == nil else { return }
        errorMessage = nil
        saving = name
        Task {
            let err = await CCBotProfileSync.shared.setVoice(name, for: room)
            saving = nil
            if let err {
                errorMessage = err
            } else {
                preview.stop()
                dismiss()
            }
        }
    }

    private static func loadCatalog() -> CCBotProfileRules.VoiceCatalog {
        let url = Bundle.main.url(forResource: "cc-voice-voices", withExtension: "json", subdirectory: "VoiceDemos")
            ?? Bundle.main.url(forResource: "cc-voice-voices", withExtension: "json")
        guard let url, let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(CCBotProfileRules.VoiceCatalog.self, from: data) else {
            return .empty
        }
        return decoded
    }
}
