import Foundation

struct ProjectReport: Identifiable, Sendable {
    var id: String { path }
    let path: String
    let name: String
    let kinds: [String]
    let packageManager: String?
    let total: SizeInfo
    let dependencies: Int64
    let build: Int64
    let cache: Int64
    var candidates: [CleanupCandidate]
    let analyzedAt: Date
    let isGitRepository: Bool
    let notes: [String]

    var source: Int64 { max(0, total.allocated - dependencies - build - cache) }
    var cleanable: Int64 { candidates.filter { $0.risk != .blocked }.reduce(0) { $0 + $1.estimatedBytes } }
}

/// Analyzes a user-registered development project. Only well-known generated
/// directories are ever proposed, and each one is checked against Git tracking
/// and for secrets before it can be selected.
struct ProjectAnalyzer: Sendable {
    enum Role { case dependency, build, cache }

    struct Known {
        let relativePath: String
        let role: Role
        let title: String
        let impact: String
        /// Required marker files (relative to project) for the folder to be considered generated.
        let requires: [String]
    }

    static let known: [Known] = [
        Known(relativePath: "node_modules", role: .dependency, title: "node_modules",
              impact: "패키지 매니저로 의존성을 다시 설치해야 합니다.", requires: ["package.json"]),
        Known(relativePath: "ios/Pods", role: .dependency, title: "CocoaPods (ios/Pods)",
              impact: "`pod install`(또는 `npx pod-install`)을 다시 실행해야 합니다.", requires: ["ios/Podfile"]),
        Known(relativePath: ".expo", role: .cache, title: ".expo", impact: "Expo CLI가 다시 만듭니다.", requires: []),
        Known(relativePath: "android/build", role: .build, title: "android/build", impact: "다음 Android 빌드 때 다시 만들어집니다.", requires: ["android"]),
        Known(relativePath: "android/app/build", role: .build, title: "android/app/build", impact: "다음 Android 빌드 때 다시 만들어집니다.", requires: ["android/app"]),
        Known(relativePath: "android/.gradle", role: .cache, title: "android/.gradle", impact: "Gradle이 다시 만듭니다.", requires: ["android"]),
        Known(relativePath: "android/app/.cxx", role: .build, title: "android/app/.cxx", impact: "네이티브 빌드가 다시 수행됩니다.", requires: ["android/app"]),
        Known(relativePath: "ios/build", role: .build, title: "ios/build", impact: "다음 iOS 빌드 때 다시 만들어집니다.", requires: ["ios"]),
        Known(relativePath: ".build", role: .build, title: ".build (SwiftPM)", impact: "다음 swift build 때 다시 만들어집니다.", requires: ["Package.swift"]),
        Known(relativePath: ".next", role: .build, title: ".next", impact: "다음 Next.js 빌드 때 다시 만들어집니다.", requires: ["package.json"]),
        Known(relativePath: ".turbo", role: .cache, title: ".turbo", impact: "Turborepo 캐시가 다시 만들어집니다.", requires: ["package.json"]),
        Known(relativePath: ".parcel-cache", role: .cache, title: ".parcel-cache", impact: "Parcel이 다시 만듭니다.", requires: ["package.json"]),
        Known(relativePath: "node_modules/.cache", role: .cache, title: "node_modules/.cache", impact: "도구가 다시 만듭니다.", requires: ["package.json"]),
    ]

    static let sensitiveNames: Set<String> = [
        "google-services.json", "GoogleService-Info.plist", "credentials.json", "secrets.json", "id_rsa", "id_ed25519",
    ]
    static let sensitiveExtensions: Set<String> = [
        "pem", "p12", "p8", "key", "keystore", "jks", "mobileprovision", "cer",
    ]
    /// Databases may hold user data — but inside build output they are the build
    /// system's own caches (Xcode's build.db, test result metadata.db).
    static let databaseExtensions: Set<String> = ["sqlite", "db", "realm"]

    /// Certificates that are public by nature. Builds copy them in (Expo's root
    /// certificate, test keys of checked-out packages); they are not the user's secrets.
    static let publicCertificateExtensions: Set<String> = ["pem", "cer"]
    /// Downloaded package sources inside build output (SwiftPM checkouts).
    static let buildDependencyNames: Set<String> = ["SourcePackages", "checkouts"]

