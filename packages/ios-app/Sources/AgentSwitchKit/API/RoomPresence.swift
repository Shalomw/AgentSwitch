/// Who is in a room and what each is at (#1045, as the Mac's room page: user #543): the members' faces under the room's
/// name, each with its state's dot, and those answering now at the timeline's end, three dots in a bubble.
public extension RoomSeat {
    /// Answering here now: seated, its session working — not at another room's work or its user's, not trying its
    /// service again, not failed, not compacting (the Mac's `typing`).
    var answering: Bool {
        !isUser && here && state == .busy && !elsewhere && !retrying && failedLine == nil && !compacting
    }

    /// The dot on its face: what it is at, as `SeatState.mark` — red once its last turn failed.
    var dot: SeatState.Mark {
        guard here else { return .ended }
        if failedLine != nil, state != .exited { return .red }
        if retrying, state == .busy { return .spinner }
        return state?.mark ?? .ended
    }
}

public extension RoomDetail {
    /// The members answering now; none while the room is paused.
    var typing: [RoomSeat] { room.paused ? [] : seats.filter(\.answering) }

    /// The faces under the room's name: the members seated here, not the user; those that need the user first, then
    /// those at work, then the rest as they sat down.
    var strip: [RoomSeat] {
        let here = seats.filter { !$0.isUser && $0.here }
        func rank(_ s: RoomSeat) -> Int {
            switch s.dot {
            case .amber, .red: 0
            case .spinner: 1
            default: 2
            }
        }
        return here.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
}

public enum RoomTyping {
    /// `@a 正在输入…`, `@a、@b 都在输入…`, past three `@a、@b 等 4 人都在输入…`; nil: nobody (the Mac's words).
    public static func line(_ handles: [String]) -> String? {
        switch handles.count {
        case 0: return nil
        case 1: return "@\(handles[0]) 正在输入…"
        case 2, 3: return handles.map { "@\($0)" }.joined(separator: "、") + " 都在输入…"
        default: return handles.prefix(2).map { "@\($0)" }.joined(separator: "、") + " 等 \(handles.count) 人都在输入…"
        }
    }
}
