import Foundation

/// Timestamped lines on stderr. Under launchd/`brew services` this ends up in the log file.
public enum Log {
    public static func info(_ message: String) {
        let line = "\(Date().formatted(.iso8601)) \(message)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}
