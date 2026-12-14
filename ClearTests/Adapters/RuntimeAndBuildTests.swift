import Foundation
import Testing
@testable import Clear

@Suite("Simulator runtimes, DerivedData while Xcode is open, the Claude VM")
struct RuntimeAndBuildTests {
    let gb: Int64 = 1024 * 1024 * 1024

    private func runtime(_ uuid: String, _ id: String, version: String, size: Int64, deletable: Bool = true,
                         lastUsed: String? = "2026-10-01T10:00:00Z") -> String {
        """
        "\(uuid)": {"identifier": "\(uuid)", "version": "\(version)", "build": "X",
          "runtimeIdentifier": "\(id)", "platformIdentifier": "com.apple.platform.iphonesimulator",
          "sizeBytes": \(size), "deletable": \(deletable), "state": "Ready"\(lastUsed.map { ", \"lastUsedAt\": \"\($0)\"" } ?? "")}
        """
    }

    private let old = "11111111-1111-1111-1111-111111111111"
    private let new = "22222222-2222-2222-2222-222222222222"
    private let tiny = "33333333-3333-3333-3333-333333333333"
    private let bundled = "44444444-4444-4444-4444-444444444444"

    @Test("Runtimes are removed with simctl; an older one is a review item, the only one is manual")
    func runtimes() throws {
        let json = "{" + [
            runtime(old, "com.apple.CoreSimulator.SimRuntime.iOS-18-4", version: "18.4", size: 8 * gb),
            runtime(new, "com.apple.CoreSimulator.SimRuntime.iOS-26-2", version: "26.2", size: 9 * gb),
            runtime(tiny, "com.apple.CoreSimulator.SimRuntime.tvOS-26-2", version: "26.2", size: 100 * 1024 * 1024),
            runtime(bundled, "com.apple.CoreSimulator.SimRuntime.watchOS-26-2", version: "26.2", size: 5 * gb, deletable: false),
        ].joined(separator: ",") + "}"
        let device = XcodeAdapter.SimDevice(udid: "55555555-5555-5555-5555-555555555555", name: "iPhone 17",
                                            state: "Shutdown", isAvailable: true, dataPath: nil, availabilityError: nil)
        let now = ISO8601DateFormatter().date(from: "2026-12-01T10:00:00Z")!
        let list = XcodeAdapter.runtimeCandidates(
            json: json, devices: ["com.apple.CoreSimulator.SimRuntime.iOS-26-2": [device]], now: now, running: [])

        #expect(list.map(\.id) == ["simruntime:\(new)", "simruntime:\(old)"])
        let newest = try #require(list.first)
        #expect(newest.risk == .manual)
        #expect(newest.title == "iOS 26.2 시뮬레이터 런타임")
        #expect(newest.riskReason.contains("시뮬레이터 1개"))
        #expect(newest.riskReason.contains("마지막 사용 61일 전"))
        if case .command(let c) = newest.target {
            #expect(c.tool == .xcrun)
            #expect(c.arguments == ["simctl", "runtime", "delete", new])
        } else {
            Issue.record("runtime must be removed with simctl")
        }
        let older = try #require(list.last)
        #expect(older.risk == .review)
        #expect(older.riskReason.contains("26.2"))
        #expect(older.estimatedBytes == 8 * gb)
    }

    @Test("A runtime with a booted simulator is held back")
    func bootedRuntime() {
        let json = "{" + runtime(new, "com.apple.CoreSimulator.SimRuntime.iOS-26-2", version: "26.2", size: 9 * gb) + "}"
        let booted = XcodeAdapter.SimDevice(udid: "55555555-5555-5555-5555-555555555555", name: "iPhone 17",
                                            state: "Booted", isAvailable: true, dataPath: nil, availabilityError: nil)
        let list = XcodeAdapter.runtimeCandidates(
            json: json, devices: ["com.apple.CoreSimulator.SimRuntime.iOS-26-2": [booted]], now: Date(), running: [])
        #expect(list.first?.risk == .blocked)
        #expect(list.first?.stopAction == .simulators(udids: ["55555555-5555-5555-5555-555555555555"]))
        #expect(XcodeAdapter.runtimeCandidates(json: "not json", devices: [:], now: Date(), running: []).isEmpty)
    }

