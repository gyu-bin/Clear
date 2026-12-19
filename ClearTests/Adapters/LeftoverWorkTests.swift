import Foundation
import Testing
@testable import Clear

private func ok(_ text: String = "") -> CommandResult { CommandResult(exitCode: 0, stdout: text, stderr: "") }

@Suite("Old git data in projects")
struct GitLeftoverTests {
    private let mb: Int64 = 1024 * 1024

    private func scan(reachable: Int64, packAge: Double, keep: Bool = false, promisor: Bool = false,
                      exclusions: [String] = []) async throws -> CleanupCandidate? {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        let project = try temp.dir("home/Code/App")
        try temp.file("home/Code/App/.git/objects/pack/pack-a.pack", size: Int(10 * mb), modified: .daysAgo(packAge))
        if keep { try temp.file("home/Code/App/.git/objects/pack/pack-a.keep", size: 1) }
        if promisor { try temp.file("home/Code/App/.git/objects/pack/pack-a.promisor", size: 1) }
        let runner = MockCommandRunner(available: [.git]) { _, args in
            args.contains("--disk-usage") ? ok("\(reachable)\n") : CommandResult(exitCode: 1, stdout: "", stderr: "")
        }
        let ctx = ScanContext(home: env.home, temporaryDirectory: env.tmp,
                              policy: env.policy(extraRoots: [project], exclusions: exclusions.map { temp.path + "/" + $0 }),
                              processes: .empty, commandRunner: runner, fileSystem: LocalFileSystem())
        return await GitLeftovers.candidate(projectAt: project.path, ctx: ctx, minimumPackBytes: 5 * mb, minimumReclaimable: 2 * mb)
    }

    @Test("Unreachable data is offered by hand through a plain git gc")
    func offered() async throws {
        let c = try #require(try await scan(reachable: 3 * mb, packAge: 40))
        #expect(c.risk == .manual)
        #expect(c.estimatedBytes == 7 * mb)
        guard case .command(let command) = c.target else { Issue.record("not a command"); return }
        #expect(command.tool == .git)
        #expect(command.arguments.count == 3)
        #expect(command.arguments.first == "-C")
        #expect(command.arguments.last == "gc")
    }

    @Test("Nothing is offered when git would keep it, or when there is little to gain")
    func notOffered() async throws {
        #expect(try await scan(reachable: 9 * mb, packAge: 40) == nil)
        #expect(try await scan(reachable: 3 * mb, packAge: 3) == nil)
        #expect(try await scan(reachable: 3 * mb, packAge: 40, keep: true) == nil)
        #expect(try await scan(reachable: 3 * mb, packAge: 40, promisor: true) == nil)
        #expect(try await scan(reachable: 3 * mb, packAge: 40, exclusions: ["home/Code"]) == nil)
    }
}

@Suite("Codex task folders")
struct CodexTaskFolderTests {
    private func scan(daysAgo: Double = 30, git: Bool = true, remote: String = "origin\n", status: String = "",
                      ahead: String = "0\n", fails: Bool = false) async throws -> CleanupCandidate? {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        let task = "home/Documents/Codex/2026-10-03/task"
        try temp.file("\(task)/work/App/big.bin", size: 60 * 1024 * 1024, modified: .daysAgo(daysAgo))
        // A fresh index does not count as use: looking at a repository rewrites it.
        if git { try temp.file("\(task)/work/App/.git/index", size: 64) }
        try temp.file("home/Documents/Codex/notes/big.bin", size: 60 * 1024 * 1024, modified: .daysAgo(90))
        let runner = MockCommandRunner(available: [.git]) { _, args in
            if fails { return CommandResult(exitCode: 128, stdout: "", stderr: "fatal") }
            if args.contains("remote") { return ok(remote) }
            if args.contains("status") { return ok(status) }
            if args.contains("rev-list") { return ok(ahead) }
            return CommandResult(exitCode: 1, stdout: "", stderr: "")
        }
        var report = ToolReport(id: "codex", name: "Codex", symbol: "x", kind: .ai, installed: true)
        await CodexTaskFolders.scan(env.context(runner: runner), into: &report)
        #expect(report.candidates.count <= 1)
        return report.candidates.first
    }

