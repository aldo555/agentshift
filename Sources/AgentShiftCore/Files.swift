import Darwin
import Foundation

public enum Files {
    /// The path as stored on disk: links resolved and letter case corrected, so
    /// `~/projects/x` and `~/Projects/x` compare as equal.
    public static func real(_ path: String) -> String {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        if fd >= 0 {
            defer { close(fd) }
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(fd, F_GETPATH, &buffer) != -1 { return String(cString: buffer) }
        }
        return URL(filePath: path).standardizedFileURL.path
    }

    public static func contains(_ folder: String, _ path: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    public static func overlaps(_ a: String, _ b: String) -> Bool { contains(a, b) || contains(b, a) }

    /// Space used on disk. Hard-linked files are counted once.
    public static func size(_ path: String) -> Int64 {
        guard let root = strdup(path) else { return 0 }
        defer { free(root) }
        var argv: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return 0 }
        defer { fts_close(stream) }
        var total: Int64 = 0, linked = Set<UInt64>(), n = 0
        while let entry = fts_read(stream) {
            n += 1
            if n % 4096 == 0, Task.isCancelled { return total }
            let info = Int32(entry.pointee.fts_info)
            guard info != FTS_DP, info != FTS_NS, info != FTS_ERR, let st = entry.pointee.fts_statp else { continue }
            if info != FTS_D, st.pointee.st_nlink > 1, !linked.insert(st.pointee.st_ino).inserted { continue }
            total += Int64(st.pointee.st_blocks) * 512
        }
        return total
    }

    public static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    public static func isRealFolder(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    public static func subfolders(_ path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).map { path + "/" + $0 }.filter(isRealFolder)
    }
}
