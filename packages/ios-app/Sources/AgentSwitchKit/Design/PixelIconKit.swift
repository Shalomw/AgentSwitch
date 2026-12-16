import AgentSwitchLive
import Foundation

public extension PixelIcon {
    /// Maps legacy 1-bit `PixelArt` rows to their flat Pixel Design System v2 `PixelIcon` replacement.
    static func standing(forPixelArt rows: [String]) -> PixelIcon? {
        switch rows {
        case PixelArt.markRows: return .dispatch
        case PixelArt.terminalWindow: return .terminalInline
        case PixelArt.globe: return .globe
        case PixelArt.lock: return .lock
        case PixelArt.share: return .share
        case PixelArt.trash: return .trash
        case PixelArt.picture: return .photo
        default:
            if let harness = PixelArt.agents.first(where: { $0.value == rows })?.key {
                return agent(for: harness)
            }
            return nil
        }
    }
}
