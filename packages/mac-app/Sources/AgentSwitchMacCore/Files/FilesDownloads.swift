import Foundation

/// `Download` in the Files column (docs/files-v0.md §13): another node's files into this Mac's Downloads folder, as a
/// browser saves them — no panel asked; a name already there gets a number (`report 2.xlsx`), as Finder names a copy.
public enum FilesDownloads {
    /// The user's Downloads folder.
    public static func folder() -> URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
    }

    /// `name` in `folder`, or the first of `name 2`, `name 3`… not there (`taken`: whether a path is; the disk by default).
    public static func free(in folder: URL, name: String, taken: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let first = folder.appendingPathComponent(name)
        guard taken(first) else { return first }
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        for n in 2... {
            let next = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            if !taken(next) { return next }
        }
        return first
    }

    /// A name in `folder` taken for a download, at once and for it alone (review #1066): the file made with `O_EXCL`,
    /// so two downloads of one name, or a file put there meanwhile, never share it — the next number is taken instead.
    public static func claim(in folder: URL, name: String) throws -> Claimed {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for _ in 0..<10_000 {
            let url = free(in: folder, name: name)
            let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            if fd >= 0 {
                var info = stat()
                fstat(fd, &info)
                return Claimed(url: url, handle: FileHandle(fileDescriptor: fd, closeOnDealloc: true), device: info.st_dev, inode: info.st_ino)
            }
            if errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO, userInfo: [NSFilePathErrorKey: url.path]) }
        }
        throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: folder.appendingPathComponent(name).path])
    }

    /// A file a download made, open for writing.
    public struct Claimed {
        public let url: URL
        public let handle: FileHandle
        let device: dev_t
        let inode: ino_t

        /// The path is still the file it made (not removed, nor another put in its place).
        public var stillOurs: Bool {
            var info = stat()
            return stat(url.path, &info) == 0 && info.st_dev == device && info.st_ino == inode
        }

        /// Removed when it did not all come — only while the path is still the file it made, never another put there.
        public func discard() {
            try? handle.close()
            guard stillOurs else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// The download's file was replaced by another while it came: not done, and the other left alone.
    public struct Replaced: LocalizedError, Equatable {
        public let name: String
        public var errorDescription: String? { "下载期间“\(name)”被另一个文件替换，未完成下载。" }
    }
}
