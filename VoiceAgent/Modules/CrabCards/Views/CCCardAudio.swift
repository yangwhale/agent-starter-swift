import A2UICore
import A2UISwiftUI
import BasicCatalogSwiftUI
import SwiftUI

/// 卡片里的讲解录音（官方 `AudioPlayer`，地址是 `cc-file://<附件 id>`）。界面是官方那个，这里只管文件和播放器：
/// - 文件先看本地，没有就补取（同图片 / 视频，`CCFileFetch`）；取的时候先画一个点不动的播放条占位，到了不跳高。
/// - 播放器跟着附件走、不跟着这一行走：滚出屏幕、卡片原地更新，都接着放、进度不丢。
/// - 同一时间只有一处出声：点卡里的播放 ⇒ 别的卡停、bot 正在念的（直播 / 气泡重播）按一下「暂停」；
///   反过来 bot 那边开始出声、按住说话、来电让出 ⇒ 卡里的停。
final class CCCardAudio {
    static let shared = CCCardAudio()
    private static let keep = 6

    private var models: [(key: String, model: A2UIAudioPlayerModel)] = []

    func model(room: String, id: String) -> A2UIAudioPlayerModel {
        let key = "\(room)|\(id)"
        if let i = models.firstIndex(where: { $0.key == key }) { return models[i].model }
        let m = A2UIAudioPlayerModel()
        m.onPlay = { [weak self, weak m] in
            self?.pauseAll(except: m)
            #if os(iOS)
                CCAudioSessionPolicy.shared.reclaimIfYielded(source: "点了卡片里的录音")
            #endif
            CCPlaySyncDriver.shared.pauseAudible(cardRoom: room, reason: "点了卡片里的录音 \(id)")
        }
        models.append((key, m))
        // 只留最近几段；正在放的不动
        if models.count > Self.keep, let i = models.firstIndex(where: { !$0.model.isPlaying && $0.key != key }) {
            models.remove(at: i).model.cleanUp()
        }
        return m
    }

    /// `room` 给了就只停这个房间的卡。
    func pauseAll(room: String? = nil, except keep: A2UIAudioPlayerModel? = nil) {
        for x in models where x.model !== keep && (room.map { x.key.hasPrefix($0 + "|") } ?? true) { x.model.pause() }
    }

    /// 讲课一节的录音（`au-<fid>`）跟这一节气泡的完整音频是同一份：本地已经有那份就直接用，不再下载。
    static func replyFID(_ id: String) -> String? {
        id.hasPrefix("au-") ? String(id.dropFirst(3)) : nil
    }

    static func isLocal(room: String, id: String) -> Bool {
        CCFileStore.shared.fullURL(room: room, id: id) != nil || CCReplyAudioStore.shared.has(room: room, fid: replyFID(id))
    }

    static func localURL(room: String, id: String) -> URL? {
        CCFileStore.shared.fullURL(room: room, id: id) ?? replyFID(id).flatMap { CCReplyAudioStore.shared.url(room: room, fid: $0) }
    }
}

struct CCA2UIAudio: View {
    let node: Node
    @Environment(\.ccA2UISlot) private var slot

    var body: some View {
        if let slot, let id = CCA2UICatalogs.fileID(node.string(for: "url")) {
            CCCardAudioPlayer(node: node, slot: slot, id: id).id(id)
        } else {
            A2UIAudioPlayer(node: node)
        }
    }
}

private struct CCCardAudioPlayer: View {
    let node: Node
    let slot: CCRoomSlot
    let id: String

    @State private var outcome: CCFileFetch.Outcome?
    @State private var round = 0

    var body: some View {
        let model = CCCardAudio.shared.model(room: slot.name, id: id)
        // 播放器装好了就一直能放（原文件后来被清掉也不影响）
        let ready = model.player != nil || CCCardAudio.isLocal(room: slot.name, id: id)
        A2UIAudioPlayer(node: node, model: model)
            .environment(\.a2uiHostManagedAudio, true)
            .disabled(!ready)
            .opacity(ready ? 1 : 0.55)
            .overlay(alignment: .topTrailing) {
                if !ready { status.padding(8) }
            }
            .task(id: "\(ready)#\(round)") {
                guard model.player == nil else { return }
                if let url = CCCardAudio.localURL(room: slot.name, id: id) {
                    model.load(fileURL: url)
                } else {
                    outcome = nil
                    outcome = await CCFileFetch.wait(slot, id: id)
                }
            }
    }

    @ViewBuilder
    private var status: some View {
        switch outcome {
        case .expired:
            Text(verbatim: "录音已过期").font(.system(size: 11)).foregroundStyle(.secondary)
        case .gaveUp:
            Button { round += 1 } label: { Text(verbatim: "没取到，点一下再试").font(.system(size: 11)) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        default:
            ProgressView().controlSize(.mini)
        }
    }
}
