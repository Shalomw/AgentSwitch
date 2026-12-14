import Foundation

/// A download as Safari's shows (user #1015): its progress published on the file, which Finder and the Dock's
/// Downloads stack draw on its icon; the stack bounced once the file is there.
@MainActor
final class FilesDownloadProgress {
    private let progress: Progress
    private var ended = false
    private var toldAt = Date.distantPast
    private var toldPercent = -1

    /// `size`: what the list said of the file, until the service says its length.
    init(file: URL, size: Int64) {
        progress = Progress(totalUnitCount: size > 0 ? size : -1)
        progress.kind = .file
        progress.fileOperationKind = .downloading
        progress.fileURL = file
        progress.isCancellable = false
        progress.publish()
    }

    /// The bytes so far, on the file's progress. True when the column's foot line is to say it too: a whole percent
    /// more, or a fifth of a second on (it is not drawn again for every chunk).
    func tell(done: Int64, total: Int64?) -> Bool {
        guard !ended else { return false }
        if let total, total > 0, total != progress.totalUnitCount { progress.totalUnitCount = total }
        progress.completedUnitCount = done
        let percent = progress.totalUnitCount > 0 ? Int(done * 100 / progress.totalUnitCount) : -1
        let now = Date()
        guard percent != toldPercent || now.timeIntervalSince(toldAt) > 0.2 else { return false }
        toldPercent = percent
        toldAt = now
        return true
    }

    /// Done, or given up: the progress off the file; what is told after is dropped.
    func end() {
        guard !ended else { return }
        ended = true
        progress.unpublish()
    }

    /// The Dock's Downloads stack bounces, as it does for a browser's download.
    static func bounce(_ file: URL) {
        DistributedNotificationCenter.default().post(name: Notification.Name("com.apple.DownloadFileFinished"), object: file.resolvingSymlinksInPath().path)
    }
}