    @Test("With Xcode open, an idle project's DerivedData can be cleaned; a recent one waits")
    func derivedDataWhileXcodeOpen() async throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        let twoDaysAgo = Date().addingTimeInterval(-2 * 24 * 3600)
        try temp.file("home/Library/Developer/Xcode/DerivedData/Idle-abcdefghijk/Build/out.o",
                      size: 2 * 1024 * 1024, modified: twoDaysAgo)
        try temp.file("home/Library/Developer/Xcode/DerivedData/Busy-abcdefghijk/Build/out.o", size: 2 * 1024 * 1024)

        // Xcode keeps its build service running the whole time it is open.
        var xcodeOpen = ProcessSnapshot()
        xcodeOpen.bundleIdentifiers = ["com.apple.dt.Xcode"]
        xcodeOpen.executableNames = ["swbbuildservice", "xcbbuildservice"]
        let report = await XcodeAdapter().scan(env.context(processes: xcodeOpen))
        let idle = try #require(report.candidates.first { $0.title == "Idle DerivedData" })
        let busy = try #require(report.candidates.first { $0.title == "Busy DerivedData" })
        #expect(idle.runningGuards.isEmpty)
        #expect(idle.risk == .review)
        #expect(!idle.guards.contains { $0.kind == .bundleID })
        #expect(!idle.isDefaultSelected)
        #expect(busy.runningGuards.contains("Xcode"))
        #expect(busy.riskReason.contains("Xcode를 끄면"))

        // The validator lets the idle one through while Xcode is open.
        let validator = CleanupValidator(policy: env.policy(), fileSystem: LocalFileSystem(), commandRunner: MockCommandRunner())
        #expect(validator.validate(idle, processes: xcodeOpen) == .approved)
        #expect(validator.validate(busy, processes: xcodeOpen) != .approved)

        // A build of that project names the folder in its arguments, and still blocks it.
        var building = xcodeOpen
        building.interpreterCommandLines = ["swift-frontend -frontend -c -o \(try #require(idle.path).lowercased())/build/out.o"]
        #expect(validator.validate(idle, processes: building) != .approved)
        // An agent building another project does not.
        var otherBuild = xcodeOpen
        otherBuild.interpreterCommandLines = ["xcodebuild -workspace /users/me/other/other.xcworkspace build"]
        #expect(validator.validate(idle, processes: otherBuild) == .approved)

        // Without Xcode, DerivedData stays a safe, preselected item.
        let closed = await XcodeAdapter().scan(env.context())
        #expect(closed.candidates.first { $0.title == "Idle DerivedData" }?.isDefaultSelected == true)
    }

    @Test("The Claude app's simulator builds are offered per project")
    func claudeSimulatorBuilds() async throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        try temp.dir("home/Library/Developer/Xcode")
        try temp.file("home/Library/Application Support/Claude/simulator-builds/a659516701cfa759/DerivedData/Build/app.o",
                      size: 60 * 1024 * 1024, modified: Date().addingTimeInterval(-3 * 24 * 3600))
        let report = await XcodeAdapter().scan(env.context())
        let build = try #require(report.candidates.first { $0.ruleID == "dev.xcode.claudeSimBuild" })
        #expect(build.risk == .safe)
        #expect(build.path?.hasSuffix("simulator-builds/a659516701cfa759") == true)
        #expect(build.riskReason.contains("마지막 빌드 3일 전"))
    }

    @Test("The Claude VM is removable while the Claude app is open, not while a VM runs")
    func claudeVM() async throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        try temp.file("home/Library/Application Support/Claude/vm_bundles/claudevm.bundle/rootfs.img", size: 120 * 1024 * 1024)

        var claudeOpen = ProcessSnapshot()
        claudeOpen.bundleIdentifiers = ["com.anthropic.claudefordesktop"]
        let report = await VirtualMachineAdapter().scan(env.context(processes: claudeOpen))
        let vm = try #require(report.candidates.first { $0.ruleID == "vm.claude" })
        #expect(vm.risk == .review)
        #expect(vm.runningGuards.isEmpty)
        #expect(vm.allowsPermanentRemoval)
        #expect(CleanupPlanner(preferTrash: false).makePlan(title: "t", selection: [vm]).items.first?.method == .permanent)

        var vmRunning = claudeOpen
        vmRunning.executableNames = ["com.apple.virtualization.virtualmachine"]
        let running = await VirtualMachineAdapter().scan(env.context(processes: vmRunning))
        #expect(running.candidates.first { $0.ruleID == "vm.claude" }?.risk == .blocked)
    }

    @Test("Simulator runtimes and Xcode docs count as developer data in the overview")
    func overviewAssets() throws {
        let temp = try TempDirectory()
        let root = try temp.dir("AssetsV2")
        for name in ["com_apple_MobileAsset_iOSSimulatorRuntime", "com_apple_MobileAsset_AppleDeveloperDocumentation",
                     "com_apple_MobileAsset_Font8"] {
            try temp.dir("AssetsV2/\(name)")
        }
        let names = StorageBreakdownScanner.developerAssets(in: root.path).map { ($0 as NSString).lastPathComponent }
        #expect(names == ["com_apple_MobileAsset_AppleDeveloperDocumentation", "com_apple_MobileAsset_iOSSimulatorRuntime"])
    }
}

