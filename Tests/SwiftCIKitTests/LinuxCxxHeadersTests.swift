import Foundation
import SwiftCIKit
import Testing

/// On Linux, C++ in a package (indexstore-db's) cannot find the toolchain's libdispatch headers on its own; every SwiftPM
/// build swift-ci runs is given them (ADR in README "Linux C++ headers").
struct LinuxCxxHeadersTests {
    private func toolchain(withDispatch: Bool) throws -> (bin: String, usr: String, cleanup: () -> Void) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cxx-headers-\(UUID().uuidString)")
        let usr = root.appendingPathComponent("toolchains/6.4.3/usr")
        let bin = usr.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let swift = bin.appendingPathComponent("swift")
        try Data("#!/bin/sh\n".utf8).write(to: swift)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: swift.path)
        if withDispatch {
            let dispatch = usr.appendingPathComponent("lib/swift/dispatch")
            try FileManager.default.createDirectory(at: dispatch, withIntermediateDirectories: true)
            try Data().write(to: dispatch.appendingPathComponent("dispatch.h"))
            try FileManager.default.createDirectory(
                at: usr.appendingPathComponent("lib/swift/Block"),
                withIntermediateDirectories: true
            )
        }
        return (bin.path, usr.path, { try? FileManager.default.removeItem(at: root) })
    }

    @Test func `a Linux build, test or run gets the toolchain's dispatch and Block headers`() throws {
        let t = try toolchain(withDispatch: true)
        defer { t.cleanup() }
        let path = "/usr/local/sbin:\(t.bin):/usr/bin"
        for subcommand in ["build", "test", "run"] {
            let arguments = LinuxCxxHeaders.arguments(["swift", subcommand, "--build-tests"], path: path, onLinux: true)
            #expect(
                arguments == [
                    "swift", subcommand, "--build-tests",
                    "-Xcxx", "-I\(t.usr)/lib/swift", "-Xcxx", "-I\(t.usr)/lib/swift/Block"
                ]
            )
        }
    }

    @Test func `nothing changes on macOS, for other commands, or when the headers are missing`() throws {
        let with = try toolchain(withDispatch: true)
        defer { with.cleanup() }
        let without = try toolchain(withDispatch: false)
        defer { without.cleanup() }
        let build = ["swift", "build", "-c", "release"]
        #expect(LinuxCxxHeaders.arguments(build, path: with.bin, onLinux: false) == build)
        #expect(LinuxCxxHeaders.arguments(build, path: without.bin, onLinux: true) == build)
        #expect(LinuxCxxHeaders.arguments(build, path: "/nonexistent", onLinux: true) == build)
        for other in [["swift", "format", "lint"], ["swift", "package", "resolve"], ["xcodebuild", "test"], ["swift"]] {
            #expect(LinuxCxxHeaders.arguments(other, path: with.bin, onLinux: true) == other)
        }
    }

    @Test func `a command that already passes the headers is left as written`() throws {
        let t = try toolchain(withDispatch: true)
        defer { t.cleanup() }
        let given = ["swift", "build", "-Xcxx", "-I\(t.usr)/lib/swift"]
        #expect(LinuxCxxHeaders.arguments(given, path: t.bin, onLinux: true) == given)
    }

    @Test func `the first swift on PATH is the toolchain, through a link`() throws {
        let t = try toolchain(withDispatch: true)
        defer { t.cleanup() }
        let links = FileManager.default.temporaryDirectory.appendingPathComponent("cxx-links-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: links) }
        try FileManager.default.createSymbolicLink(
            atPath: links.appendingPathComponent("swift").path,
            withDestinationPath: t.bin + "/swift"
        )
        let arguments = LinuxCxxHeaders.arguments(["swift", "build"], path: links.path + ":/usr/bin", onLinux: true)
        #expect(arguments.suffix(4) == ["-Xcxx", "-I\(t.usr)/lib/swift", "-Xcxx", "-I\(t.usr)/lib/swift/Block"])
    }
}
