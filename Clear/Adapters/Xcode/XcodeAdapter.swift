import Foundation

enum DeveloperGuards {
    static let xcode: [ProcessGuard] = [
        .app("com.apple.dt.Xcode", "Xcode"), .process("xcodebuild"), .process("XCBBuildService", "Xcode 빌드 서비스"),
        .process("SWBBuildService", "Xcode 빌드 서비스"), .process("swift-build"), .process("swift-frontend", "Swift 컴파일러"),
    ]
    static let simulator: [ProcessGuard] = [.app("com.apple.iphonesimulator", "Simulator")]
    static let npm: [ProcessGuard] = [.commandLine("npm-cli.js", "npm"), .commandLine("npx-cli.js", "npx"), .process("npm")]
    static let yarn: [ProcessGuard] = [.commandLine("yarn", "Yarn")]
    static let pnpm: [ProcessGuard] = [.commandLine("pnpm", "pnpm"), .process("pnpm")]
    static let gradle: [ProcessGuard] = [.commandLine("org.gradle", "Gradle 데몬"), .commandLine("gradlewrappermain", "Gradle")]
    static let androidStudio: [ProcessGuard] = [.app("com.google.android.studio", "Android Studio")]
    static let metro: [ProcessGuard] = [.commandLine("metro", "Metro"), .commandLine("expo start", "Expo 개발 서버"),
                                        .commandLine("expo/bin/cli", "Expo CLI"), .commandLine("react-native start", "React Native")]
    static let expo: [ProcessGuard] = [.commandLine("expo/bin/cli", "Expo CLI"), .commandLine("eas-cli", "EAS CLI")]
    static let cocoapods: [ProcessGuard] = [.commandLine("bin/pod", "CocoaPods")]
    static let homebrew: [ProcessGuard] = [.commandLine("library/homebrew", "Homebrew")]
}

struct XcodeAdapter: ToolAdapter {
    let id = "xcode"
    let name = "Xcode"
    let symbol = "hammer.fill"
    let kind = ToolKind.developer
    var deviceSupportAge: TimeInterval = 180 * 24 * 3600