    /// `forBuildOutput` relaxes the check for generated folders: their databases are
    /// build caches and their certificates are copies, but private keys still count.
    static func isSensitive(_ name: String, forBuildOutput: Bool = false) -> Bool {
        if sensitiveNames.contains(name) { return true }
        if name == ".env" || name.hasPrefix(".env.") { return true }
        let ext = (name as NSString).pathExtension.lowercased()
        if forBuildOutput { return sensitiveExtensions.subtracting(publicCertificateExtensions).contains(ext) }
        return sensitiveExtensions.contains(ext) || databaseExtensions.contains(ext)
    }

    func analyze(projectAt url: URL, ctx: ScanContext) async -> ProjectReport {
        let path = PathUtilities.canonicalPath(url.path) ?? url.path
        let root = URL(fileURLWithPath: path)
        func has(_ rel: String) -> Bool { ctx.exists(root.appendingPathComponent(rel)) }

        var kinds: [String] = []
        let pkg = (try? Data(contentsOf: root.appendingPathComponent("package.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let deps = ((pkg?["dependencies"] as? [String: Any]) ?? [:]).merging((pkg?["devDependencies"] as? [String: Any]) ?? [:]) { a, _ in a }
        if deps["expo"] != nil { kinds.append("Expo") }
        if deps["react-native"] != nil { kinds.append("React Native") }
        if pkg != nil && kinds.isEmpty { kinds.append("Node.js") }
        if has("Package.swift") { kinds.append("Swift Package") }
        if (ctx.children(of: root) ?? []).contains(where: { ["xcodeproj", "xcworkspace"].contains($0.pathExtension) }) { kinds.append("Xcode") }
        if has("android/build.gradle") || has("android/build.gradle.kts") || has("build.gradle") || has("build.gradle.kts") { kinds.append("Gradle") }

        let packageManager: String? = has("pnpm-lock.yaml") ? "pnpm" : has("yarn.lock") ? "Yarn"
            : has("bun.lockb") || has("bun.lock") ? "Bun" : has("package-lock.json") ? "npm" : (pkg != nil ? "npm (lockfile 없음)" : nil)
        let isGit = has(".git")
        var notes: [String] = []

        let sizer = DirectorySizer()
        let total = (try? sizer.measure(path: path)) ?? .zero
        var dependencies: Int64 = 0, build: Int64 = 0, cache: Int64 = 0
        var candidates: [CleanupCandidate] = []
        // A build or dev server of this project names it in its arguments (xcodebuild
        // -workspace, compilers, Gradle wrapper, Metro). Xcode merely being open, or a
        // session sitting in the folder, does not block regenerable output.
        let guards: [ProcessGuard] = [.commandLine(path.lowercased(), "이 프로젝트의 빌드·개발 서버")]

        for item in Self.known {
            try? Task.checkCancellation()
            let target = root.appendingPathComponent(item.relativePath)
            guard ctx.isDirectory(target), item.requires.allSatisfy(has) else { continue }
            ctx.progress(ScanProgress(phase: "\((path as NSString).lastPathComponent) 분석 중", detail: item.relativePath))

            var risk: RiskLevel = item.role == .dependency ? .manual : .review
            var reason = item.role == .dependency ? "재설치가 필요한 의존성 — 직접 선택해야 정리됩니다" : "다시 만들어지는 생성 파일"
            var impact = item.impact
            if item.relativePath == "node_modules", let pm = packageManager { impact = "`\(pm.split(separator: " ").first ?? "npm") install`로 다시 설치해야 합니다." }
            if item.relativePath == "node_modules", packageManager?.contains("없음") == true {
                risk = .blocked; reason = "lockfile이 없어 같은 의존성을 다시 설치할 수 있는지 보장되지 않음"
            }
            if isGit, await isTrackedByGit(item.relativePath, in: path, runner: ctx.commandRunner) {
                risk = .blocked; reason = "Git이 추적하는 파일이 포함되어 있음"
            }
            if risk != .blocked, item.role != .dependency,
               let secret = Self.findSensitiveFile(in: target.path, forBuildOutput: item.role == .build) {
                risk = .blocked; reason = "민감한 파일 포함: \(PathUtilities.abbreviated(secret))"
            }
            let spec = CandidateSpec(
                id: "project:\(path)/\(item.relativePath)", title: item.title,
                subtitle: PathUtilities.abbreviated(target.path, home: ctx.home.path),
                category: item.role == .dependency ? .projectDependencies : .projectBuild,
                ruleID: "project.\(item.relativePath)", risk: risk, riskReason: reason, impact: impact,
                regenerable: true,
                guards: item.role == .dependency ? guards : [.pathInUse(PathUtilities.canonicalPath(target.path) ?? target.path)],
                minimumSize: 1)
            guard let c = ctx.makeCandidate(at: target, root: root, spec: spec) else { continue }
            if item.relativePath == "node_modules/.cache" { cache += 0 } // already inside node_modules
            else {
                switch item.role {
                case .dependency: dependencies += c.size.allocated
                case .build: build += c.size.allocated
                case .cache: cache += c.size.allocated
                }
            }
            candidates.append(c)
        }
        if isGit {
            for c in await ignoredOutputs(root: root, path: path, covered: candidates.compactMap(\.path), guards: guards, ctx: ctx) {
                if c.category == .projectDependencies { dependencies += c.size.allocated } else { build += c.size.allocated }
                candidates.append(c)
            }
        }
        for c in await looseOutputs(root: root, path: path, isGit: isGit, covered: candidates.compactMap(\.path), guards: guards, ctx: ctx) {
            build += c.size.allocated
            candidates.append(c)
        }
        // When was the project last worked on? Dependencies of an idle project can go;
        // every item says when it was last built or touched.
        let activity = await Self.lastActivity(of: path, isGit: isGit, runner: ctx.commandRunner)
        for i in candidates.indices {
            Self.describeAge(&candidates[i], projectActivity: activity, now: ctx.scannedAt)
        }
        if isGit, let leftovers = await GitLeftovers.candidate(projectAt: path, ctx: ctx) { candidates.append(leftovers) }
        if !isGit { notes.append("Git 저장소가 아니므로 추적 여부를 확인할 수 없습니다. 생성 폴더만 후보로 표시합니다.") }
        if total.inaccessibleCount > 0 { notes.append("일부 폴더에 접근할 수 없어 크기가 실제보다 작게 표시될 수 있습니다.") }

        return ProjectReport(path: path, name: root.lastPathComponent, kinds: kinds, packageManager: packageManager,
                             total: total, dependencies: dependencies, build: build, cache: cache,
                             candidates: candidates, analyzedAt: Date(), isGitRepository: isGit, notes: notes)
    }

    // MARK: Git-ignored outputs

    /// Ignored folders that are build output by name.
    static let buildNames: Set<String> = [
        "build", "dist", "out", ".next", ".nuxt", ".output", ".svelte-kit", ".cxx", ".gradle", ".expo",
        "DerivedData", "coverage", ".turbo", ".parcel-cache", ".cache", "target", ".build", "storybook-static", ".godot",
    ]
    /// Ignored folders that are installed dependencies.
    static let dependencyNames: Set<String> = ["node_modules", "Pods", ".venv", "venv", "vendor"]
    /// Ignored paths through these are never proposed (tool settings, secrets, history).
    static let skippedComponents: Set<String> = [
        ".git", ".claude", ".codex", ".cursor", ".gemini", ".idea", ".vscode", ".fleet", ".env", "secrets", "credentials",
    ]
    static let ignoredMinimumSize: Int64 = 20 * 1024 * 1024

    /// Large folders and files Git ignores (build output, QA reports, renders…), found
    /// anywhere in the project. Anything containing tracked files or secrets is blocked.
    func ignoredOutputs(root: URL, path: String, covered: [String], guards: [ProcessGuard], ctx: ScanContext) async -> [CleanupCandidate] {
        guard let result = try? await ctx.commandRunner.run(
            .git, ["-C", path, "ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"], timeout: 60),
              result.succeeded else { return [] }
        let entries = result.stdout.split(separator: "\0").prefix(5000).map(String.init)
        var out: [CleanupCandidate] = []
        var taken = covered
        for entry in entries {
            if Task.isCancelled { break }
            let rel = entry.hasSuffix("/") ? String(entry.dropLast()) : entry
            let parts = rel.split(separator: "/").map(String.init)
            guard let name = parts.last, !rel.isEmpty, !rel.hasPrefix("../") else { continue }
            if parts.contains(where: { Self.skippedComponents.contains($0) || $0.hasPrefix(".env") }) { continue }
            if Self.isSensitive(name) { continue }
            let target = root.appendingPathComponent(rel)
            let canonical = PathUtilities.canonicalPath(target.path) ?? target.path
            if taken.contains(where: { PathUtilities.isSameOrDescendant(canonical, of: $0) || PathUtilities.isSameOrDescendant($0, of: canonical) }) { continue }

            let isDependency = parts.contains { Self.dependencyNames.contains($0) }
            // A folder of per-task copies (e.g. .myapp-build/<task>/…): each copy is its
            // own item, so one task still building does not hold back all the others.
            // Well-known output folders (dist, build, DerivedData…) stay one item.
            if !isDependency, !Self.buildNames.contains(name), !name.hasSuffix(".noindex"),
               let copies = Self.workCopies(in: target.path) {
                for copy in copies {
                    if let c = await workCopyCandidate(copy, root: root, path: path, ctx: ctx) { out.append(c) }
                }
                taken.append(canonical)
                continue
            }
            let isBuild = !isDependency && (parts.contains { Self.buildNames.contains($0) } || name.hasSuffix(".noindex")
                || ["apk", "aab", "ipa", "xcarchive", "dSYM"].contains((name as NSString).pathExtension))
            let risk: RiskLevel = isBuild ? .review : .manual
            let reason = isDependency ? "Git이 제외한 설치된 의존성 — 다시 설치해야 함"
                : isBuild ? "Git이 제외한 빌드 결과물 — 다음 빌드 때 다시 만들어짐"
                : "Git이 제외한 생성 파일(보고서·스크린샷·렌더 등)로 보임 — 직접 확인하세요"
            let impact = isDependency ? "패키지 매니저로 다시 설치해야 합니다."
                : isBuild ? "다음 빌드가 처음부터 다시 수행되어 오래 걸릴 수 있습니다."
                : "휴지통으로 이동합니다. 필요하면 휴지통에서 되돌릴 수 있습니다."
            ctx.progress(ScanProgress(phase: "\(root.lastPathComponent) 분석 중", detail: rel))
            let spec = CandidateSpec(
                id: "project:\(path)/\(rel)", title: rel,
                subtitle: PathUtilities.abbreviated(target.path, home: ctx.home.path),
                category: isDependency ? .projectDependencies : .projectBuild,
                ruleID: isDependency ? "project.ignored.dependency" : isBuild ? "project.ignored.build" : "project.ignored.other",
                risk: risk, riskReason: reason, impact: impact,
                regenerable: isDependency || isBuild, guards: isDependency ? guards : [.pathInUse(canonical)],
                preferredMethod: isBuild || isDependency ? .permanent : .trash,
                allowsPermanentRemoval: isBuild || isDependency,
                minimumSize: Self.ignoredMinimumSize)
            // Measured first (small items are dropped), then checked — git runs only for what is shown.
            guard var c = ctx.makeCandidate(at: target, root: root, spec: spec) else { continue }
            if c.risk != .blocked {
                if await isTrackedByGit(rel, in: path, runner: ctx.commandRunner) {
                    c.risk = .blocked; c.riskReason = "Git이 추적하는 파일이 포함되어 있음"
                } else if !isDependency, ctx.isDirectory(target),
                          let secret = Self.findSensitiveFile(in: target.path, forBuildOutput: isBuild, projectRoot: path) {
                    c.risk = .blocked; c.riskReason = "민감한 파일 포함: \(PathUtilities.abbreviated(secret))"
                }
            }
            taken.append(canonical)
            out.append(c)
        }
        return out.sorted { $0.estimatedBytes > $1.estimatedBytes }
    }

    // MARK: Age

    static let idleProjectAge: TimeInterval = 60 * 86_400

    /// Build output: when it was last built (its newest file). Dependencies: when the
    /// project was last worked on (npm stamps package files with a fixed 1985 date).
    /// Dependencies of a project idle for 60 days need review instead of a manual pick.
    static func describeAge(_ c: inout CleanupCandidate, projectActivity: Date?, now: Date) {
        let isDependency = c.category == .projectDependencies
        let reference = isDependency ? (projectActivity ?? c.lastModified) : (c.size.newestModification ?? c.lastModified)
        guard let reference else { return }
        c.lastModified = reference
        guard c.risk != .blocked else { return }
        let idle = now.timeIntervalSince(reference)
        let text = GeneralCleanupScanner.idleText(idle)
        if isDependency {
            if idle >= idleProjectAge, c.risk == .manual {
                c.risk = .review
                c.riskReason = "\(text) 이후 손대지 않은 프로젝트의 의존성 — 필요할 때 다시 설치"
            } else {
                c.riskReason += " · 프로젝트 마지막 작업 \(text)"
            }
        } else {
            c.riskReason += c.ruleID == "project.workCopy" ? " · 마지막 사용 \(text)" : " · 마지막 빌드 \(text)"
        }
    }

    /// Newest of: the last commit, and the files with uncommitted changes (Git); or
    /// the newest source file a few levels down (no Git). Generated folders are ignored.
    static func lastActivity(of path: String, isGit: Bool, runner: CommandRunning) async -> Date? {
        var newest: Date?
        func consider(_ date: Date?) { if let date { newest = max(newest ?? date, date) } }
        func modified(_ file: String) -> Date? {
            var st = stat()
            guard lstat(file, &st) == 0 else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
        }
        if isGit {
            if let log = try? await runner.run(.git, ["-C", path, "log", "-1", "--format=%ct"], timeout: 30), log.succeeded,
               let seconds = TimeInterval(log.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) {
                consider(Date(timeIntervalSince1970: seconds))
            }
            if let status = try? await runner.run(.git, ["-C", path, "status", "--porcelain", "-z", "--untracked-files=no"], timeout: 30),
               status.succeeded {
                for entry in status.stdout.split(separator: "\0").prefix(300) where entry.count > 3 {
                    consider(modified(path + "/" + entry.dropFirst(3)))
                }
            }
            if newest != nil { return newest }
        }
        let skipped = dependencyNames.union(buildNames).union(skippedComponents)
        func visit(_ dir: String, depth: Int) {
            guard depth <= 2, let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
            for name in names where !name.hasPrefix(".") && !skipped.contains(name) && !name.hasSuffix(".noindex") {
                let child = dir + "/" + name
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: child, isDirectory: &isDir) else { continue }
                if isDir.boolValue { visit(child, depth: depth + 1) } else { consider(modified(child)) }
            }
        }
        visit(path, depth: 0)
        return newest
    }

    // MARK: Per-task work copies

    /// Subfolders of a folder that only holds folders (at least three), e.g. the
    /// per-task copies build scripts and agents make. nil when it is not such a folder.
    static func workCopies(in path: String) -> [String]? {
        guard !isXcodeBuildFolder(path),
              let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        var folders: [String] = []
        var files = 0
        for name in names where !name.hasPrefix(".") {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path + "/" + name, isDirectory: &isDir) else { continue }
            if isDir.boolValue { folders.append(path + "/" + name) } else { files += 1 }
        }
        return folders.count >= 3 && files <= 2 ? folders.sorted() : nil
    }

    func workCopyCandidate(_ copy: String, root: URL, path: String, ctx: ScanContext) async -> CleanupCandidate? {
        let canonical = PathUtilities.canonicalPath(copy) ?? copy
        let rel = String(canonical.dropFirst(path.count + 1))
        let isBuildFolder = Self.isXcodeBuildFolder(canonical)
        let spec = CandidateSpec(
            id: "project:\(path)/\(rel)", title: rel,
            subtitle: PathUtilities.abbreviated(canonical, home: ctx.home.path),
            category: .projectBuild, ruleID: isBuildFolder ? "project.xcodeBuildFolder" : "project.workCopy",
            risk: .review,
            riskReason: isBuildFolder ? "Xcode 빌드 폴더 — 다음 빌드 때 다시 만들어짐"
                : "작업마다 따로 만든 사본·빌드 — 원본 프로젝트는 그대로",
            impact: isBuildFolder ? "다음 빌드가 처음부터 다시 수행됩니다."
                : "휴지통으로 이동합니다. 필요하면 휴지통에서 되돌릴 수 있습니다.",
            regenerable: isBuildFolder, guards: [.pathInUse(canonical)],
            preferredMethod: isBuildFolder ? .permanent : .trash,
            allowsPermanentRemoval: isBuildFolder, minimumSize: Self.ignoredMinimumSize)
        guard var c = ctx.makeCandidate(at: URL(fileURLWithPath: canonical), root: root, spec: spec) else { return nil }
        if c.risk != .blocked {
            if !c.runningGuards.isEmpty {
                c.risk = .blocked; c.riskReason = "실행 중인 빌드·프로세스가 이 폴더를 쓰고 있음"
            } else if await isTrackedByGit(rel, in: path, runner: ctx.commandRunner) {
                c.risk = .blocked; c.riskReason = "Git이 추적하는 파일이 포함되어 있음"
            } else if let secret = Self.findSensitiveFile(in: canonical, forBuildOutput: isBuildFolder, projectRoot: path,
                                                          ignoringEnvFiles: true) {
                c.risk = .blocked; c.riskReason = "민감한 파일 포함: \(PathUtilities.abbreviated(secret))"
            } else if let env = Self.findSensitiveFile(in: canonical, forBuildOutput: isBuildFolder, projectRoot: path) {
                // Only environment files differ from the project's: the user decides,
                // and it goes to the Trash.
                let extra = Self.extraEnvKeys(in: env, comparedTo: path + "/" + (env as NSString).lastPathComponent)
                c.risk = .manual
                c.riskReason = extra > 0
                    ? "\((env as NSString).lastPathComponent)에 원본 프로젝트에 없는 설정 \(extra)개 — 필요한 값은 먼저 옮겨 두세요"
                    : "\((env as NSString).lastPathComponent) 내용이 원본 프로젝트와 다름 — 확인 후 선택하세요"
                c.allowsPermanentRemoval = false
                c.preferredMethod = .trash
            }
        }
        return c
    }

    /// How many setting names an env file has that the original lacks (values are never read out).
    static func extraEnvKeys(in file: String, comparedTo original: String) -> Int {
        func keys(_ path: String) -> Set<String> {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
            return Set(text.split(whereSeparator: \.isNewline).compactMap { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("#"), let eq = trimmed.firstIndex(of: "=") else { return nil }
                return String(trimmed[..<eq]).replacingOccurrences(of: "export ", with: "").trimmingCharacters(in: .whitespaces)
            })
        }
        return keys(file).subtracting(keys(original)).count
    }

    // MARK: Build output found by content

    /// An Xcode build folder (what `-derivedDataPath` writes), whatever it is named:
    /// it has Xcode's `info.plist` next to `Build` or `ModuleCache.noindex`.
    static func isXcodeBuildFolder(_ path: String) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path + "/info.plist") else { return false }
        for marker in ["Build/Products", "Build/Intermediates.noindex", "ModuleCache.noindex"] {
            if fm.fileExists(atPath: path + "/" + marker, isDirectory: &isDir), isDir.boolValue { return true }
        }
        return false
    }

    static let distributionExtensions: Set<String> = ["apk", "aab", "ipa"]
    static let looseSearchDepth = 3

    /// Xcode build folders with any name (`.myapp-build`), and — outside Git, where
    /// nothing says what is generated — app packages (apk/aab/ipa) left in the project.
    func looseOutputs(root: URL, path: String, isGit: Bool, covered: [String], guards: [ProcessGuard], ctx: ScanContext) async -> [CleanupCandidate] {
        var buildFolders: [String] = []
        var packages: [String] = []
        let skipped = Self.dependencyNames.union(Self.skippedComponents).union(["Build", "Products"])
        func visit(_ dir: String, depth: Int) {
            guard depth <= Self.looseSearchDepth, !Task.isCancelled,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
            for name in names {
                let child = dir + "/" + name
                guard let type = try? FileManager.default.attributesOfItem(atPath: child)[.type] as? FileAttributeType else { continue }
                if type == .typeDirectory {
                    if skipped.contains(name) || name.hasPrefix(".env") { continue }
                    if Self.isXcodeBuildFolder(child) { buildFolders.append(child); continue }
                    if ["xcodeproj", "xcworkspace", "app", "xcarchive", "xcresult"].contains((name as NSString).pathExtension) { continue }
                    visit(child, depth: depth + 1)
                } else if type == .typeRegular, !isGit, Self.distributionExtensions.contains((name as NSString).pathExtension.lowercased()) {
                    packages.append(child)
                }
            }
        }
        visit(path, depth: 1)

        var out: [CleanupCandidate] = []
        let found = buildFolders.map { ($0, true) } + packages.map { ($0, false) }
        for (itemPath, isBuildFolder) in found {
            let canonical = PathUtilities.canonicalPath(itemPath) ?? itemPath
            if covered.contains(where: { PathUtilities.isSameOrDescendant(canonical, of: $0) || PathUtilities.isSameOrDescendant($0, of: canonical) }) { continue }
            let rel = String(canonical.dropFirst(path.count + 1))
            let spec = CandidateSpec(
                id: "project:\(path)/\(rel)", title: rel,
                subtitle: PathUtilities.abbreviated(canonical, home: ctx.home.path),
                category: .projectBuild,
                ruleID: isBuildFolder ? "project.xcodeBuildFolder" : "project.appPackage",
                risk: isBuildFolder ? .review : .manual,
                riskReason: isBuildFolder ? "Xcode 빌드 폴더 — 다음 빌드 때 다시 만들어짐"
                    : "빌드한 앱 파일 — 배포·테스트용으로 보관 중인지 확인하세요",
                impact: isBuildFolder ? "다음 빌드가 처음부터 다시 수행되어 오래 걸릴 수 있습니다."
                    : "휴지통으로 이동합니다. 필요하면 휴지통에서 되돌릴 수 있습니다.",
                regenerable: isBuildFolder, guards: [.pathInUse(canonical)],
                preferredMethod: isBuildFolder ? .permanent : .trash,
                allowsPermanentRemoval: isBuildFolder,
                minimumSize: Self.ignoredMinimumSize)
            guard var c = ctx.makeCandidate(at: URL(fileURLWithPath: canonical), root: root, spec: spec) else { continue }
            if c.risk != .blocked, isGit, await isTrackedByGit(rel, in: path, runner: ctx.commandRunner) {
                c.risk = .blocked; c.riskReason = "Git이 추적하는 파일이 포함되어 있음"
            }
            out.append(c)
        }
        return out.sorted { $0.estimatedBytes > $1.estimatedBytes }
    }

    /// `git ls-files -z -- <path>` non-empty → something under it is tracked.
    func isTrackedByGit(_ relativePath: String, in project: String, runner: CommandRunning) async -> Bool {
        guard let result = try? await runner.run(.git, ["-C", project, "ls-files", "-z", "--", relativePath], timeout: 30) else {
            return true // fail closed
        }
        guard result.succeeded else { return true }
        return !result.stdout.isEmpty
    }

    /// First secret-looking file found (stops early). Skips installed dependencies.
    /// `projectRoot`: a secret file identical to the one of the same name at the
    /// project root is a copy (agents copy .env.local into task folders); removing it
    /// loses nothing.
    /// Generated folders inside a copy: their databases and profiles are build caches.
    static let generatedFolderNames: Set<String> = ["DerivedData", "build", "Build", ".build", ".gradle", ".cxx"]

    static func isEnvFile(_ name: String) -> Bool { name == ".env" || name.hasPrefix(".env.") }

    static func findSensitiveFile(in path: String, forBuildOutput: Bool = false, projectRoot: String? = nil,
                                  ignoringEnvFiles: Bool = false) -> String? {
        var found: String?
        func isCopyOfProjectFile(_ file: String) -> Bool {
            guard let projectRoot else { return false }
            let original = projectRoot + "/" + (file as NSString).lastPathComponent
            guard original != file,
                  let a = FileManager.default.contents(atPath: original), a.count < 1_000_000,
                  let b = FileManager.default.contents(atPath: file) else { return false }
            return a == b
        }
        try? FTSWalker(root: path).walk { entry in
            let name = (entry.path as NSString).lastPathComponent
            // Installed packages ship public certificates and test keys; they are not the user's secrets.
            if entry.kind == .directoryPre, entry.level > 0,
               dependencyNames.contains(name) || name == "site-packages" || (forBuildOutput && buildDependencyNames.contains(name)) {
                return .skipDescendants
            }
            if entry.kind == .directoryPre, entry.level > 0, generatedFolderNames.contains(name) || name.hasSuffix(".noindex") {
                return .skipDescendants
            }
            // Built app bundles carry a copy of their provisioning profile; not a source secret.
            if entry.kind == .directoryPre, entry.level > 0,
               ["app", "appex", "framework", "xcarchive"].contains((name as NSString).pathExtension) {
                return .skipDescendants
            }
            if entry.kind == .file, isSensitive(name, forBuildOutput: forBuildOutput), !isCopyOfProjectFile(entry.path),
               !(ignoringEnvFiles && isEnvFile(name)) {
                found = entry.path; return .stop
            }
            return .continue
        }
        return found
    }
}
