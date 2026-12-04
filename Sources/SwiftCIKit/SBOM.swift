public import Foundation

/// Generates a CycloneDX 1.5 JSON SBOM from a Swift package's `Package.resolved` (SLSA / CRA R-SC-3, T-ECO-1): every
/// resolved package with its license, the dependency graph between them when SwiftPM gives it, and the runtime
/// libraries the Linux archives bundle (``RuntimeInventory``), ICU under the identifiers vulnerability databases use.
/// Keeps zero external dependencies so every `swift-ci` release publishes a verifiable dependency inventory alongside
/// its archives and SLSA build provenance attestations.
public enum SBOM {
    struct ResolvedV2: Decodable {
        struct Pin: Decodable {
            struct State: Decodable {
                let revision: String?
                let version: String?
                let branch: String?
            }
            let identity: String
            let kind: String?
            let location: String
            let state: State
        }
        let pins: [Pin]
        let version: Int
    }

    struct Document: Encodable {
        struct Metadata: Encodable {
            struct Component: Encodable {
                let type = "application"
                let name: String
                let version: String
                let bomRef: String

                enum CodingKeys: String, CodingKey {
                    case type, name, version
                    case bomRef = "bom-ref"
                }
            }
            let component: Component
        }
        struct Component: Encodable {
            struct ExternalRef: Encodable {
                let type = "vcs"
                let url: String
            }
            struct License: Encodable {
                /// CycloneDX: `{"expression": "<SPDX>"}`.
                let expression: String
            }
            struct Hash: Encodable {
                let alg = "SHA-256"
                let content: String
            }
            let type = "library"
            let name: String
            let version: String
            let purl: String
            var cpe: String?
            var group: String?
            let licenses: [License]?
            var hashes: [Hash]?
            let externalReferences: [ExternalRef]

            var bomRef: String { purl }

            enum CodingKeys: String, CodingKey {
                case type, name, version, purl, cpe, group, licenses, hashes, externalReferences
                case bomRef = "bom-ref"
            }