    func scan(_ ctx: ScanContext) async -> ToolReport {
        let devRoot = ctx.url("Library/Developer")
        let appPath = ["/Applications/Xcode.app", "/Applications/Xcode-beta.app"].first { ctx.exists(URL(fileURLWithPath: $0)) }
        var report = ToolReport(id: id, name: name, symbol: symbol, kind: kind,
                                installed: appPath != nil || ctx.exists(devRoot.appendingPathComponent("Xcode")),
                                version: appPath.flatMap { ctx.bundleVersion(ofAppAt: $0) })
        guard report.installed else { return report }
        report.runningProcesses = ctx.processes.runningGuards(DeveloperGuards.xcode + DeveloperGuards.simulator)
        let guards = DeveloperGuards.xcode

        // DerivedData: one candidate per project.
        let derived = devRoot.appendingPathComponent("Xcode/DerivedData")
        ctx.progress(ScanProgress(phase: "DerivedData 분석 중"))
        if let projects = ctx.children(of: derived) {
            for folder in projects where ctx.isDirectory(folder) {
                let name = folder.lastPathComponent
                let workspace = Self.workspacePath(in: folder)
                let missing = workspace.map { !FileManager.default.fileExists(atPath: $0) } ?? false
                let title = name == "ModuleCache.noindex" ? "모듈 캐시"
                    : name.split(separator: "-").dropLast().joined(separator: "-").nilIfEmpty ?? name
                var spec = CandidateSpec(
                    title: "\(title) DerivedData", subtitle: workspace.map { "원본: " + PathUtilities.abbreviated($0) },
                    category: .xcode, ruleID: "dev.xcode.derivedData",
                    risk: .safe, riskReason: missing ? "원본 프로젝트가 더 이상 없음" : "Xcode가 다시 빌드하면 재생성",
                    impact: "다음 빌드가 처음부터 다시 빌드되어 오래 걸립니다. 인덱스도 다시 만들어집니다.",
                    regenerable: true, guards: guards, minimumSize: 1024 * 1024)
                if name == "ModuleCache.noindex" { spec.riskReason = "Clang/Swift 모듈 캐시 — 자동 재생성" }
                if let c = ctx.makeCandidate(at: folder, root: devRoot, spec: spec) {
                    report.candidates.append(Self.allowingWhileXcodeOpen(c, ctx: ctx))
                }
            }
        } else if ctx.exists(derived) {
            report.notes.append("DerivedData 폴더에 접근할 수 없습니다.")
        }

        // Xcode caches outside DerivedData.
        let caches = ctx.url("Library/Caches")
        for (folder, title) in [("com.apple.dt.Xcode", "Xcode 캐시"), ("com.apple.dt.xcodebuild", "xcodebuild 캐시"),
                                ("org.swift.swiftpm", "Swift Package 캐시")] {
            let spec = CandidateSpec(title: title, category: folder == "org.swift.swiftpm" ? .swiftPackages : .xcode,
                                     ruleID: "dev.xcode.cache", risk: .safe, riskReason: "Xcode가 다시 만드는 캐시",
                                     impact: folder == "org.swift.swiftpm" ? "패키지를 다시 내려받습니다." : "다시 만들어집니다.",
                                     regenerable: true, guards: guards, minimumSize: 1024 * 1024)
            if let c = ctx.makeCandidate(at: caches.appendingPathComponent(folder), root: caches, spec: spec) {
                report.candidates.append(c)
            }
        }

        // Device support: per OS version, older ones flagged.
        ctx.progress(ScanProgress(phase: "Device Support 분석 중"))
        for platform in ["iOS", "watchOS", "tvOS", "visionOS", "macOS"] {
            let dir = devRoot.appendingPathComponent("Xcode/\(platform) DeviceSupport")
            for version in ctx.children(of: dir) ?? [] where ctx.isDirectory(version) {
                let spec = CandidateSpec(
                    title: "\(platform) \(version.lastPathComponent)", category: .xcode, ruleID: "dev.xcode.deviceSupport",
                    risk: .review, riskReason: "해당 OS 버전 기기를 연결해 디버깅할 때 필요",
                    impact: "해당 기기를 다시 연결하면 심볼을 다시 준비합니다(수 분 소요).",
                    regenerable: true, guards: guards, minimumSize: 10 * 1024 * 1024)
                guard var c = ctx.makeCandidate(at: version, root: devRoot, spec: spec) else { continue }
                if let newest = c.size.newestModification, ctx.scannedAt.timeIntervalSince(newest) > deviceSupportAge {
                    c.riskReason = "180일 넘게 사용하지 않은 Device Support"
                }
                report.candidates.append(c)
            }
        }

        for (rel, title, reason) in [
            ("Xcode/DeviceLogs", "기기 로그", "기기에서 가져온 로그"),
            ("XCTestDevices", "테스트용 복제 시뮬레이터", "병렬 테스트 시 다시 만들어지는 복제본"),
            ("XCPGDevices", "Playground 시뮬레이터", "Playground 실행 시 다시 만들어짐"),
            ("Xcode/UserData/Previews", "SwiftUI 미리보기 데이터", "미리보기 실행 시 다시 만들어짐"),
            ("CoreSimulator/Caches", "시뮬레이터 캐시", "시뮬레이터가 다시 만드는 dyld 캐시"),
        ] {
            let spec = CandidateSpec(title: title, category: rel.hasPrefix("CoreSimulator") ? .simulator : .xcode,
                                     ruleID: "dev.xcode.misc", risk: rel.hasPrefix("CoreSimulator") ? .safe : .review,
                                     riskReason: reason, impact: "필요할 때 다시 만들어집니다.", regenerable: true,
                                     guards: guards + DeveloperGuards.simulator, minimumSize: 5 * 1024 * 1024)
            if let c = ctx.makeCandidate(at: devRoot.appendingPathComponent(rel), root: devRoot, spec: spec) {
                report.candidates.append(c)
            }
        }

        if let loc = ctx.location(devRoot.appendingPathComponent("Xcode/Archives"), title: "Xcode 아카이브", role: .build,
                                  protected: true, note: "앱마다 최근 \(Self.archivesKept)개는 지키고, 그보다 오래된 빌드만 제안합니다.") {
            report.locations.append(loc)
        }
        scanOldArchives(ctx, devRoot: devRoot, into: &report)
        let devices = await scanSimulators(ctx, into: &report)
        await scanRuntimes(ctx, devices: devices, into: &report)
        scanClaudeSimulatorBuilds(ctx, into: &report)
        report.locations.append(contentsOf: report.candidates.compactMap { c in
            c.path.map { ToolLocation(path: $0, title: c.title, role: .build, size: c.size, isProtected: false, note: nil) }
        })
        return report
    }

