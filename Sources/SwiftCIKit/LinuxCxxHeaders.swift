public import Foundation

/// C++ in a package on Linux (indexstore-db's, for one) includes `<dispatch/dispatch.h>`, which the toolchain ships under
/// `usr/lib/swift` but no compiler default searches. A manifest cannot pass flags for a dependency, so swift-ci adds
/// `-Xcxx -I<toolchain>/usr/lib/swift -Xcxx -I<toolchain>/usr/lib/swift/Block` to each `swift build`, `test` and `run`
/// it runs on Linux, from the toolchain of the first `swift` on the PATH.
public enum LinuxCxxHeaders {
    static let subcommands: Set<String> = ["build", "test", "run"]

    /// `arguments` with the include flags appended when it is a SwiftPM build on Linux, its toolchain has the headers, and
    /// the command does not already name them; otherwise `arguments` unchanged.
    public static func arguments(
        _ arguments: [String],
        path: String = ProcessInfo.processInfo.environment["PATH"] ?? "",
        onLinux: Bool = FamilyRepin.hostIsLinux
    ) -> [String] {
        guard onLinux, arguments.count >= 2, arguments[0] == "swift", subcommands.contains(arguments[1]),
            let headers = headerDirectory(path: path)
        else { return arguments }
        guard !arguments.contains("-I" + headers) else { return arguments }
        return arguments + ["-Xcxx", "-I" + headers, "-Xcxx", "-I" + headers + "/Block"]
    }

    /// `<toolchain>/usr/lib/swift` of the first `swift` on `path` (through links), when it holds `dispatch/dispatch.h`.
    static func headerDirectory(path: String) -> String? {
        for directory in path.split(separator: ":") where !directory.isEmpty {
            let swift = URL(fileURLWithPath: String(directory)).appendingPathComponent("swift")
            guard FileManager.default.isExecutableFile(atPath: swift.path) else { continue }
            let usr = swift.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
            let headers = usr.appendingPathComponent("lib/swift")
            let dispatch = headers.appendingPathComponent("dispatch/dispatch.h")
            return FileManager.default.fileExists(atPath: dispatch.path) ? headers.path : nil
        }
        return nil
    }
}