    @Test("An idle folder whose work is on a remote is offered by hand to the Trash")
    func clean() async throws {
        let c = try #require(try await scan())
        #expect(c.risk == .manual)
        #expect(!c.allowsPermanentRemoval)
        #expect(c.preferredMethod == .trash)
        #expect(try await scan(git: false)?.risk == .manual)
    }

    @Test("Work that exists only there, or that git cannot check, blocks the folder")
    func unsaved() async throws {
        let dirty = try #require(try await scan(status: " M a\n?? b\n"))
        #expect(dirty.risk == .blocked)
        #expect(dirty.riskReason.contains("변경 2개"))
        #expect(try await scan(ahead: "1\n")?.risk == .blocked)
        #expect(try await scan(remote: "")?.risk == .blocked)
        #expect(try await scan(fails: true)?.risk == .blocked)
    }

    @Test("Recently used folders are not listed")
    func recent() async throws {
        #expect(try await scan(daysAgo: 2) == nil)
    }

    @Test("The folder holding all tasks stays protected")
    func root() throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        let policy = env.policy()
        let documents = env.home.path + "/Documents"
        #expect(policy.protectionReason(for: documents) != nil)
        #expect(policy.protectionReason(for: documents + "/Codex") != nil)
        #expect(policy.protectionReason(for: documents + "/Codex/2026-10-03/task") == nil)
        #expect(policy.allowedRoot(containing: documents + "/Letters/a.txt") == nil)
    }
}

@Suite("Cursor chat database")
struct CursorChatHistoryTests {
    private let folder = "Library/Application Support/Cursor/User/globalStorage"

    private func scan(daysAgo: Double, walDaysAgo: Double) throws -> (CleanupCandidate?, ValidationOutcome?) {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        try temp.file("home/\(folder)/state.vscdb", size: 110 * 1024 * 1024, modified: .daysAgo(daysAgo))
        try temp.file("home/\(folder)/state.vscdb-wal", size: 10, modified: .daysAgo(walDaysAgo))
        var report = ToolReport(id: "cursor", name: "Cursor", symbol: "x", kind: .ai, installed: true)
        CursorChatHistory.scan(env.context(), into: &report)
        let validator = CleanupValidator(policy: env.policy(), fileSystem: LocalFileSystem(), commandRunner: MockCommandRunner())
        return (report.candidates.first, report.candidates.first.map { validator.validate($0, processes: .empty) })
    }

    @Test("Offered by hand to the Trash, with its side files, once unused for 30 days")
    func idle() throws {
        let (candidate, outcome) = try scan(daysAgo: 40, walDaysAgo: 40)
        let c = try #require(candidate)
        #expect(c.risk == .manual)
        #expect(!c.allowsPermanentRemoval)
        #expect(c.target.pathTarget?.companions.count == 1)
        #expect(!c.guards.isEmpty)
        #expect(outcome == .approved)
    }

    @Test("Not offered while Cursor is in use")
    func recent() throws {
        #expect(try scan(daysAgo: 2, walDaysAgo: 2).0 == nil)
        #expect(try scan(daysAgo: 40, walDaysAgo: 2).0 == nil)
    }

    @Test("Everything else in Cursor's User folder stays protected")
    func protection() throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        let policy = env.policy()
        let user = env.home.path + "/Library/Application Support/Cursor/User"
        #expect(policy.protectionReason(for: user + "/globalStorage/state.vscdb") == nil)
        for rel in ["", "/settings.json", "/globalStorage", "/globalStorage/storage.json", "/globalStorage/state.vscdb-old",
                    "/globalStorage/state.vscdb/x", "/workspaceStorage/a/state.vscdb", "/History"] {
            #expect(policy.protectionReason(for: user + rel) != nil, "\(rel)")
        }
    }
}