    // MARK: DerivedData while Xcode is open

    /// Xcode stays open all day, so "Xcode 실행 중" would hold back every
    /// DerivedData folder. A folder Xcode has not written for this long belongs to
    /// a project that is not being built or indexed now.
    static let idleWhileXcodeOpen: TimeInterval = 3600

    /// Only a running build blocks an idle folder; the Xcode app itself blocks
    /// only folders it touched recently. Idle ones are offered for review, not
    /// picked by default.
    static func allowingWhileXcodeOpen(_ candidate: CleanupCandidate, ctx: ScanContext) -> CleanupCandidate {
        var c = candidate
        guard c.risk != .blocked, !c.runningGuards.isEmpty, let path = c.path else { return c }
        guard let newest = c.size.newestModification,
              ctx.scannedAt.timeIntervalSince(newest) >= idleWhileXcodeOpen else {
            c.riskReason += " · 지금 빌드에 쓰는 중 — 빌드가 끝나고 1시간 뒤 또는 Xcode를 끄면 정리할 수 있음"
            return c
        }
        // Xcode and its build service (XCBBuildService / SWBBuildService) stay up
        // as long as Xcode is open. A build of this project names this folder in
        // the compiler's and linker's arguments, so that is what still blocks it.
        c.guards = [.pathInUse(path, "이 폴더로 빌드 중인 프로세스")]
        c.runningGuards = ctx.processes.runningGuards(c.guards)
        if c.runningGuards.isEmpty {
            c.risk = .review
            c.riskReason += " · Xcode가 켜져 있지만 \(GeneralCleanupScanner.idleText(ctx.scannedAt.timeIntervalSince(newest))) 이후 빌드하지 않음"
        }
        return c
    }

    // MARK: Simulator runtimes

    struct SimRuntime: Decodable {
        let identifier: String
        let version: String?
        let build: String?
        let runtimeIdentifier: String?
        let platformIdentifier: String?
        let sizeBytes: Int64?
        let deletable: Bool?
        let lastUsedAt: String?
        let state: String?
    }

    static let runtimeMinimumSize: Int64 = 500 * 1024 * 1024

    /// "com.apple.CoreSimulator.SimRuntime.iOS-26-2" → ("iOS", "26.2")
    static func runtimeParts(_ runtimeIdentifier: String) -> (platform: String, version: String) {
        let last = runtimeIdentifier.split(separator: ".").last.map(String.init) ?? runtimeIdentifier
        let parts = last.split(separator: "-")
        guard let platform = parts.first else { return (last, "") }
        return (String(platform), parts.dropFirst().joined(separator: "."))
    }

    static func runtimeName(_ runtimeIdentifier: String) -> String {
        let p = runtimeParts(runtimeIdentifier)
        return p.version.isEmpty ? p.platform : "\(p.platform) \(p.version)"
    }

