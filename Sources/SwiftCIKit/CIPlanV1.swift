/// Language-neutral `ci-plan/v1` projection of a ``Plan`` for `g-cqd/ci` (`dag-ci.yml`).
///
/// Maps ``Plan`` into the 12-field `ci-plan/v1` wire contract shared with `al ci plan --format ci-plan-v1`:
/// Wave 0 runs the fast fail-fast Linux quality gate (when present); Wave 1 fans out across the remaining
/// Linux and macOS jobs gated on Wave 0.
public struct CIPlanV1: Codable, Sendable, Equatable {
    public struct Wave: Codable, Sendable, Equatable {
        public let wave: Int
        public let failFast: Bool
        public let jobs: [String]

        enum CodingKeys: String, CodingKey {
            case wave
            case failFast = "fail_fast"
            case jobs
        }
    }

    public struct Artifacts: Codable, Sendable, Equatable {
        public let produces: String?
        public let consumes: String?
        public let paths: [String]?
    }

    public struct Job: Codable, Sendable, Equatable {
        public let id: String
        public let wave: Int
        public let runner: String
        public let needs: [String]
        public let command: String
        public let cacheKey: String
        public let affected: Bool
        public let os: String
        public let arch: String
        public let cadence: String
        public let strict: Bool
        public let artifacts: Artifacts

        enum CodingKeys: String, CodingKey {
            case id
            case wave
            case runner
            case needs
            case command
            case cacheKey = "cache_key"
            case affected
            case os
            case arch
            case cadence
            case strict
            case artifacts
        }
    }

    public let schema: String
    public let toolchain: String
    public let waves: [Wave]
    public let jobs: [Job]

    /// Projects `plan` into the canonical `ci-plan/v1` wire format.
    public init(plan: Plan) {
        self.schema = "ci-plan/v1"
        self.toolchain = "swift"

        let all = plan.linux + plan.macOS
        let wave0Source = plan.linux.filter { $0.id == CheckID.quality }
        let wave0IDs = wave0Source.map(\.id)
        let wave0Set = Set(wave0IDs)
        let wave1Source = all.filter { !wave0Set.contains($0.id) }

        var builtWaves: [Wave] = []
        if !wave0IDs.isEmpty {
            builtWaves.append(Wave(wave: 0, failFast: true, jobs: wave0IDs))
        }
        if !wave1Source.isEmpty {
            builtWaves.append(Wave(wave: 1, failFast: false, jobs: wave1Source.map(\.id)))
        }
        self.waves = builtWaves

        let affected = plan.skipped == nil
        let cadence = plan.trigger.rawValue
        self.jobs =
            wave0Source.map { Self.makeJob($0, wave: 0, needs: [], affected: affected, cadence: cadence) }
            + wave1Source.map { Self.makeJob($0, wave: 1, needs: wave0IDs, affected: affected, cadence: cadence) }
    }

    private static func makeJob(
        _ planned: PlannedJob,
        wave: Int,
        needs: [String],
        affected: Bool,
        cadence: String
    ) -> Job {
        let isMacOS = planned.os == .macOS
        let runner = planned.runner.first ?? (isMacOS ? "macos-26" : "ubuntu-24.04")
        let arch = runner.contains("arm") || isMacOS ? "arm64" : "x86_64"
        let artifacts = Artifacts(
            produces: planned.archives ? "swift-ci-dist-\(planned.id)" : nil,
            consumes: nil,
            paths: planned.archives ? [".build/swift-ci/dist"] : nil
        )
        return Job(
            id: planned.id,
            wave: wave,
            runner: runner,
            needs: needs,
            command: "swift-ci run \(planned.id)",
            cacheKey: planned.cache.isEmpty ? "swift-ci-\(planned.id)" : planned.cache,
            affected: affected,
            os: isMacOS ? "macos" : "linux",
            arch: arch,
            cadence: cadence,
            strict: !planned.advisory,
            artifacts: artifacts
        )
    }
}
