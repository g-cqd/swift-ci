public import Foundation

/// The tools quality runs, pinned: a version and, per platform, an archive URL and its SHA-256. A tool is never run
/// unless its archive has the pinned hash and the binary reports the pinned version, so a check cannot change because
/// a tool moved under it. A project can replace the built-in lock with `quality.lock`.
public struct ToolLock: Codable, Sendable, Equatable {
    public var tools: [Tool]

    public struct Tool: Codable, Sendable, Equatable {
        public var name: String
        public var version: String
        /// The archive per platform (``ToolLock/Platform``).
        public var archives: [String: Archive]
        /// The binary inside the archive; `{version}` and `{platform}` are replaced.
        public var binary: String
        /// The arguments of a run before the paths it reads; nil for a formatter, which quality drives itself.
        public var arguments: [String]?

        public init(name: String, version: String, archives: [String: Archive], binary: String, arguments: [String]?) {
            self.name = name
            self.version = version
            self.archives = archives
            self.binary = binary
            self.arguments = arguments
        }

        public struct Archive: Codable, Sendable, Equatable {
            /// `{version}` is replaced.
            public var url: String
            public var sha256: String
            /// The binary inside this archive when it is not the tool's ``Tool/binary``.
            public var binary: String?

            public init(url: String, sha256: String, binary: String? = nil) {
                self.url = url
                self.sha256 = sha256
                self.binary = binary
            }
        }

        public func archive(for platform: Platform) throws -> (url: String, sha256: String) {
            guard let archive = archives[platform.rawValue] else {
                throw SwiftCIError("\(name) \(version) has no archive for \(platform.rawValue) in the lock")
            }
            return (archive.url.replacingOccurrences(of: "{version}", with: version), archive.sha256.lowercased())
        }

        public func binaryPath(for platform: Platform) -> String {
            (archives[platform.rawValue]?.binary ?? binary).replacingOccurrences(of: "{version}", with: version)
                .replacingOccurrences(of: "{platform}", with: platform.rawValue)
        }
    }

    /// A platform archives are published for.
    public enum Platform: String, Sendable, CaseIterable {
        case macOSArm64 = "macos-arm64"
        case linuxX86_64 = "linux-x86_64"

        /// This machine's.
        public static var current: Platform? {
            #if os(macOS) && arch(arm64)
                .macOSArm64
            #elseif os(Linux) && arch(x86_64)
                .linuxX86_64
            #elseif os(Linux) && arch(arm64)
                linuxArm64Fallback(rosetta: FileManager.default.fileExists(atPath: "/proc/sys/fs/binfmt_misc/rosetta"))
            #else
                nil
            #endif
        }

        /// What an arm64 Linux machine uses: no archive is published for it, but one that runs x86_64 programs through Rosetta
        /// (the owner's development VM) runs the Linux x86_64 ones.
        public static func linuxArm64Fallback(rosetta: Bool) -> Platform? {
            rosetta ? .linuxX86_64 : nil
        }
    }

    public func tool(named name: String) throws -> Tool {
        guard let tool = tools.first(where: { $0.name == name }) else {
            // Retired tools say where their checks went.
            let moved = [
                "modeler": "modeler became fcheck 0.5: list fcheck instead (its `check`)"
            ]
            let hint = moved[name].map { "; \($0)" } ?? ""
            throw SwiftCIError(
                "\(name) is not in the tool lock (it has: \(tools.map(\.name).joined(separator: ", ")))\(hint)"
            )
        }
        return tool
    }

    /// Checks every entry is complete: a version, a 64-digit hash per archive, an `https` URL.
    public func validate() throws {
        var names = Set<String>()
        for tool in tools {
            guard names.insert(tool.name).inserted else { throw SwiftCIError("tool lock: \(tool.name) appears twice") }
            guard !tool.version.isEmpty else { throw SwiftCIError("tool lock: \(tool.name) has no version") }
            for (platform, archive) in tool.archives {
                guard Platform(rawValue: platform) != nil else {
                    throw SwiftCIError("tool lock: \(tool.name): unknown platform \(platform)")
                }
                guard archive.sha256.count == 64, archive.sha256.allSatisfy(\.isHexDigit) else {
                    throw SwiftCIError("tool lock: \(tool.name) \(platform): the SHA-256 is not 64 hexadecimal digits")
                }
                guard archive.url.hasPrefix("https://") else {
                    throw SwiftCIError("tool lock: \(tool.name) \(platform): not an https URL")
                }
            }
        }
    }

    public static func decode(_ data: Data) throws -> ToolLock {
        let lock = try JSONDecoder().decode(ToolLock.self, from: data)
        try lock.validate()
        return lock
    }

    /// The lock `configuration` names, else `.ci/tools.lock.json` when there is one, else the built-in one.
    public static func load(root: URL, configuration: Configuration) throws -> ToolLock {
        let named = configuration.quality.lock
        let path = named ?? CIFolder.toolLock
        let url = root.appendingPathComponent(path)
        guard named != nil || FileManager.default.fileExists(atPath: url.path) else { return builtIn }
        do {
            return try decode(try Data(contentsOf: url))
        } catch let error as SwiftCIError {
            throw SwiftCIError("\(path): \(error.description)")
        } catch {
            throw SwiftCIError("\(path): \(error.localizedDescription)")
        }
    }

