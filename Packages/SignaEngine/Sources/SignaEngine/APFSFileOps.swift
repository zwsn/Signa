import Darwin
import Foundation

public enum APFSFileOps {
    /// Clones a file or directory using APFS copy-on-write (`clonefile`), falling back to `FileManager.copyItem` on other volumes.
    public static func cloneOrCopy(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        let parent = destination.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }

        let rc = source.withUnsafeFileSystemRepresentation { srcPath -> Int32 in
            guard let srcPath else { return -1 }
            return destination.withUnsafeFileSystemRepresentation { dstPath -> Int32 in
                guard let dstPath else { return -1 }
                return clonefile(srcPath, dstPath, 0)
            }
        }
        if rc == 0 {
            return
        }
        try fm.copyItem(at: source, to: destination)
    }
}
