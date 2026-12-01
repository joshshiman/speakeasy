import Darwin
import Foundation

/// Reading and writing one markdown file, and nothing else.
///
/// This is the layer v1 got wrong in two ways that cost a user typed text:
/// `ensureFileExists()` wrote a starter deck whenever the file was missing
/// (`Model.swift:958-1004`), and `saveNow()` used `Data.write(options: .atomic)`
/// on a path it had just re-created, so "the file is gone" and "the file has
/// something in it" were the same state. Here the file is only ever written by
/// `write`, from bytes the caller already holds, and a missing file is simply
/// written — never greeted with content of our own.
///
/// ## Why a hand-rolled atomic write
///
/// `Data.write(options: .atomic)` does create a temp file and rename it, but it
/// has three gaps for this app: it does not `fsync` the bytes before the rename,
/// so a crash can leave the new name pointing at an empty file; it does not
/// preserve the original's permissions (a deck chmod'd to `0644` after being
/// created `0600` comes back `0600`); and it reports failures through
/// `NSError` with no way to say *which* path was involved. The replacement is
/// explicit, in the same directory as the target so the rename cannot cross a
/// filesystem, and is pinned by checks:
///
/// 1. write the whole document to `.<prefix><uuid>` in the target's directory;
/// 2. `fchmod` it to the original's mode (or `0644` for a new file);
/// 3. `fsync` the descriptor, then close;
/// 4. `rename(2)` over the target — the only moment the old file disappears;
/// 5. `fsync` the directory so the rename itself is durable.
///
/// Any failure before step 4 unlinks the temp file and throws; the old file is
/// untouched. Any failure at step 4 goes the same way, because the temp file is
/// still the only thing with the new bytes in it.
///
/// ## A file the user made read-only is not ours to replace
///
/// `rename(2)` over a read-only file succeeds — permission to replace a name
/// lives on the directory, not on the file — which would quietly discard a file
/// someone had deliberately protected. So the writer refuses before writing a
/// byte. This is also what makes "a failed save leaves the old file intact"
/// testable: `chmod 0444` the deck, type, and the store must throw rather than
/// swap it.
enum DocumentFile {

    /// Prefix for the sibling temp files. Dot-prefixed so Finder and `ls` keep
    /// them out of the way, and distinctive so cleanup can never touch a deck.
    static let tempPrefix = ".speakeasy-tmp-"

    /// Enough to prove (size, mtime) on every read and write.
    ///
    /// Nanoseconds and the inode are here on purpose. A `Date` from
    /// `FileManager` can lose sub-second precision, and a rewrite of the same
    /// size inside the same second is exactly what "edit in another app, then
    /// save" looks like. `st_ino` also catches a file replaced wholesale by a
    /// rename, which keeps neither size nor mtime meaningful.
    struct Stamp: Equatable {
        var size: Int
        var seconds: Int
        var nanoseconds: Int
        var inode: UInt64
        var device: Int32

        init(_ info: stat) {
            size = Int(info.st_size)
            seconds = Int(info.st_mtimespec.tv_sec)
            nanoseconds = Int(info.st_mtimespec.tv_nsec)
            inode = UInt64(info.st_ino)
            device = info.st_dev
        }
    }

    // MARK: - Reading

    /// The file's text and the stamp to compare against later.
    ///
    /// Missing, unreadable and not-UTF-8 are all `unreadable`, and none of them
    /// produce a document: there is no fallback here, by design (FORMAT.md rule
    /// 8). A leading BOM is stripped because it is a marker, not content, and
    /// the format is "UTF-8, no BOM"; everything else — CRLF, trailing spaces,
    /// odd blank lines — is handed back exactly as the file has it, so the
    /// editor shows what is really on disk.
    static func read(_ url: URL) throws -> (text: String, stamp: Stamp) {
        var info = stat()
        guard stat(url.path, &info) == 0 else {
            throw DocumentError.unreadable(url, underlying: "no such file")
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw DocumentError.unreadable(url, underlying: "not a regular file")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw DocumentError.unreadable(url, underlying: error.localizedDescription)
        }
        guard var text = String(data: data, encoding: .utf8) else {
            throw DocumentError.unreadable(url, underlying: "the file is not valid UTF-8")
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        guard let stamp = stamp(at: url) else {
            throw DocumentError.unreadable(url, underlying: "the file disappeared while it was being read")
        }
        return (text, stamp)
    }

    static func stamp(at url: URL) -> Stamp? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return Stamp(info)
    }

