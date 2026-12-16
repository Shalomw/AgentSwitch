import Foundation

/// Reads of one thing taken in the order they were sent (review #2639; as Android's #2590, #2593): an answer to a read
/// sent before one already taken — on the network that went, and slower — is not taken over it, nor written over it in
/// the cache, and a read sent before that fails is given the one taken. A thing is a read's path and query as sent
/// (review #2624: not one written alike from other parts); the cache's thing, the path it keeps a copy under.
///
/// Numbered where a read really goes out: one shared by others (ReadCoalescer) is one read, and they take what it comes
/// to (review #2622). A 304 says only that the asker's own copy holds, so it is not given to another, nor taken; an
/// answer taken is kept only while a read sent before it is still on its way (review #2623).
public actor ReadsInOrder {
    public init() {}

    private var last = 0
    private struct Thing {
        var waiting: Set<Int> = []
        var taken: (n: Int, answer: ReadCoalescer.Answer)?
        /// The copy a 304 said held, the read it answered and the 304 itself (review #2699): an answer to a read sent
        /// before it that is another copy is not taken over it; one before it that asked about the same copy and only
        /// failed is given it (review #2745).
        var confirmed: (n: Int, etag: String, answer: ReadCoalescer.Answer)?
    }
    private var things: [String: Thing] = [:]

    /// A read of `keys` going out now: its number.
    func begin(_ keys: [String]) -> Int {
        last += 1
        for key in keys { things[key, default: Thing()].waiting.insert(last) }
        return last
    }

    /// What read `n` comes to.
    enum Outcome {
        /// Its own result, or the answer to one sent after it.
        case use(Result<ReadCoalescer.Answer, Error>)
        /// A 304 for a copy that is no longer the one taken, or an answer sent before a 304 for another copy: to be read
        /// again whole, on the connection there is now.
        case again
    }

    /// What read `n` of `key` comes to: its own result, unless a read sent after it was answered first, when it is
    /// that answer — for a failure of its own too. A 304 for `sent` (its If-None-Match) while the answer taken is
    /// another copy (review #2655: an older read's 200 B came in between) holds for a copy no one has now: `again`.
    /// `cacheKey`: the thing the cache keeps it under; `save` is called, here, so two copies are written in their
    /// order, with an answer of `n` that is the newest the cache's thing has.
    func end(_ n: Int, key: String, cacheKey: String?, sent: String?, _ result: Result<ReadCoalescer.Answer, Error>,
             save: (Data) -> Void) -> Outcome {
        let outcome = settle(n, key, sent: sent, result)
        if let cacheKey {
            // One read again takes nothing here either: the one it reads takes its place.
            if outcome.again {
                release(n, cacheKey)
            } else if settle(n, cacheKey, sent: nil, result).took, case .success(let answer) = result, answer.response.statusCode == 200 {
                save(answer.data)
            }
        }
        return outcome.again ? .again : .use(outcome.result)
    }

    private func release(_ n: Int, _ key: String) {
        guard var thing = things[key] else { return }
        thing.waiting.remove(n)
        things[key] = thing.waiting.isEmpty ? nil : thing
    }

    private func settle(_ n: Int, _ key: String, sent: String?, _ result: Result<ReadCoalescer.Answer, Error>)
        -> (result: Result<ReadCoalescer.Answer, Error>, took: Bool, again: Bool) {
        var thing = things[key] ?? Thing()
        thing.waiting.remove(n)
        defer { things[key] = thing.waiting.isEmpty ? nil : thing }
        let later = thing.taken.flatMap { $0.n > n ? $0.answer : nil }
        if case .success(let answer) = result, answer.response.statusCode == 304, later == nil, let sent {
            if let taken = thing.taken, taken.answer.response.value(forHTTPHeaderField: "ETag") != sent { return (result, false, true) }
            // It holds for the copy sent: the newest such word kept while reads before it are on their way.
            if (thing.confirmed?.n ?? 0) < n { thing.confirmed = (n, sent, answer) }
        }
        switch result {
        case .success(let answer) where Self.says(answer):
            if let later { return (.success(later), false, false) }
            // Sent before a 304 that said another copy holds (review #2699 ②): which is the newer is not known — read
            // again whole.
            if let confirmed = thing.confirmed, confirmed.n > n, answer.response.value(forHTTPHeaderField: "ETag") != confirmed.etag {
                return (result, false, true)
            }
            thing.taken = (n, answer)
            return (result, true, false)
        case .failure(let error) where error is CancellationError || (error as? URLError)?.code == .cancelled:
            // Let go of by its asker: its own.
            return (result, false, false)
        default:
            if let later { return (.success(later), false, false) }
            // Asked about the copy a read sent after it has already heard holds (review #2745: the same request on the
            // network that went, slower): its failure, or the Mac's trouble of the moment, is no news to the page
            // that has that copy — the 304 is.
            if let sent, let confirmed = thing.confirmed, confirmed.n > n, confirmed.etag == sent, Self.lost(result) {
                return (.success(confirmed.answer), false, false)
            }
            return (result, false, false)
        }
    }

    /// An answer that says what the thing is, for any asker: one with what is there (2xx), or that it is not to be had
    /// (4xx). Not a 304 (only the asker's own copy holds), nor a 5xx (the Mac's trouble of the moment).
    private static func says(_ answer: ReadCoalescer.Answer) -> Bool {
        let status = answer.response.statusCode
        return (200..<300).contains(status) || (400..<500).contains(status)
    }

    /// No answer of the Mac's about the thing: the network failed on the way, or a 5xx. Not a certificate that is not
    /// the paired one, nor any other trouble that says something about the phone or the Mac (review #2794): that is
    /// the read's own to give.
    private static func lost(_ result: Result<ReadCoalescer.Answer, Error>) -> Bool {
        switch result {
        case .success(let answer): return (500..<600).contains(answer.response.statusCode)
        case .failure(let error): return (error as? APIError)?.isNetworkFailure == true
        }
    }

    /// The things kept (tests): none once every read is back.
    var kept: Int { things.count }
}
