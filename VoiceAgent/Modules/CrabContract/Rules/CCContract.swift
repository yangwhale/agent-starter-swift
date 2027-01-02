import Foundation

/// 跨端契约常量（来源：`Contracts/app-livekit.v1.json`，见 CloseCrab `docs/app-contract-swift.md`）。
/// 能力探测看 `cc.caps`，版本号用于标识当前对齐的契约版本。
nonisolated enum CCContract {
    static let version = "1.1"
    static let versionAttr = "cc.contract_version"
    static let capsAttr = "cc.caps"

    enum RPC {
        static let commands = "cc.commands"
    }

    enum Cap {
        static let commands = "commands"
    }
}