    /// Downloaded simulator runtimes (each several GB, kept by the system under
    /// /System/Library/AssetsV2). Removed only with Apple's own
    /// `xcrun simctl runtime delete`; Xcode can download them again.
    static func runtimeCandidates(json: String, devices: [String: [SimDevice]], now: Date,
                                  running: [String]) -> [CleanupCandidate] {
        guard let list = try? JSONDecoder().decode([String: SimRuntime].self, from: Data(json.utf8)) else { return [] }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plainISO = ISO8601DateFormatter()
        func date(_ s: String?) -> Date? { s.flatMap { iso.date(from: $0) ?? plainISO.date(from: $0) } }
        func versionKey(_ v: String) -> [Int] { v.split(separator: ".").map { Int($0) ?? 0 } }

        let runtimes = list.values.filter {
            $0.identifier.wholeMatch(of: udidPattern) != nil && $0.runtimeIdentifier != nil
        }
        var result: [CleanupCandidate] = []
        for runtime in runtimes {
            guard runtime.deletable != false, let rid = runtime.runtimeIdentifier,
                  let size = runtime.sizeBytes, size >= runtimeMinimumSize else { continue }
            let parts = runtimeParts(rid)
            let version = runtime.version ?? parts.version
            let name = "\(parts.platform) \(version)"
            let newer = runtimes.compactMap { other -> String? in
                guard other.identifier != runtime.identifier, let orid = other.runtimeIdentifier,
                      runtimeParts(orid).platform == parts.platform else { return nil }
                let v = other.version ?? runtimeParts(orid).version
                return versionKey(v).lexicographicallyPrecedes(versionKey(version)) ? nil : v
            }.max { versionKey($0).lexicographicallyPrecedes(versionKey($1)) }
            let deviceList = devices[rid] ?? []
            let bootedIDs = deviceList.filter { $0.state == "Booted" }.map(\.udid)
            let booted = bootedIDs.count
            let lastUsed = date(runtime.lastUsedAt)

            var reason: String
            let risk: RiskLevel
            if booted > 0 {
                risk = .blocked
                reason = "이 런타임의 시뮬레이터 \(booted)개가 켜져 있음 — '끄기'를 누르면 끈 뒤 다시 확인합니다"
            } else if let newer {
                risk = .review
                reason = "더 새로운 \(parts.platform) \(newer) 런타임이 있음"
            } else {
                risk = .manual
                reason = "하나뿐인 \(parts.platform) 런타임 — 지우면 다시 내려받기 전까지 \(parts.platform) 시뮬레이터를 쓸 수 없음"
            }
            if risk != .blocked {
                if !deviceList.isEmpty { reason += " · 시뮬레이터 \(deviceList.count)개" }
                if let lastUsed { reason += " · 마지막 사용 \(GeneralCleanupScanner.idleText(now.timeIntervalSince(lastUsed)))" }
            }
            var candidate = CleanupCandidate(
                id: "simruntime:\(runtime.identifier)", title: "\(name) 시뮬레이터 런타임",
                subtitle: "xcrun simctl runtime delete \(runtime.identifier)", category: .simulator,
                ruleID: "dev.xcode.simRuntime", risk: risk, riskReason: reason,
                impact: "다시 쓰려면 Xcode 설정 > Components에서 다시 내려받아야 합니다(수 GB)."
                    + (deviceList.isEmpty ? "" : " 이 런타임으로 만든 시뮬레이터 \(deviceList.count)개는 '사용할 수 없음'이 됩니다."),
                regenerable: true,
                size: SizeInfo(logical: size, allocated: size, fileCount: 1, newestModification: lastUsed),
                lastModified: lastUsed,
                target: .command(TrustedCommand(tool: .xcrun, arguments: ["simctl", "runtime", "delete", runtime.identifier])),
                guards: runtimeGuards, preferredMethod: .permanent, allowsPermanentRemoval: true,
                warning: risk == .manual ? "\(parts.platform) 시뮬레이터를 다시 쓰려면 런타임을 다시 내려받아야 합니다." : nil,
                runningGuards: running)
            if !bootedIDs.isEmpty { candidate.stopAction = .simulators(udids: bootedIDs) }
            result.append(candidate)
        }
        return result.sorted { $0.estimatedBytes > $1.estimatedBytes }
    }

    static let runtimeGuards: [ProcessGuard] = DeveloperGuards.simulator + [.process("xcodebuild")]

    private func scanRuntimes(_ ctx: ScanContext, devices: [String: [SimDevice]], into report: inout ToolReport) async {
        ctx.progress(ScanProgress(phase: "시뮬레이터 런타임 확인 중"))
        guard let result = try? await ctx.commandRunner.run(.xcrun, ["simctl", "runtime", "list", "-j"], timeout: 30),
              result.succeeded else {
            report.notes.append("시뮬레이터 런타임 목록을 가져오지 못했습니다(xcrun simctl runtime list).")
            return
        }
        report.candidates.append(contentsOf: Self.runtimeCandidates(
            json: result.stdout, devices: devices, now: ctx.scannedAt,
            running: ctx.processes.runningGuards(Self.runtimeGuards)))
    }

    // MARK: Claude simulator builds

