import Foundation
import Testing
@testable import Clear

@Suite("Emulators, system images and virtual machines")
struct EmulatorTests {
    let big = 60 * 1024 * 1024

    private func makeAVD(_ temp: TempDirectory, name: String, image: String) throws {
        try temp.file("home/.android/avd/\(name).avd/userdata-qemu.img.qcow2", size: big)
        try temp.file("home/.android/avd/\(name).avd/snapshots/default_boot/ram.img", size: 110 * 1024 * 1024)
        try temp.file("home/.android/avd/\(name).avd/config.ini",
                      data: Data("avd.ini.displayname=\(name) Phone\nimage.sysdir.1=\(image)/\n".utf8))
        try temp.file("home/.android/avd/\(name).ini", data: Data("path=x\n".utf8))
    }

    @Test("An emulator is offered with its .ini, snapshots alone, and only unused system images")
    func scan() async throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        try makeAVD(temp, name: "Pixel", image: "system-images/android-35/google_apis/arm64-v8a")
        try temp.file("home/Library/Android/sdk/system-images/android-35/google_apis/arm64-v8a/system.img", size: big)
        try temp.file("home/Library/Android/sdk/system-images/android-33/default/arm64-v8a/system.img", size: big)

        let report = await GradleAdapter().scan(env.context())
        let avd = try #require(report.candidates.first { $0.ruleID == "dev.android.avd" })
        #expect(avd.risk == .manual)
        #expect(avd.title == "Android 에뮬레이터 · Pixel Phone")
        #expect(avd.target.pathTarget?.companions.map { ($0.path as NSString).lastPathComponent } == ["Pixel.ini"])
        #expect(report.candidates.first { $0.ruleID == "dev.android.avdSnapshots" }?.risk == .review)
        let images = report.candidates.filter { $0.ruleID == "dev.android.systemImage" }
        #expect(images.count == 1)
        #expect(images.first?.path?.contains("android-33") == true)

        // A running emulator for this device is reported.
        var processes = ProcessSnapshot()
        processes.interpreterCommandLines = ["qemu-system-aarch64 -avd pixel -no-window"]
        let running = await GradleAdapter().scan(env.context(processes: processes))
        #expect(running.candidates.first { $0.ruleID == "dev.android.avd" }?.runningGuards.isEmpty == false)
    }

    @Test("Removing an emulator also removes its .ini pointer (temp fixture)")
    func removal() async throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        try makeAVD(temp, name: "Pixel", image: "system-images/android-35/google_apis/arm64-v8a")
        let report = await GradleAdapter().scan(env.context())
        let avd = try #require(report.candidates.first { $0.ruleID == "dev.android.avd" })

        let fs = LocalFileSystem()
        let executor = CleanupExecutor(validator: CleanupValidator(policy: env.policy(), fileSystem: fs, commandRunner: MockCommandRunner()),
                                       fileSystem: fs, processes: StaticProcessInspector(value: .empty),
                                       commandRunner: MockCommandRunner(), volumes: VolumeService(), measureVolume: false)
        // Real use sends emulators to the Trash; the test removes permanently so that
        // nothing leaves the temp fixture.
        #expect(CleanupPlanner(preferTrash: false).makePlan(title: "t", selection: [avd]).items.first?.method == .trash)
        let plan = CleanupPlan(title: "test", items: [CleanupPlanItem(candidate: avd, method: .permanent)],
                               excluded: [], warnings: [], createdAt: Date())
        let result = await executor.execute(plan) { _ in }
        #expect(result.results.first?.status == .removed, "\(String(describing: result.results.first))")
        #expect(result.results.first?.message == nil)
        let avdDir = env.home.appendingPathComponent(".android/avd")
        #expect(!FileManager.default.fileExists(atPath: avdDir.appendingPathComponent("Pixel.avd").path))
        #expect(!FileManager.default.fileExists(atPath: avdDir.appendingPathComponent("Pixel.ini").path))
        #expect(FileManager.default.fileExists(atPath: avdDir.path))
    }

    @Test("Machines people built are manual, go to the Trash, and are blocked while their app runs")
    func virtualMachines() async throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        try temp.file("home/Library/Application Support/Claude/vm_bundles/claudevm.bundle/rootfs.img", size: 110 * 1024 * 1024)
        try temp.file("home/Parallels/Windows.pvm/disk.hdd", size: 110 * 1024 * 1024)

        let report = await VirtualMachineAdapter().scan(env.context())
        let parallels = try #require(report.candidates.first { $0.ruleID == "vm.parallels" })
        #expect(parallels.title == "Parallels · Windows")
        #expect(parallels.risk == .manual)
        #expect(!parallels.allowsPermanentRemoval)
        // The Claude image is downloaded again by its app (see RuntimeAndBuildTests).
        #expect(report.candidates.first { $0.ruleID == "vm.claude" }?.regenerable == true)

        var processes = ProcessSnapshot()
        processes.bundleIdentifiers = ["com.parallels.desktop.console"]
        let running = await VirtualMachineAdapter().scan(env.context(processes: processes))
        #expect(running.candidates.first { $0.ruleID == "vm.parallels" }?.risk == .blocked)
    }
}