@Suite("Old Codex conversations")
struct CodexOldSessionTests {
    private func rollout(_ temp: TempDirectory, _ day: String, _ name: String, daysAgo: Double) throws {
        try temp.file("home/.codex/sessions/\(day)/rollout-\(name).jsonl.zst", size: 2 * 1024 * 1024,
                      modified: Date().addingTimeInterval(-daysAgo * 86_400))
    }

    @Test("Whole old months and old days are offered by hand to the Trash; recent days and the rest stay")
    func oldSessions() async throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        try rollout(temp, "2026/09/01", "a", daysAgo: 100)
        try rollout(temp, "2026/09/02", "b", daysAgo: 99)
        try rollout(temp, "2026/11/01", "c", daysAgo: 45)
        try rollout(temp, "2026/11/02", "d", daysAgo: 44)
        // Started on an old day but resumed yesterday: that day stays.
        try rollout(temp, "2026/11/03", "e", daysAgo: 1)
        try rollout(temp, "2026/12/01", "f", daysAgo: 2)
        try temp.file("home/.codex/session_index.jsonl", size: 4096)

        var report = ToolReport(id: "codex", name: "Codex", symbol: "x", kind: .ai, installed: true)
        CodexOldSessions.scan(env.context(), into: &report)
        let titles = report.candidates.map(\.title)
        #expect(titles == ["Codex 대화 기록 · 2026년 9월", "Codex 대화 기록 · 2026년 11월 1일", "Codex 대화 기록 · 2026년 11월 2일"])
        for c in report.candidates {
            #expect(c.risk == .manual, "\(c.title): \(c.riskReason)")
            #expect(!c.allowsPermanentRemoval)
            #expect(!c.isDefaultSelected)
            #expect(c.category == .aiHistory)
        }
        #expect(report.candidates.first?.subtitle.hasPrefix("대화 2개") == true)
        #expect(CleanupPlanner(preferTrash: false).makePlan(title: "t", selection: report.candidates)
            .items.allSatisfy { $0.method == .trash })

        // The validator lets the picked date folders through.
        let validator = CleanupValidator(policy: env.policy(), fileSystem: LocalFileSystem(), commandRunner: MockCommandRunner())
        #expect(report.candidates.allSatisfy { validator.validate($0, processes: .empty) == .approved })
    }

    @Test("Only date folders are carved out of the protected sessions folder")
    func policyCarveOut() throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        let policy = env.policy()
        let sessions = policy.codexSessionsRoot
        #expect(policy.protectionReason(for: sessions + "/2026/10") == nil)
        #expect(policy.protectionReason(for: sessions + "/2026/10/01") == nil)
        #expect(policy.protectionReason(for: sessions) != nil)
        #expect(policy.protectionReason(for: sessions + "/2026") != nil)
        #expect(policy.protectionReason(for: sessions + "/2026/10/01/rollout-a.jsonl") != nil)
        #expect(policy.protectionReason(for: sessions + "/2026/10/01/x") != nil)
        #expect(policy.protectionReason(for: sessions + "/notes/10") != nil)
        #expect(policy.protectionReason(for: env.home.path + "/.codex/auth.json") != nil)
        #expect(policy.protectionReason(for: env.home.path + "/.codex/session_index.jsonl") != nil)
    }
}