    /// The Claude app's iOS simulator tool builds into its own DerivedData, one
    /// folder per project. Rebuilt on the next run.
    private func scanClaudeSimulatorBuilds(_ ctx: ScanContext, into report: inout ToolReport) {
        let claude = ctx.url("Library/Application Support/Claude")
        let builds = claude.appendingPathComponent("simulator-builds")
        for folder in ctx.children(of: builds) ?? [] where ctx.isDirectory(folder) && !folder.lastPathComponent.hasPrefix(".") {
            let derived = folder.appendingPathComponent("DerivedData")
            let project = Self.workspacePath(in: derived).map { ($0 as NSString).lastPathComponent }
            let spec = CandidateSpec(
                title: "Claude 시뮬레이터 빌드" + (project.map { " · \(($0 as NSString).deletingPathExtension)" } ?? ""),
                subtitle: project.map { "원본: \($0)" }, category: .xcode, ruleID: "dev.xcode.claudeSimBuild",
                risk: .safe, riskReason: "Claude가 iOS 시뮬레이터로 앱을 실행할 때 만든 빌드 — 다음 실행 때 다시 빌드",
                impact: "다음 시뮬레이터 실행이 처음부터 다시 빌드되어 오래 걸립니다.",
                regenerable: true, guards: [.pathInUse(folder.path, "이 폴더로 빌드 중인 프로세스")],
                minimumSize: 50 * 1024 * 1024)
            guard var c = ctx.makeCandidate(at: folder, root: claude, spec: spec) else { continue }
            if let newest = c.size.newestModification, c.risk != .blocked {
                let idle = ctx.scannedAt.timeIntervalSince(newest)
                if idle < Self.idleWhileXcodeOpen { c.risk = .review }
                c.riskReason += " · 마지막 빌드 \(GeneralCleanupScanner.idleText(idle))"
            }
            report.candidates.append(c)
        }
    }

    // MARK: Archives

    static let archivesKept = 3

    struct ArchiveInfo {
        let url: URL
        let app: String
        let version: String
        let date: Date
    }

