/// The pictures the Live Activity may name, kept past the feed that wanted them (lead #2224): the list the Macs are told
/// (`PushRegister.Look`) changes only when a picture new to it is drawn — not each time another member speaks, or a room
/// comes and goes, or the feed is away for a moment — since each change of it is told to every paired Mac anew. At most
/// `most`: past that the ones least lately wanted go first. Begun again in another look (its pictures are others).
public struct LivePictureKeeping: Sendable {
    /// As many as a Mac takes (`PushRegister.Look`).
    public static let most = 200

    /// Each name kept, with the sync it was last wanted in.
    private var wanted: [String: Int] = [:]
    private var syncs = 0
    private var classic: Bool?

    public init() {}

    /// The names to keep after a sync that wants `now` in look `classic`: every one it wants, then those kept before,
    /// the latest wanted first, `most` in all.
    public mutating func keep(_ now: Set<String>, classic: Bool) -> Set<String> {
        if self.classic != classic { wanted = [:]; self.classic = classic }
        syncs += 1
        for name in now { wanted[name] = syncs }
        if wanted.count > Self.most {
            let latest = wanted.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(Self.most)
            wanted = Dictionary(uniqueKeysWithValues: latest.map { ($0.key, $0.value) })
        }
        return Set(wanted.keys)
    }
}
