import Foundation
import Darwin

public enum MatrixRefreshFailure: Error, Equatable {
    case busy, unavailable, recordChanged, timedOut, keychainLocked
}

/// Separate from the SDK database lease: protects the Keychain read/journal/
/// HTTP spend/commit transaction before an SDK client exists. App and extension
/// both preserve the regular file's inode, including during repairs.
public final class MatrixRefreshLease {
    private let descriptor: Int32
    private init(descriptor: Int32) { self.descriptor = descriptor }
    deinit { flock(descriptor, LOCK_UN); close(descriptor) }

    static func acquire(at lockURL: URL? = nil) throws -> MatrixRefreshLease {
        let url: URL
        if let lockURL { url = lockURL }
        else {
            #if os(iOS)
            guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.atum.mobile.shared") else {
                throw MatrixRefreshFailure.unavailable
            }
            url = group.appendingPathComponent(MobileRealm.current.custodyName("matrix-refresh.lock"))
            #else
            throw MatrixRefreshFailure.unavailable
            #endif
        }
        let lease: MatrixRefreshLease
        do { lease = try lockRegularFile(at: url) }
        catch MatrixRefreshFailure.unavailable { lease = try repairAndAcquire(at: url) }
        #if os(iOS)
        // Injected paths live in unsigned test sandboxes.
        guard lockURL == nil else { return lease }
        do {
            // The empty lock file carries no secrets. Like the store, it must
            // remain usable on a locked phone after first unlock.
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        } catch {
            throw MatrixRefreshFailure.unavailable
        }
        #endif
        return lease
    }

    private static func lockRegularFile(at url: URL) throws -> MatrixRefreshLease {
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw MatrixRefreshFailure.unavailable }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(fd)
            throw MatrixRefreshFailure.unavailable
        }
        return try lock(fd)
    }

    private static func lock(_ fd: Int32) throws -> MatrixRefreshLease {
        guard fd >= 0 else { throw MatrixRefreshFailure.unavailable }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            throw code == EWOULDBLOCK ? MatrixRefreshFailure.busy : .unavailable
        }
        return MatrixRefreshLease(descriptor: fd)
    }

    private static func repairAndAcquire(at url: URL) throws -> MatrixRefreshLease {
        // The app group directory is stable across repairs. Only the repair
        // path locks it, so normal refreshers can take the new regular inode.
        let directory = url.deletingLastPathComponent()
        let repair = try lock(open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW))
        defer { withExtendedLifetime(repair) {} }
        var info = stat()
        if lstat(url.path, &info) == 0 {
            if info.st_mode & S_IFMT == S_IFREG {
                // Someone may already hold this inode. chmod preserves their lease.
                if info.st_mode & 0o600 != 0o600, chmod(url.path, 0o600) != 0 {
                    throw MatrixRefreshFailure.unavailable
                }
            } else {
                // A nonregular entry never acquired a refresh lease. Retain it
                // beside the replacement, even if it contains stray files.
                let archived = url.appendingPathExtension("damaged-" + UUID().uuidString)
                guard rename(url.path, archived.path) == 0 else {
                    throw MatrixRefreshFailure.unavailable
                }
            }
        } else if errno != ENOENT {
            throw MatrixRefreshFailure.unavailable
        }
        return try lockRegularFile(at: url)
    }
}
