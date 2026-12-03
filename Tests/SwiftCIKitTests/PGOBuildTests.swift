import SwiftCIKit
import Testing

@Suite("LLVM Profile-Guided Optimization (PGO) pipeline builder")
struct PGOBuildTests {
    @Test func `builds deterministic three-stage LLVM PGO release commands`() {
        let cfg = PGOBuild.Configuration(
            product: "arcleak",
            profileDirectory: ".build/pgo",
            workloadCommand: [".build/release/arcleak", "Sources"]
        )
        let cmds = PGOBuild.commands(for: cfg, rawProfiles: [".build/pgo/1-a.profraw"])
        #expect(cmds.count == 4)
        #expect(cmds[0].arguments.contains("-profile-generate"))
        #expect(cmds[1].environment["LLVM_PROFILE_FILE"] == ".build/pgo/%p-%m.profraw")
        #expect(
            cmds[2].arguments == [
                "xcrun", "llvm-profdata", "merge", "-sparse", ".build/pgo/1-a.profraw", "-o",
                ".build/pgo/default.profdata"
            ]
        )
        #expect(cmds[3].arguments.contains("-profile-use=.build/pgo/default.profdata"))
    }
}
