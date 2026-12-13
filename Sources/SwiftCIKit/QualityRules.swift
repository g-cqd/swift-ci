public import Foundation
public import ProjectKit

/// Declarative source-code rules in `.ci/action.json` (`quality.rules`), backed by `ProjectKit.SourceRules`.
public struct QualityRulesConfig: Codable, Sendable, Equatable {
    /// Built-in family rule presets (`no-gcd`, `no-traps`, `no-swift-regex`, `no-strtod`, `no-work-markers`,
    /// `no-as-any`, `no-unsafely-unwrapped`).
    public var presets: [SourceRule.Preset] = []
    /// Default include globs applied to `presets`.
    public var include: [String] = ["Sources/**"]
    /// Default exclude globs applied to `presets`.
    public var exclude: [String] = ["**/Fixtures/**", "**/Generated/**"]
    /// Project-specific declarative rules (`forbid`, `require-per-file`, `max-lines`).
    public var custom: [SourceRule] = []

    public init(
        presets: [SourceRule.Preset] = [],
        include: [String] = ["Sources/**"],
        exclude: [String] = ["**/Fixtures/**", "**/Generated/**"],
        custom: [SourceRule] = []
    ) {
        self.presets = presets
        self.include = include
        self.exclude = exclude
        self.custom = custom
    }

    public var isEmpty: Bool { presets.isEmpty && custom.isEmpty }

    /// Expands presets and custom rules into the canonical ordered rule list.
    public var allRules: [SourceRule] {
        presets.map { $0.rule(include: include, exclude: exclude) } + custom
    }

    /// Evaluates all configured rules in `root` (or over an explicit list of relative Swift paths).
    public func evaluate(in root: URL, explicitFiles: [String]? = nil) -> [ProjectDiagnostic] {
        SourceRuleEngine.evaluate(rules: allRules, in: root, explicitFiles: explicitFiles)
    }
}
