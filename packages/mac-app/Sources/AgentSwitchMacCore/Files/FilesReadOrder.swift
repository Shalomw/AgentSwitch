import Foundation

/// The order the Files column's folder reads are taken in (review #1886, #1892, #1895): one count of reads asked; a
/// read is taken only when it was asked after the last one taken under every name it goes by — what was asked for
/// (where the viewer starts: "") and the folder it came back as — all compared before any is written.
public struct FilesReadOrder: Sendable {
    private var asked = 0
    private var taken: [String: Int] = [:]

    public init() {}

    /// A read asked: its number.
    public mutating func ask() -> Int {
        asked += 1
        return asked
    }

    /// Read `n` taken under `names`, when it is later than every one taken under any of them; false (nothing written)
    /// when it is not.
    public mutating func take(_ n: Int, as names: [String]) -> Bool {
        guard names.allSatisfy({ n > (taken[$0] ?? 0) }) else { return false }
        for name in names { taken[name] = n }
        return true
    }
}
