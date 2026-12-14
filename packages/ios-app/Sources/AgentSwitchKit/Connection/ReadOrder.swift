/// Readings of one thing taken in the order they were asked (review #1251, #1276): an answer — a new value,
/// "unchanged", a refusal or an error — to one asked before the one last taken is late, and changes nothing.
public struct ReadOrder: Sendable, Equatable {
    private var asked = 0
    private var taken = 0

    public init() {}

    /// A reading asked: its number.
    public mutating func ask() -> Int {
        asked += 1
        return asked
    }

    /// Its answer came: true when it is still the latest answered, and it is then taken; false when it is late.
    public mutating func take(_ n: Int) -> Bool {
        guard n > taken else { return false }
        taken = n
        return true
    }
}
