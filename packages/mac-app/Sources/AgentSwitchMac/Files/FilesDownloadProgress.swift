import Foundation

/// A download as Safari's shows (user #1015): its progress published on the file, which Finder and the Dock's
/// Downloads stack draw on its icon; the stack bounced once the file is there.
@MainActor
final class FilesDownloadProgress {
    private var progress: Progress?
    private let size: Int64
    private var ended = false
    private var toldAt = Date.distantPast
    private var toldPercent = -1

    /// `size`: what the list said of the file, until the service says its length.
    init(size: Int64) { self.size = size }

    /// The bytes so far of `file` (the name the download claimed), on its published progress — made the first time.
    /// True when the column's foot line is to say it too: a whole percent more, or a fifth of a second on (it is not
    /// drawn again for every chunk).
    func tell(file: URL, done: Int64, total: Int64?) -> Bool {
        guard !ended else { return false }
        let progress = self.progress ?? publish(file)
        if let total, total > 0, total != progress.totalUnitCount { progress.totalUnitCount = total }
        progress.completedUnitCount = done
        let percent = progress.totalUnitCount > 0 ? Int(done * 100 / progress.totalUnitCount) : -1
        let now = Date()
        guard percent != toldPercent || now.timeIntervalSince(toldAt) > 0.2 else { return false }
        toldPercent = percent
        toldAt = now
        return true
    }

    private func publish(_ file: URL) -> Progress {
        let made = Progress(totalUnitCount: size > 0 ? size : -1)
        made.kind = .file
        made.fileOperationKind = .downloading
        made.fileURL = file
        made.isCancellable = false
        made.publish()
        progress = made
        return made
    }

    /// Done, or given up: the progress off the file; what is told after is dropped.
    func end() {
        guard !ended else { return }
        ended = true
        progress?.unpublish()
    }

    /// The Dock's Downloads stack bounces, as it does for a browser's download.
    static func bounce(_ file: URL) {
        DistributedNotificationCenter.default().post(name: Notification.Name("com.apple.DownloadFileFinished"), object: file.resolvingSymlinksInPath().path)
    }
}