    /// The file's permission bits, if it exists.
    static func permissions(at url: URL) -> mode_t? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return info.st_mode & 0o7777
    }

    static func exists(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0
    }

    /// Whether two paths name the same file. Used to tell a case-only rename
    /// (`notes.md` → `Notes.md`) from a collision with a different deck on a
    /// case-insensitive volume, without guessing at the volume's rules.
    static func sameFile(_ first: URL, _ second: URL) -> Bool {
        guard let a = stamp(at: first), let b = stamp(at: second) else { return false }
        return a.device == b.device && a.inode == b.inode
    }

    // MARK: - Writing

    /// Replace `url` with `text`, atomically, and return the new stamp.
    ///
    /// Creates the parent directory if it is missing, because the first save of
    /// an untitled deck is allowed to be the thing that makes the folder. If
    /// `url` is a symlink the bytes go to its target, so saving a deck that
    /// lives in iCloud or a synced folder does not replace the link with a
    /// plain file.
    @discardableResult
    static func write(_ text: String, to url: URL) throws -> Stamp {
        let target = realTarget(for: url)
        let directory = target.deletingLastPathComponent()

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw DocumentError.notWritable(url, underlying: error.localizedDescription)
        }

        // A read-only file is a decision someone made; do not rename over it.
        var bits: mode_t = 0o644
        if let existing = permissions(at: target) {
            guard canReplace(target, mode: existing) else {
                throw DocumentError.notWritable(url, underlying: "the file is read-only")
            }
            bits = existing
        }

        // Leftovers from a save that crashed. Ignored by every read (they are
        // never named the document), and swept here while we are in the folder.
        cleanStaleTemps(in: directory)

        let temp = directory.appendingPathComponent(tempPrefix + UUID().uuidString)
        guard let data = text.data(using: .utf8) else {
            throw DocumentError.notWritable(url, underlying: "the text could not be encoded as UTF-8")
        }

        let descriptor = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL, bits)
        guard descriptor >= 0 else {
            throw DocumentError.notWritable(url, underlying: reason(errno))
        }

        // `open`'s mode is filtered through the process umask; `fchmod` is not,
        // so the file ends up with exactly the original's bits.
        var failure: String?
        if Darwin.fchmod(descriptor, bits) != 0 {
            failure = reason(errno)
        }
        if failure == nil, !writeAll(descriptor, data) {
            failure = reason(errno)
        }
        if failure == nil, Darwin.fsync(descriptor) != 0 {
            failure = reason(errno)
        }
        if Darwin.close(descriptor) != 0, failure == nil {
            failure = reason(errno)
        }
        if let failure {
            _ = Darwin.unlink(temp.path)
            throw DocumentError.notWritable(url, underlying: failure)
        }

        guard Darwin.rename(temp.path, target.path) == 0 else {
            let failure = reason(errno)
            _ = Darwin.unlink(temp.path)
            throw DocumentError.notWritable(url, underlying: failure)
        }
        syncDirectory(directory)

        guard let stamp = stamp(at: target) else {
            throw DocumentError.notWritable(url, underlying: "the file is missing immediately after the save")
        }
        return stamp
    }

    /// Rename without touching the bytes: used by `setName`, which must keep the
    /// same document (and its permissions, its inode and its stamp).
    static func move(_ url: URL, to destination: URL) throws {
        guard Darwin.rename(url.path, destination.path) == 0 else {
            throw DocumentError.notWritable(url, underlying: reason(errno))
        }
        syncDirectory(destination.deletingLastPathComponent())
    }

    // MARK: - Crash leftovers

    /// Remove temp files a crashed save left in this directory.
    ///
    /// Age is checked so that this can never delete the temp file of a save in
    /// flight: our own temp is created microseconds before the rename, and
    /// anything younger than `minimumAge` is left alone.
    static func cleanStaleTemps(in directory: URL, minimumAge: TimeInterval = 5) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        let cutoff = Date().addingTimeInterval(-minimumAge)
        for name in names where name.hasPrefix(tempPrefix) {
            let candidate = directory.appendingPathComponent(name)
            let modified = (try? candidate.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            if let modified, modified > cutoff { continue }
            try? FileManager.default.removeItem(at: candidate)
        }
    }

    // MARK: - Pieces

    /// Writes go to the symlink's target, so the link survives. A path that is
    /// not a link comes back as itself, with any `/var` → `/private/var` style
    /// indirection resolved once so two spellings of the same folder compare
    /// equal.
    private static func realTarget(for url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    /// Whether we may replace this file. `access` is the honest question ("can
    /// this process write it?"); the mode-bit test keeps the answer the same
    /// when the process happens to be root, where `access` always says yes.
    private static func canReplace(_ url: URL, mode: mode_t) -> Bool {
        guard mode & 0o222 != 0 else { return false }
        return Darwin.access(url.path, W_OK) == 0
    }

    private static func writeAll(_ descriptor: Int32, _ data: Data) -> Bool {
        var offset = 0
        return data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return true }
            while offset < data.count {
                let written = Darwin.write(descriptor, base.advanced(by: offset), data.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += written
            }
            return true
        }
    }

    /// Durability of the rename itself. Best-effort: if the platform will not
    /// let us open the directory, the bytes are still fsynced and renamed.
    private static func syncDirectory(_ directory: URL) {
        let descriptor = Darwin.open(directory.path, O_RDONLY)
        guard descriptor >= 0 else { return }
        _ = Darwin.fsync(descriptor)
        _ = Darwin.close(descriptor)
    }

    private static func reason(_ code: Int32) -> String {
        String(cString: strerror(code))
    }
}