            func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(type, forKey: .type)
                try container.encode(bomRef, forKey: .bomRef)
                try container.encode(name, forKey: .name)
                try container.encode(version, forKey: .version)
                try container.encode(purl, forKey: .purl)
                try container.encodeIfPresent(cpe, forKey: .cpe)
                try container.encodeIfPresent(group, forKey: .group)
                try container.encodeIfPresent(licenses, forKey: .licenses)
                try container.encodeIfPresent(hashes, forKey: .hashes)
                try container.encode(externalReferences, forKey: .externalReferences)
            }
        }
        struct Dependency: Encodable {
            let ref: String
            let dependsOn: [String]
        }
        let bomFormat = "CycloneDX"
        let specVersion = "1.5"
        let version = 1
        let metadata: Metadata
        let components: [Component]
        let dependencies: [Dependency]?
    }

    /// What `swift package show-dependencies --format json` prints, as much as the graph needs.
    public struct DependencyNode: Decodable, Sendable {
        public var identity: String
        public var dependencies: [DependencyNode]

        /// identity → the identities it depends on directly, for this node and every node below it; the root's
        /// identity is the package's own.
        public func edges() -> [String: Set<String>] {
            var edges: [String: Set<String>] = [:]
            var pending = [self]
            while let node = pending.popLast() {
                guard edges[node.identity] == nil else { continue }
                edges[node.identity] = Set(node.dependencies.map(\.identity))
                pending.append(contentsOf: node.dependencies)
            }
            return edges
        }
    }

    /// Generates CycloneDX 1.5 JSON data for `name` at `version` from `packageResolved` (if present); `graph` from
    /// ``DependencyNode/edges()`` adds the dependency relationships, `runtime` the bundled libraries of each archive.
    public static func generate(
        name: String,
        version: String,
        packageResolved: URL,
        licenses: [String: String] = [:],
        graph: [String: Set<String>]? = nil,
        runtime: [RuntimeInventory] = []
    ) throws -> Data {
        var components: [Document.Component] = []
        if FileManager.default.fileExists(atPath: packageResolved.path) {
            let raw = try Data(contentsOf: packageResolved)
            let resolved = try JSONDecoder().decode(ResolvedV2.self, from: raw)
            components = resolved.pins
                .sorted { $0.identity < $1.identity }
                .map { pin in
                    let ver = pin.state.version ?? pin.state.revision ?? pin.state.branch ?? "unknown"
                    let purl = Self.purl(location: pin.location, identity: pin.identity, version: ver)
                    return Document.Component(
                        name: pin.identity,
                        version: ver,
                        purl: purl,
                        licenses: licenses[pin.identity].map { [.init(expression: $0)] },
                        externalReferences: [.init(url: pin.location)]
                    )
                }
        }
        let rootReference = "pkg:swift/\(name)@\(version)"
        var dependencies: [Document.Dependency]?
        if let graph {
            let references = Dictionary(
                components.map { ($0.name, $0.bomRef) },
                uniquingKeysWith: { first, _ in first }
            )
            let rootIdentity = graph.keys.first { references[$0] == nil } ?? name.lowercased()
            dependencies = graph.keys.sorted()
                .compactMap { identity in
                    let reference = identity == rootIdentity ? rootReference : references[identity]
                    guard let reference else { return nil }
                    return Document.Dependency(
                        ref: reference,
                        dependsOn: (graph[identity] ?? []).compactMap { references[$0] }.sorted()
                    )
                }
        }
        components += runtimeComponents(runtime)
        let doc = Document(
            metadata: .init(component: .init(name: name, version: version, bomRef: rootReference)),
            components: components,
            dependencies: dependencies
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(doc)
        data.append(0x0A)
        return data
    }

    /// One component per bundled library and toolchain (two archives of one toolchain share them), and ICU itself,
    /// which `lib_FoundationICU.so` contains, under ICU's version and NVD's CPE so a scanner matches ICU advisories.
    static func runtimeComponents(_ inventories: [RuntimeInventory]) -> [Document.Component] {
        var seen: Set<String> = []
        var components: [Document.Component] = []
        let swiftLicense = [Document.Component.License(expression: "Apache-2.0 WITH Swift-exception")]
        for inventory in inventories {
            for library in inventory.libraries {
                let purl =
                    "pkg:github/swiftlang/\(library.project)@\(inventory.toolchain)?file=\(library.file)"
                    + "&sha256=\(library.sha256)"
                guard seen.insert(purl).inserted else { continue }
                components.append(
                    Document.Component(
                        name: library.file,
                        version: inventory.toolchain,
                        purl: purl,
                        group: "swiftlang/\(library.project)",
                        licenses: swiftLicense,
                        hashes: [.init(content: library.sha256)],
                        externalReferences: [.init(url: "https://github.com/swiftlang/\(library.project)")]
                    )
                )
                if let icu = library.icu, seen.insert("icu@\(icu)").inserted {
                    components.append(
                        Document.Component(
                            name: "icu",
                            version: icu,
                            purl: "pkg:generic/icu@\(icu)",
                            cpe: "cpe:2.3:a:unicode:international_components_for_unicode:\(icu):*:*:*:*:*:*:*",
                            group: "unicode-org",
                            licenses: [.init(expression: "Unicode-3.0")],
                            externalReferences: [.init(url: "https://github.com/unicode-org/icu")]
                        )
                    )
                }
            }
        }
        return components
    }

    static func purl(location: String, identity: String, version: String) -> String {
        if let url = URL(string: location), let host = url.host?.lowercased(), host == "github.com" {
            let parts = url.pathComponents.filter { $0 != "/" }
            if parts.count >= 2 {
                let owner = parts[0]
                let repo = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
                return "pkg:swift/github.com/\(owner)/\(repo)@\(version)"
            }
        }
        return "pkg:swift/\(identity)@\(version)"
    }
}
