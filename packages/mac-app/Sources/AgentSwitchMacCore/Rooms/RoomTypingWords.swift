/// What the members answering now are called (user #543): the line over the box, and each one's face at the
/// timeline's end, which opens its card as a message's face does (user #2442: 显示输入中动画的头像点不动).
public enum RoomTyping {
    /// `@a 正在输入…`, `@a、@b 都在输入…`, past three `@a、@b 等 4 人都在输入…`; nil: nobody.
    public static func line(_ handles: [String]) -> String? {
        switch handles.count {
        case 0: return nil
        case 1: return "@\(handles[0]) 正在输入…"
        case 2, 3: return handles.map { "@\($0)" }.joined(separator: "、") + " 都在输入…"
        default: return handles.prefix(2).map { "@\($0)" }.joined(separator: "、") + " 等 \(handles.count) 人都在输入…"
        }
    }

    /// One face at the timeline's end, as it is read aloud: who is answering, and that it opens the member's card
    /// (review #2444). Each its own, so two answering at once can each be opened.
    public static func face(_ handle: String) -> String { "@\(handle) 正在输入，查看成员详情" }
}