@Suite("Projects in use, and projects left alone")
struct ProjectActivityTests {
    @Test("A session's environment marks a /tmp folder in use, but never a project build")
    func environmentOnlyForTemp() {
        var snapshot = ProcessSnapshot()
        snapshot.environments = ["claude_project_dir=/users/me/code/app pwd=/private/tmp/work"]
        #expect(snapshot.runningGuards([.commandLine("/users/me/code/app", "빌드")]).isEmpty)
        #expect(!snapshot.runningGuards([.pathInUse("/private/tmp/work")]).isEmpty)
        snapshot.interpreterCommandLines = ["xcodebuild -workspace /users/me/code/app/ios/app.xcworkspace"]
        #expect(!snapshot.runningGuards([.commandLine("/users/me/code/app", "빌드")]).isEmpty)
    }

    private func candidate(_ category: CleanupCategory, risk: RiskLevel, newest: Date?) -> CleanupCandidate {
        var size = SizeInfo(logical: 1, allocated: 1, fileCount: 1)
        size.newestModification = newest
        return CleanupCandidate(id: UUID().uuidString, title: "x", subtitle: "", category: category, ruleID: "t",
                                risk: risk, riskReason: "r", impact: "", regenerable: true, size: size, lastModified: newest,
                                target: .command(TrustedCommand(tool: .git, arguments: [])), guards: [],
                                preferredMethod: .permanent, allowsPermanentRemoval: true)
    }

    @Test("Dependencies of a project idle for 60 days need review; build output shows its last build")
    func ages() {
        let now = Date()
        var deps = candidate(.projectDependencies, risk: .manual, newest: Date(timeIntervalSince1970: 499_000_000))
        ProjectAnalyzer.describeAge(&deps, projectActivity: now.addingTimeInterval(-90 * 86_400), now: now)
        #expect(deps.risk == .review)
        #expect(deps.lastModified == now.addingTimeInterval(-90 * 86_400))

        var active = candidate(.projectDependencies, risk: .manual, newest: nil)
        ProjectAnalyzer.describeAge(&active, projectActivity: now.addingTimeInterval(-3 * 86_400), now: now)
        #expect(active.risk == .manual)
        #expect(active.riskReason.contains("프로젝트 마지막 작업 3일 전"))

        var build = candidate(.projectBuild, risk: .review, newest: now.addingTimeInterval(-40 * 86_400))
        ProjectAnalyzer.describeAge(&build, projectActivity: now, now: now)
        #expect(build.riskReason.contains("마지막 빌드 40일 전"))
    }
}

@Suite("Items picked by hand in Disk Explorer")
struct ManualSelectionTests {
    @Test("Picked items go to the Trash; protected, outside or in-use ones are blocked")
    func picks() throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        let folder = try temp.dir("home/Desktop/Old project")
        try temp.file("home/Desktop/Old project/a.bin", size: 4096)
        let ctx = env.context()

        let c = try #require(ManualSelection.candidate(path: folder.path, ctx: ctx))
        #expect(c.risk == .manual)
        #expect(!c.allowsPermanentRemoval)
        #expect(CleanupPlanner(preferTrash: false).makePlan(title: "t", selection: [c]).items.first?.method == .trash)

        // The Desktop folder itself and anything outside allowed roots are refused.
        #expect(ManualSelection.candidate(path: env.home.appendingPathComponent("Desktop").path, ctx: ctx)?.risk == .blocked)
        let outside = try temp.dir("elsewhere/x")
        try temp.file("elsewhere/x/a.bin", size: 10)
        #expect(ManualSelection.candidate(path: outside.path, ctx: ctx)?.risk == .blocked)

        // A process working inside it blocks it.
        var processes = ProcessSnapshot()
        processes.workingDirectories = [(PathUtilities.canonicalPath(folder.path) ?? folder.path).lowercased()]
        #expect(ManualSelection.candidate(path: folder.path, ctx: env.context(processes: processes))?.risk == .blocked)
    }
}

@Suite("AI agent leftovers in one place")
struct AgentLeftoverTests {
    @Test("/tmp items, Claude Code session folders and Aside work copies count; ordinary caches do not")
    func classification() async throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        let tmp = try temp.dir("sharedtmp")
        let scratch = try temp.dir("claude-501")
        let aside = try temp.dir("home/.aside")
        let old = Date().addingTimeInterval(-3 * 86_400)
        try temp.file("sharedtmp/app-ios-build/info.plist", size: 10, modified: old)
        try temp.file("sharedtmp/app-ios-build/Build/Products/a.bin", size: 60 * 1024 * 1024, modified: old)
        try temp.file("claude-501/-Users-x-App/s1/scratchpad/a.bin", size: 11 * 1024 * 1024, modified: old)
        try temp.file("home/.aside/u/0/sessions/2026-11-01_a/tmp/out.bin", size: 60 * 1024 * 1024, modified: old)
        try temp.file("home/Library/Caches/com.example.app/cache.db", size: 2 * 1024 * 1024, modified: old)

