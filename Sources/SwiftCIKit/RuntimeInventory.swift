public import Foundation

/// The runtime libraries a Linux release archive bundles beside its executable (``LinuxRuntime``), as the archive job
/// records them in `<archive>.runtime.json` for the release SBOM (``SBOM``) and the artifact scan.
///
/// Every library comes from the toolchain that built the archive, so its version is the toolchain's; ICU is the
/// exception that matters: `lib_FoundationICU.so` carries its own ICU release (76.1 in Swift 6.4), which vulnerability
/// databases know by ICU's version, not Swift's, so it is read from the library itself.
public struct RuntimeInventory: Codable, Sendable, Equatable {
    public struct Library: Codable, Sendable, Equatable {
        /// The file name in the archive (`libswiftCore.so`).
        public var file: String
        public var sha256: String
        /// The swiftlang repository it is built from (`swift`, `swift-foundation`, …).
        public var project: String
        /// For `lib_FoundationICU.so`: the ICU release it contains (`76.1`).
        public var icu: String?
    }

    public var archive: String
    /// The toolchain's tag: `swift-6.4.2-RELEASE`.
    public var toolchain: String
    public var libraries: [Library]

    /// The inventory of the runtime libraries (`*.so`) in an unpacked archive's `folder`.
    public static func read(folder: URL, archive: String, toolchain: String) throws -> RuntimeInventory {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".so") || $0.contains(".so.") }
            .sorted()
        let libraries = try names.map { file in
            let url = folder.appendingPathComponent(file)
            return Library(
                file: file,
                sha256: try Shell.sha256(of: url),
                project: project(of: file),
                icu: file == "lib_FoundationICU.so" ? icuVersion(library: Array(try Data(contentsOf: url))) : nil
            )
        }
        return RuntimeInventory(archive: archive, toolchain: toolchain, libraries: libraries)
    }

    /// The inventories of the Linux archives (`*-linux-*.tar.gz`) in `assets`, each unpacked into a temporary
    /// directory: what an artifact scan of a published release reads (an older release has no sidecar).
    public static func read(assets: URL, toolchain: String = "unknown") throws -> [RuntimeInventory] {
        let files = FileManager.default
        let archives = try files.contentsOfDirectory(atPath: assets.path)
            .filter { $0.contains("-linux-") && $0.hasSuffix(".tar.gz") }
            .sorted()
        return try archives.map { archive in
            let scratch = files.temporaryDirectory.appendingPathComponent("swift-ci-runtime-\(UUID().uuidString)")
            try files.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: scratch) }
            try Shell.run(["tar", "-xzf", assets.appendingPathComponent(archive).path, "-C", scratch.path])
            let folder = scratch.appendingPathComponent(String(archive.dropLast(".tar.gz".count)))
            return try read(folder: folder, archive: archive, toolchain: toolchain)
        }
    }

    /// The sidecar's name for `archive`.
    public static func fileName(archive: String) -> String { archive + ".runtime.json" }

    /// `swift-6.4.2-RELEASE` from `swift --version` (`Swift version 6.4.2 (swift-6.4.2-RELEASE)`); nil when it names
    /// no tag (a development toolchain).
    public static func toolchainTag(swiftVersion output: String) -> String? {
        guard let open = output.range(of: "(swift-") else { return nil }
        let tag = output[output.index(after: open.lowerBound)...].prefix { $0 != ")" && $0 != " " }
        return tag.isEmpty ? nil : String(tag)
    }

    /// The swiftlang repository a toolchain library is built from.
    public static func project(of file: String) -> String {
        switch file {
            case "lib_FoundationICU.so": "swift-foundation-icu"
            case "libFoundationEssentials.so", "libFoundationInternationalization.so", "lib_FoundationCShims.so":
                "swift-foundation"
            case _ where file.hasPrefix("libFoundation"): "swift-corelibs-foundation"
            case "libdispatch.so", "libBlocksRuntime.so", "libswiftDispatch.so": "swift-corelibs-libdispatch"
            case "libXCTest.so": "swift-corelibs-xctest"
            case "libTesting.so", "lib_TestingInterop.so": "swift-testing"
            default: "swift"
        }
    }

    /// The ICU release `lib_FoundationICU.so` contains: its data package is named `icudt<major>l`, and the full
    /// version is the NUL-terminated string `<major>.<minor>[.<patch>]` beside it. Nil when neither is found.
    public static func icuVersion(library bytes: [UInt8]) -> String? {
        // Only the short NUL-terminated runs that can be either string become Strings: those starting with a digit or
        // `i` and at most 16 bytes long (`icudt76l-brkitr` is 15); the library is tens of megabytes.
        var strings: [String] = []
        var start = 0
        for (index, byte) in bytes.enumerated() {
            if byte == 0 {
                let length = index - start
                if length > 0, length <= 16,
                    bytes[start] == UInt8(ascii: "i") || (0x30 ... 0x39).contains(bytes[start])
                {
                    strings.append(String(decoding: bytes[start ..< index], as: UTF8.self))
                }
                start = index + 1
            } else if byte < 0x20 || byte >= 0x7F {
                // A string is a run of printable bytes ending at a NUL, as `strings` reads them.
                start = index + 1
            }
        }
        guard
            let data = strings.first(where: {
                $0.hasPrefix("icudt") && $0.count >= 8 && $0.dropFirst(5).prefix(2).allSatisfy(\.isNumber)
            })
        else { return nil }
        let major = String(data.dropFirst(5).prefix(2))
        let version = strings.first { text in
            guard text.hasPrefix(major + "."), text.count <= 10 else { return false }
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            return (2 ... 3).contains(parts.count) && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        }
        return version ?? major
    }
}