    // swift-format comes with the toolchain (`swift format`), so it is not locked. The hashes below are those of the
    // published archives, the g-cqd ones from their releases' .sha256 files (dolly, deadwood, fcheck on 2026-12-04), SwiftFormat on 2026-11-24.
    public static let builtIn: ToolLock = {
        func gcqd(
            _ name: String,
            _ version: String,
            mac: String,
            linux: String,
            command: String = "analyze",
            as lockName: String? = nil
        ) -> Tool {
            let base = "https://github.com/g-cqd/\(name)/releases/download/v{version}/\(name)-{version}"
            return Tool(
                name: lockName ?? name,
                version: version,
                archives: [
                    Platform.macOSArm64.rawValue: .init(url: base + "-macos-arm64.tar.gz", sha256: mac),
                    Platform.linuxX86_64.rawValue: .init(url: base + "-linux-x86_64.tar.gz", sha256: linux)
                ],
                binary: "\(name)-{version}-{platform}/\(name)",
                arguments: [command, "--strict", "--no-cache", "--relative-to", "."]
            )
        }
        /// A formatter from its project's releases: the archive, its hash and the binary inside, per platform.
        func upstream(
            _ name: String,
            _ version: String,
            _ base: String,
            mac: (String, String, String),
            linux: (String, String, String)
        ) -> Tool {
            Tool(
                name: name,
                version: version,
                archives: [
                    Platform.macOSArm64.rawValue: .init(url: base + mac.0, sha256: mac.1, binary: mac.2),
                    Platform.linuxX86_64.rawValue: .init(url: base + linux.0, sha256: linux.1, binary: linux.2)
                ],
                binary: name,
                arguments: nil
            )
        }
        return ToolLock(tools: [
            gcqd(
                "arcleak",
                "0.21.8",
                mac: "b892361b569552de958d0947b4e7bac0360283e91364c82c6744b1def6463cd4",
                linux: "c7e4635b341fc50008650d232f6fd70b4c86a138aefaab4785b970bb36ef2786"
            ),
            // arcleak's obligation checks (formerly fcheck 0.4): the same archive, `arcleak obligations`.
            gcqd(
                "arcleak",
                "0.21.8",
                mac: "b892361b569552de958d0947b4e7bac0360283e91364c82c6744b1def6463cd4",
                linux: "c7e4635b341fc50008650d232f6fd70b4c86a138aefaab4785b970bb36ef2786",
                command: "obligations",
                as: "arcleak-obligations"
            ),
            gcqd(
                "deadwood",
                "0.17.9",
                mac: "d2003530a6b7d080ac0a1785e80c6aed7b7e601f2f8e0bccc18c7e649045c3e8",
                linux: "71c0502e253d0429023fb1047a7e98ccbfd4c7a02ee8efc4b03c815b0b6e1e08"
            ),
            gcqd(
                "dolly",
                "0.15.9",
                mac: "a9ce0bae6cb46bdd0cdff810f304de2d76c03f39753345658a82afcbfaae1e2c",
                linux: "b00c6b899cc025ef1788bb48e27d2ea168a59de6e169c92bbcf37212173292af"
            ),
            // fcheck 0.5+ is the former modeler: model checks (`check`), zero-Z3 `verify`, and `proofs`.
            gcqd(
                "fcheck",
                "0.12.23",
                mac: "6cb94f7d5de18392baa9e56cd03ab3ed352a143115b97453fc1cb532e1b34eb0",
                linux: "0cc2e8dfe8197d8e8611cc719449dc1873cc599eb0b26843be30fdd36ee4a44b",
                command: "check"
            ),
            // Local-only (mutation testing on this machine); macOS arm64 is the only published archive.
            Tool(
                name: "litmus",
                version: "1.5.14",
                archives: [
                    Platform.macOSArm64.rawValue: .init(
                        url:
                            "https://github.com/g-cqd/litmus/releases/download/v{version}/litmus-{version}-macos-arm64.tar.gz",
                        sha256: "7958bbb77c7f806fa831ba520680cc0c2a6f67672e76ae2fc911d5e2006c08ef"
                    )
                ],
                binary: "litmus-{version}-{platform}/litmus",
                arguments: nil
            ),
            upstream(
                "swiftlint",
                "0.65.1",
                "https://github.com/realm/SwiftLint/releases/download/{version}/",
                mac: (
                    "portable_swiftlint.zip", "c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0",
                    "swiftlint"
                ),
                linux: (
                    "swiftlint_linux_amd64.zip", "caeed6f4a679c35539ffaf124f6c4ab4a8416917f7d8796279dc52b74026059d",
                    "swiftlint"
                )
            ),
            upstream(
                "swiftformat",
                "0.64.7",
                "https://github.com/nicklockwood/SwiftFormat/releases/download/{version}/",
                mac: (
                    "swiftformat.zip", "e82e224325cbd3403fc7b68caf6c917926dc106de3af875fca4b87e3c4634038", "swiftformat"
                ),
                linux: (
                    "swiftformat_linux.zip", "819aea026e1c630f46b234ed84481e56d9eb3cfe7024cd51b1af55169c8e13bb",
                    "swiftformat_linux"
                )
            )
        ])
    }()
}