        var scanner = GeneralCleanupScanner()
        scanner.includeLeftovers = false
        scanner.sharedTempRoot = tmp
        scanner.agentScratchRoot = scratch
        scanner.asideRoot = aside
        let report = try await scanner.scan(env.context(extraRoots: [tmp, scratch]), appNames: [:])
        let leftovers = report.candidates.filter(\.isAgentLeftover)
        #expect(Set(leftovers.map(\.ruleID)) == ["general.sharedTmp.xcodeBuild", "general.agentScratch", "general.asideWork"])
        #expect(report.candidates.contains { !$0.isAgentLeftover })
    }
}

@Suite("Finer developer cleanup: Gradle transforms, old archives, Codex work trees")
struct FinerDeveloperTests {
    private func archive(_ temp: TempDirectory, day: String, build: Int, date: Date) throws {
        let rel = "home/Library/Developer/Xcode/Archives/\(day)/App-1.0-\(build).xcarchive"
        try temp.file(rel + "/Products/app.bin", size: 2 * 1024 * 1024)
        let plist: [String: Any] = ["Name": "App", "CreationDate": date,
                                    "ApplicationProperties": ["CFBundleIdentifier": "com.example.app",
                                                              "CFBundleShortVersionString": "1.0",
                                                              "CFBundleVersion": "\(build)"]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try temp.file(rel + "/Info.plist", data: data)
    }

    @Test("Per app the newest three archives stay; older ones are manual and go to the Trash")
    func archives() async throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        for build in 1...5 { try archive(temp, day: "2026-11-0\(build)", build: build, date: .daysAgo(Double(10 - build))) }
        let report = await XcodeAdapter().scan(env.context())
        let old = report.candidates.filter { $0.ruleID == "dev.xcode.archive" }
        #expect(old.count == 2)
        #expect(Set(old.compactMap { $0.path.map { ($0 as NSString).lastPathComponent } }) == ["App-1.0-1.xcarchive", "App-1.0-2.xcarchive"])
        #expect(old.allSatisfy { $0.risk == .manual && !$0.allowsPermanentRemoval })
    }

    @Test("Transform caches of Gradle versions in use are offered; downloaded libraries need a manual pick")
    func gradle() async throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        try temp.file("home/.gradle/wrapper/dists/gradle-9.4.1-bin/abc/gradle.zip", size: 11 * 1024 * 1024)
        try temp.file("home/.gradle/caches/9.4.1/transforms/x.bin", size: 110 * 1024 * 1024)
        try temp.file("home/.gradle/caches/modules-2/files-2.1/lib.jar", size: 110 * 1024 * 1024)
        let report = await GradleAdapter().scan(env.context())
        #expect(report.candidates.first { $0.ruleID == "dev.gradle.transforms" }?.risk == .review)
        #expect(report.candidates.first { $0.ruleID == "dev.gradle.modules" }?.risk == .manual)
    }

    @Test("Codex work trees idle for two weeks are offered by hand; recent ones are not")
    func codexWorktrees() async throws {
        let temp = try TempDirectory()
        let env = try FakeEnvironment(temp)
        let old = Date.daysAgo(30)
        try temp.file("home/.codex/worktrees/old-task/Repo/.git", size: 64, modified: old)
        try temp.file("home/.codex/worktrees/old-task/Repo/big.bin", size: 60 * 1024 * 1024, modified: old)
        try temp.file("home/.codex/worktrees/new-task/Repo/big.bin", size: 60 * 1024 * 1024)
        var report = ToolReport(id: "codex", name: "Codex", symbol: "x", kind: .ai, installed: true)
        await CodexWorktrees.scan(env.context(), into: &report)
        let items = report.candidates.filter { $0.ruleID == "ai.codex.worktree" }
        #expect(items.count == 1)
        #expect(items.first?.title == "Codex 작업 트리 · old-task (Repo)")
        #expect(items.first?.risk == .manual)
        #expect(items.first?.allowsPermanentRemoval == false)
    }
}

@Suite("Overview: the rest of ~/Library and home get their own slices")
struct BreakdownRestTests {
    @Test("Leftover Library and home folders are listed once; folders other categories measure are not")
    func rest() throws {
        let temp = try TempDirectory()
        let home = try temp.dir("home")
        for rel in ["Library/Caches", "Library/Mail", "Library/Messages", "Library/Developer", "Desktop", ".cache/huggingface",
                    ".claude", "Projects", "Library/Application Support"] {
            try temp.dir("home/" + rel)
        }
        let categories = StorageBreakdownScanner.categories(home: home, personalFolders: ["Desktop"])
        let library = try #require(categories.first { $0.id == "library-other" })
        let names = Set(library.paths.map { ($0 as NSString).lastPathComponent })
        #expect(names == ["Mail", "Messages"])
        #expect(library.browseRoot == home.path + "/Library")
        let homeRest = Set(try #require(categories.first { $0.id == "home-other" }).paths.map { ($0 as NSString).lastPathComponent })
        // .cache holds a measured folder (huggingface), so it is left out rather than counted twice.
        #expect(homeRest == ["Projects"])
        #expect(categories.first { $0.id == "system" }?.excludesSharedClones == true)
    }
}
