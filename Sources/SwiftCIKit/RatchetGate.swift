public import Foundation
public import ProjectKit

/// Monotonic ratchets and record-numbering gates in `.ci/action.json` (`quality.ratchets`), backed by `ProjectKit.RatchetCore`.
public struct RatchetGateConfig: Codable, Sendable, Equatable {
    /// SE-0458 strict-memory-safety suppression & `// SAFETY:` gate.
    public struct SafetySuppressions: Codable, Sendable, Equatable {
        public var budgetFile: String
        public var include: [String] = ["Sources/**"]
        public var exclude: [String] = ["**/Fixtures/**", "**/Generated/**"]
        public var requireSafetyComment = true
        public var safetyLookback = 5

        public init(
            budgetFile: String = ".github/strict-memory-safety-suppressions.tsv",
            include: [String] = ["Sources/**"],
            exclude: [String] = ["**/Fixtures/**", "**/Generated/**"],
            requireSafetyComment: Bool = true,
            safetyLookback: Int = 5
        ) {
            self.budgetFile = budgetFile
            self.include = include
            self.exclude = exclude
            self.requireSafetyComment = requireSafetyComment
            self.safetyLookback = safetyLookback
        }
    }

    /// Optional SE-0458 unsafe-suppression census & `// SAFETY:` requirement.
    public var safetySuppressions: SafetySuppressions?
    /// Numbered documentation directories (`docs/adr`, `docs/roadmap`, `docs/diary`).
    public var records: [RecordNumbering.DirectoryRule] = []

    public init(
        safetySuppressions: SafetySuppressions? = nil,
        records: [RecordNumbering.DirectoryRule] = []
    ) {
        self.safetySuppressions = safetySuppressions
        self.records = records
    }

    public var isEmpty: Bool { safetySuppressions == nil && records.isEmpty }

    public func evaluate(in root: URL) -> [ProjectDiagnostic] {
        var diagnostics: [ProjectDiagnostic] = []
        if let safety = safetySuppressions {
            let scan = MetricRatchet.scanUnsafeSuppressions(
                in: root,
                include: safety.include,
                exclude: safety.exclude,
                requireSafetyComment: safety.requireSafetyComment,
                safetyLookback: safety.safetyLookback
            )
            diagnostics += scan.missingSafety
            let budgetURL = root.appending(path: safety.budgetFile)
            if let text = try? String(contentsOf: budgetURL, encoding: .utf8) {
                let budget = MetricRatchet.parseTSV(text)
                let measured = scan.countsByFile.mapValues { (primary: $0, secondary: Optional<Int>.none) }
                diagnostics += MetricRatchet.evaluate(
                    measured: measured,
                    budget: budget,
                    ruleID: "safety-suppressions",
                    budgetPath: safety.budgetFile
                )
            }
        }
        if !records.isEmpty {
            diagnostics += RecordNumbering.check(in: root, rules: records)
        }
        return diagnostics
    }
}
