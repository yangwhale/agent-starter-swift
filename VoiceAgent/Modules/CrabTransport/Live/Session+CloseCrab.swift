import LiveKit

/// 「这个房间里谁会出声」的单一定义。
///
/// 放在 `Session` 上而不是 `CCRoomSlot` 上，是因为**分页里的每个 `AgentView`
/// 拿到的是自己那一页的 `Session`，拿不到对应的槽位**。从 `rooms.active` 取的话，
/// 每一页画的都会是当前页的数据 —— 横滑过去还没切完的那一帧就穿帮了。
///
/// 判据是 `kind == .agent`：语音助手和本体旁路的 token 都签了
/// `with_kind("agent")`，一条抓俩；房间里的真人是 `.standard`，不会被算进来。
extension Session {
    var ccBotParticipants: [Participant] {
        room.remoteParticipants.values.filter { $0.kind == .agent }
    }

    var ccBotAudioTracks: [any AudioTrack] {
        ccBotParticipants
            .flatMap(\.audioTracks)
            .compactMap { $0.track as? (any AudioTrack) }
    }

    /// 这一路在不在出声。语义状态优先，旁路退回服务端的活跃说话人检测。
    var ccIsSpeaking: Bool {
        if case .speaking = agent.agentState { return true }
        return ccBotParticipants.contains(where: \.isSpeaking)
    }
}