    static func archiveInfo(_ url: URL) -> ArchiveInfo? {
        let plist = (try? Data(contentsOf: url.appendingPathComponent("Info.plist")))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        let props = plist?["ApplicationProperties"] as? [String: Any]
        let name = (plist?["Name"] as? String) ?? url.deletingPathExtension().lastPathComponent
        let app = (props?["CFBundleIdentifier"] as? String) ?? name
        let short = props?["CFBundleShortVersionString"] as? String
        let build = props?["CFBundleVersion"] as? String
        let version = [short, build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        let date = (plist?["CreationDate"] as? Date)
            ?? ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
        return ArchiveInfo(url: url, app: app, version: version.isEmpty ? name : "\(name) \(version)", date: date)
    }

    /// Per app, the newest archives stay; older ones are offered to the Trash.
    private func scanOldArchives(_ ctx: ScanContext, devRoot: URL, into report: inout ToolReport) {
        let root = devRoot.appendingPathComponent("Xcode/Archives")
        var archives: [ArchiveInfo] = []
        for day in ctx.children(of: root) ?? [] where ctx.isDirectory(day) {
            for archive in ctx.children(of: day) ?? [] where archive.pathExtension == "xcarchive" {
                if let info = Self.archiveInfo(archive) { archives.append(info) }
            }
        }
        for (_, group) in Dictionary(grouping: archives, by: \.app) {
            for info in group.sorted(by: { $0.date > $1.date }).dropFirst(Self.archivesKept) {
                let spec = CandidateSpec(
                    title: "아카이브 · \(info.version)", category: .xcode, ruleID: "dev.xcode.archive", risk: .manual,
                    riskReason: "최근 \(Self.archivesKept)개보다 오래된 배포 빌드 — 이 빌드의 크래시를 분석할 일(dSYM)이 있으면 남겨 두세요",
                    impact: "휴지통으로 이동합니다. Xcode Organizer에서 이 빌드가 사라집니다.",
                    regenerable: false, guards: [.pathInUse(info.url.path, "이 아카이브를 쓰는 프로세스")], preferredMethod: .trash,
                    allowsPermanentRemoval: false, minimumSize: 1024 * 1024)
                if let c = ctx.makeCandidate(at: info.url, root: devRoot, spec: spec) { report.candidates.append(c) }
            }
        }
    }

    static func workspacePath(in derivedFolder: URL) -> String? {
        let plist = derivedFolder.appendingPathComponent("info.plist")
        guard let data = try? Data(contentsOf: plist),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return dict["WorkspacePath"] as? String
    }

    // MARK: Simulators (managed through `xcrun simctl`, never by deleting folders)

    struct SimDevice: Decodable {
        let udid: String
        let name: String
        let state: String
        let isAvailable: Bool?
        let dataPath: String?
        let availabilityError: String?
    }

    struct SimList: Decodable { let devices: [String: [SimDevice]] }

    static var udidPattern: Regex<Substring> { /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/ }

    /// Returns the device list by runtime, for the runtime scan.
    @discardableResult
    private func scanSimulators(_ ctx: ScanContext, into report: inout ToolReport) async -> [String: [SimDevice]] {
        ctx.progress(ScanProgress(phase: "시뮬레이터 목록 확인 중"))
        guard let result = try? await ctx.commandRunner.run(.xcrun, ["simctl", "list", "devices", "--json"], timeout: 30),
              result.succeeded, let list = try? JSONDecoder().decode(SimList.self, from: Data(result.stdout.utf8)) else {
            report.notes.append("시뮬레이터 목록을 가져오지 못했습니다(xcrun simctl).")
            return [:]
        }
        var unavailableBytes: Int64 = 0
        var unavailableCount = 0
        for (runtime, devices) in list.devices {
            // "com.apple.CoreSimulator.SimRuntime.iOS-27-0" → "iOS 27.0"
            let runtimeName = runtime.split(separator: ".").last.map { last -> String in
                let parts = last.split(separator: "-")
                guard let platform = parts.first else { return String(last) }
                return parts.count > 1 ? "\(platform) \(parts.dropFirst().joined(separator: "."))" : String(platform)
            } ?? runtime
            for device in devices {
                guard device.udid.wholeMatch(of: Self.udidPattern) != nil else { continue }
                let deviceDir = device.dataPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
                let size = deviceDir.flatMap { try? ctx.sizer.measure(path: $0.path) }
                if device.isAvailable == false {
                    unavailableCount += 1
                    unavailableBytes += size?.allocated ?? 0
                    continue
                }
                guard let size, size.allocated > 200 * 1024 * 1024 else { continue }
                let booted = device.state == "Booted"
                var simulator = CleanupCandidate(
                    id: "simctl:\(device.udid)", title: "\(device.name) (\(runtimeName))",
                    subtitle: "xcrun simctl delete \(device.udid)", category: .simulator, ruleID: "dev.xcode.simulator",
                    risk: booted ? .blocked : .manual,
                    riskReason: booted ? "실행 중인 시뮬레이터"
                        : "시뮬레이터 기기와 설치된 앱·데이터가 모두 삭제됩니다"
                          + (size.newestModification.map { " · 마지막 사용 \(GeneralCleanupScanner.idleText(ctx.scannedAt.timeIntervalSince($0)))" } ?? ""),
                    impact: "기기를 다시 만들어야 하며 기기 안의 앱 데이터는 복구할 수 없습니다.",
                    regenerable: false, size: size, lastModified: size.newestModification,
                    target: .command(TrustedCommand(tool: .xcrun, arguments: ["simctl", "delete", device.udid])),
                    guards: DeveloperGuards.simulator, preferredMethod: .permanent, allowsPermanentRemoval: true,
                    warning: "시뮬레이터 안의 앱 데이터는 복구할 수 없습니다.",
                    runningGuards: ctx.processes.runningGuards(DeveloperGuards.simulator))
                if booted { simulator.stopAction = .simulators(udids: [device.udid]) }
                report.candidates.append(simulator)
            }
        }
        if unavailableCount > 0 {
            report.candidates.append(CleanupCandidate(
                id: "simctl:delete-unavailable", title: "사용할 수 없는 시뮬레이터 \(unavailableCount)개",
                subtitle: "xcrun simctl delete unavailable", category: .simulator, ruleID: "dev.xcode.simulator.unavailable",
                risk: .review, riskReason: "설치되지 않은 런타임용 기기 — Apple 공식 명령으로 제거",
                impact: "더 이상 실행할 수 없는 시뮬레이터 기기가 제거됩니다.", regenerable: false,
                size: SizeInfo(logical: unavailableBytes, allocated: unavailableBytes, fileCount: unavailableCount),
                lastModified: nil,
                target: .command(TrustedCommand(tool: .xcrun, arguments: ["simctl", "delete", "unavailable"])),
                guards: DeveloperGuards.simulator, preferredMethod: .permanent, allowsPermanentRemoval: true,
                runningGuards: ctx.processes.runningGuards(DeveloperGuards.simulator)))
        }
        if let loc = ctx.location(ctx.url("Library/Developer/CoreSimulator/Devices"), title: "시뮬레이터 기기",
                                  role: .simulator, protected: true, note: "simctl 명령으로만 제거합니다.") {
            report.locations.append(loc)
        }
        return list.devices
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
