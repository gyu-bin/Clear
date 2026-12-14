import AppKit
import ServiceManagement
import Foundation
import os

/// Application state and service container (dependency injection root).
@MainActor
@Observable
final class AppModel {
    let settingsStore: SettingsStore
    let history: HistoryStore
    let cleanup = CleanupCoordinator()
    let diskExplorer = DiskExplorerModel()
    let applications = ApplicationsModel()
    let duplicates = DuplicatesModel()
    let largeFiles = LargeFilesModel()
    let startup = StartupItemsModel()
    let freeSpace = FreeSpaceHistory()

    let fileSystem: FileSystemOperating
    let processInspector: ProcessInspecting
    let commandRunner: CommandRunning
    let volumeService = VolumeService()
    let isRunningTests: Bool

    var selection: SidebarItem? = .overview
    /// Set by the main window so AppKit code (menu bar, Dock reopen) can show it again.
    var openMainWindow: (() -> Void)?
    var volume: VolumeInfo?
    var volumeError: String?
    var storage: LoadState<StorageBreakdown> = .idle
    var general: LoadState<GeneralScanReport> = .idle
    var developer: LoadState<[ToolReport]> = .idle
    var ai: LoadState<[ToolReport]> = .idle
    var projects: [String: LoadState<ProjectReport>] = [:]
    /// Git repositories found automatically (not registered by the user).
    private(set) var discoveredProjects: [String] = []
    /// All projects analysed for Smart Cleanup (registered and discovered).
    var projectScan: LoadState<[ProjectReport]> = .idle
    /// Size of `~/.Trash`; nil when unknown (no Full Disk Access).
    private(set) var trashBytes: Int64?
    private var trashMeasuredAt: Date?
    /// Only the newest measurement may overwrite the value (an older, slower one could be stale).
    private var trashMeasureGeneration = 0

    var generalSelection: Set<String> = []
    var developerSelection: Set<String> = []
    var aiSelection: Set<String> = []
    var projectSelection: Set<String> = []
    /// Selection on the Smart Cleanup ("정크") screen, across general, developer and AI results.
    var junkSelection: Set<String> = []

    private(set) var isScanningMac = false
    /// Re-checked whenever the app becomes active (the user may have just granted it).
    private(set) var hasFullDiskAccess = AppModel.checkFullDiskAccess()
    private var activationObserver: NSObjectProtocol?
    private var volumeTicker: Task<Void, Never>?
    private var tasks: [String: Task<Void, Never>] = [:]
    private var monitor: BackgroundMonitor?
    private static let log = Logger(subsystem: "com.mungyubin.clear", category: "app")

    /// Results older than this are rescanned before Smart Clean.
    let freshness: TimeInterval = 10 * 60

    init(settingsStore: SettingsStore = SettingsStore(),
         history: HistoryStore = HistoryStore(),
         fileSystem: FileSystemOperating = LocalFileSystem(),
         processInspector: ProcessInspecting = ProcessInspector(),
         commandRunner: CommandRunning = CommandRunner()) {
        self.settingsStore = settingsStore
        self.history = history
        self.fileSystem = fileSystem
        self.processInspector = processInspector
        self.commandRunner = commandRunner
        self.isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

        cleanup.makeExecutor = { [unowned self] in self.makeExecutor() }
        cleanup.preferTrash = { [unowned self] in self.settings.preferTrash }
        cleanup.processes = processInspector
        cleanup.onFinished = { [unowned self] report in self.didFinishCleanup(report) }

        diskExplorer.environment = self
        applications.environment = self
        duplicates.environment = self
        largeFiles.environment = self
        startup.environment = self
        history.prune(retentionDays: settingsStore.settings.historyRetentionDays)
        refreshVolume()
        if !isRunningTests {
            monitor = BackgroundMonitor(model: self)
            monitor?.start()
        }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshPermissions()
                self?.refreshVolume()
                self?.refreshTrash()
            }
        }
        if !isRunningTests {
            startVolumeTicker()
            refreshTrash()
        }
    }

    /// Keeps free space current. Reading volume capacity is a single cheap
    /// `URLResourceValues` query (no file walking): every 5 s while Clear is
    /// active, every 60 s in the background.
    private func startVolumeTicker() {
        volumeTicker?.cancel()
        volumeTicker = Task { @MainActor [weak self] in
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                let interval: TimeInterval = (NSApp?.isActive ?? false) ? 5 : 60
                if Date().timeIntervalSince(last) >= interval {
                    self.refreshVolume()
                    last = Date()
                }
            }
        }
    }

    // MARK: Permissions

    /// Full Disk Access cannot be queried directly; reading a protected folder that
    /// every account has is the standard probe. Reading does not trigger a prompt.
    static func checkFullDiskAccess() -> Bool {
        let home = PathUtilities.realHomeDirectory
        for probe in [".Trash", "Library/Safari", "Library/Containers/com.apple.stocks"] {
            if (try? FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent(probe).path)) != nil { return true }
        }
        return false
    }

    func refreshPermissions() {
        hasFullDiskAccess = Self.checkFullDiskAccess()
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Launch at login

    /// Registered through `SMAppService`, the system login-item API (visible and
    /// removable in System Settings › General › Login Items).
    var launchAtLogin: Bool {
        get { loginItemEnabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                loginItemError = nil
            } catch {
                loginItemError = error.localizedDescription
            }
            loginItemEnabled = SMAppService.mainApp.status == .enabled
        }
    }
    private(set) var loginItemEnabled = SMAppService.mainApp.status == .enabled
    private(set) var loginItemError: String?

    // MARK: Trash

    /// Lists the Trash and opens the normal confirmation flow. Nothing is removed
    /// until the user confirms (with an extra acknowledgement, since it is permanent).
    /// Items picked in Disk Explorer go to the Trash through the same checks and
    /// confirmation as any cleanup; protected or in-use ones are shown as blocked.
    func reviewExplorerItems(_ paths: [String]) {
        guard !cleanup.isRunning, !paths.isEmpty else { return }
        Task { @MainActor in
            let ctx = await makeContext()
            let candidates = await runOffMain { paths.compactMap { ManualSelection.candidate(path: $0, ctx: ctx) } }
            guard !candidates.isEmpty else {
                cleanup.showMessage("선택한 항목을 확인할 수 없습니다. 이미 사라졌거나 심볼릭 링크일 수 있습니다.")
                return
            }
            cleanup.review(title: "디스크 분석", candidates: candidates)
        }
    }

    /// What AI agents and build scripts left behind, from the last everyday scan.
    var agentLeftovers: [CleanupCandidate] { (general.value?.candidates ?? []).filter(\.isAgentLeftover) }

    /// One click for all of it: every leftover that is not in use or freshly written,
    /// through the usual confirmation.
    func reviewAgentLeftovers() {
        guard !cleanup.isRunning else { return }
        let items = agentLeftovers.filter { $0.risk.isSelectable }
        guard !items.isEmpty else {
            cleanup.showMessage("지금 정리할 수 있는 AI 작업 폴더가 없습니다. 쓰는 중이거나 최근에 쓰인 폴더는 빠집니다.")
            return
        }
        cleanup.review(title: "AI 작업 폴더 정리", candidates: items)
    }

    /// Switches off a running simulator or emulator, then measures developer tools
    /// again so it can be selected for removal.
    func stop(_ action: StopAction) {
        Task { @MainActor in
            switch action {
            case .simulators(let udids):
                for udid in udids where udid.wholeMatch(of: XcodeAdapter.udidPattern) != nil {
                    _ = try? await commandRunner.run(.xcrun, ["simctl", "shutdown", udid], timeout: 60)
                }
            case .emulator(let name):
                _ = await runOffMain { ProcessInspector.terminateEmulators(avdName: name) }
            }
            try? await Task.sleep(for: .seconds(3))
            scanDeveloper()
        }
    }

    func emptyTrash() {
        guard !cleanup.isRunning else { return }
        Task { @MainActor in
            let ctx = await makeContext()
            do {
                let items = try await runOffMain { try TrashScanner().candidates(ctx) }
                if items.isEmpty {
                    cleanup.showMessage("휴지통이 비어 있습니다.")
                } else {
                    cleanup.review(title: "휴지통 비우기", candidates: items)
                }
            } catch {
                cleanup.showMessage("휴지통을 읽을 수 없습니다. 시스템 설정 › 개인정보 보호 및 보안 › 전체 디스크 접근에서 Clear를 허용한 뒤 다시 시도하세요.")
            }
        }
    }

    /// Measures `~/.Trash` off the main thread (at most once a minute unless forced).
    func refreshTrash(force: Bool = false) {
        if !force, let at = trashMeasuredAt, Date().timeIntervalSince(at) < 60 { return }
        trashMeasuredAt = Date()
        trashMeasureGeneration += 1
        let generation = trashMeasureGeneration
        Task { @MainActor in
            let path = PathUtilities.realHomeDirectory.appendingPathComponent(".Trash").path
            let size = await runOffMain { try? DirectorySizer(checksClones: false).measure(path: path) }
            guard generation == trashMeasureGeneration else { return }
            // Unreadable Trash (no Full Disk Access) → unknown. A few unreadable items
            // inside still give a usable lower bound.
            if let size, size.fileCount > 0 || size.inaccessibleCount == 0 {
                trashBytes = size.allocated
                setBreakdownSegment("trash", bytes: size.allocated)
                if case .loaded(var report, let date) = general {
                    report.trashSize = size
                    general = .loaded(report, date)
                }
            } else {
                trashBytes = nil
            }
        }
    }

    /// Shows the expected Trash size right away, then measures it in the background
    /// (a large Trash takes minutes to walk).
    private func refreshTrashSize(after report: CleanupReport) {
        let emptied = report.results.filter { $0.category == .trash && $0.status.isSuccess }.reduce(0) { $0 + $1.estimatedBytes }
        if let current = trashBytes {
            trashBytes = max(0, current + report.trashedBytes - emptied)
        } else if emptied == 0, report.trashedBytes > 0 {
            trashBytes = report.trashedBytes
        }
        refreshTrash(force: true)
    }

    var settings: AppSettings { settingsStore.settings }

    // MARK: Services

    func makePolicy() -> SafetyPolicy {
        var policy = SafetyPolicy(exclusions: settings.excludedPaths)
        policy.addAllowedRoots(settings.projectFolders.map { URL(fileURLWithPath: $0.path) })
        policy.addAllowedRoots(discoveredProjects.map { URL(fileURLWithPath: $0) })
        policy.addAllowedRoots([GeneralCleanupScanner.defaultAgentScratchRoot, GeneralCleanupScanner.defaultSharedTempRoot])
        policy.addProtection("/private/tmp", scope: .exact, reason: "공용 임시 폴더 자체")
        policy.addProtection(GeneralCleanupScanner.defaultAgentScratchRoot.path, scope: .exact, reason: "Claude Code 임시 폴더 자체")
        policy.addAllowedRoots(duplicates.activeRoots)
        policy.addAllowedRoots(largeFiles.activeRoots)
        // The folder being explored, so items picked there can be moved to the Trash
        // (never the whole disk: protections alone would then decide).
        if let root = diskExplorer.rootURL, root.path != "/" { policy.addAllowedRoots([root]) }
        policy.addAllowedRoots([ScreenshotLocator.folder(home: PathUtilities.realHomeDirectory)])
        return policy
    }

    func makeContext(progress: @escaping @Sendable (ScanProgress) -> Void = { _ in }) async -> ScanContext {
        let snapshot = await processInspector.snapshot()
        return ScanContext(policy: makePolicy(), processes: snapshot, commandRunner: commandRunner,
                           fileSystem: fileSystem, progress: progress)
    }

    func makeExecutor() -> CleanupExecutor {
        let validator = CleanupValidator(policy: makePolicy(), fileSystem: fileSystem, commandRunner: commandRunner)
        return CleanupExecutor(validator: validator, fileSystem: fileSystem, processes: processInspector,
                               commandRunner: commandRunner, volumes: volumeService)
    }

    /// Converts background progress callbacks into throttled main-actor updates.
    func progressHandler(_ apply: @escaping @MainActor (ScanProgress) -> Void) -> @Sendable (ScanProgress) -> Void {
        let throttle = ProgressThrottle(interval: 0.1)
        return { progress in
            guard throttle.shouldEmit() else { return }
            Task { @MainActor in apply(progress) }
        }
    }

    // MARK: Task bookkeeping

    @discardableResult
    func run(_ key: String, _ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        tasks[key]?.cancel()
        let task = Task { @MainActor in
            await operation()
        }
        tasks[key] = task
        return task
    }

    func cancel(_ key: String) { tasks[key]?.cancel() }

    func isRunning(_ key: String) -> Bool { tasks[key] != nil }

    private func finish(_ key: String, _ task: Task<Void, Never>) async {
        await task.value
        if tasks[key] == task { tasks[key] = nil }
    }

    // MARK: Volume

    func refreshVolume() {
        do {
            let fresh = try volumeService.volume()
            // Assign only on change so observing views do not re-render needlessly.
            if !isRunningTests { freeSpace.record(available: fresh.availableForImportantUsage, total: fresh.totalCapacity) }
            if fresh != volume {
                volume = fresh
                Self.log.debug("free space now \(fresh.availableForImportantUsage, privacy: .public)")
            }
            volumeError = nil
        } catch {
            volumeError = error.localizedDescription
        }
    }

    // MARK: Scans

    func scanMac() {
        guard !isScanningMac else { return }
        isScanningMac = true
        refreshVolume()
        Task { @MainActor in
            var started: [(String, Task<Void, Never>)] = [("storage", scanStorage()), ("general", scanGeneral())]
            if settings.developerModeEnabled {
                started.append(("developer", scanDeveloper()))
                started.append(("projects", scanProjects()))
            }
            if settings.aiToolsEnabled { started.append(("ai", scanAI())) }
            for (_, task) in started { await task.value }
            isScanningMac = false
            refreshVolume()
            updateLastScanSummary()
        }
    }

    /// Smart Cleanup scan: everyday junk plus developer and AI tool caches (no storage breakdown).
    func scanJunk() {
        refreshVolume()
        scanGeneral()
        if settings.developerModeEnabled { scanDeveloper(); scanProjects() }
        if settings.aiToolsEnabled { scanAI() }
    }

    var isJunkScanning: Bool { general.isLoading || developer.isLoading || ai.isLoading || projectScan.isLoading }

    func cancelJunkScan() {
        for key in ["general", "developer", "ai", "projects"] { cancel(key) }
    }

    /// Registered projects plus Git repositories found in the home folder.
    var allProjectFolders: [ProjectFolder] {
        let registered = settings.projectFolders
        let known = Set(registered.map(\.path))
        return registered + discoveredProjects.filter { !known.contains($0) }
            .map { ProjectFolder(path: $0, bookmark: nil, addedAt: .distantPast) }
    }

    func isDiscovered(_ folder: ProjectFolder) -> Bool {
        !settings.projectFolders.contains { $0.path == folder.path }
    }

    /// Finds projects, then analyses each one (build output, git-ignored outputs).
    @discardableResult
    func scanProjects() -> Task<Void, Never> {
        let task = run("projects") { [self] in
            projectScan = .loading(ScanProgress(phase: "개발 프로젝트 찾는 중"))
            let found = await runOffMain { ProjectDiscovery.find() }
            if Task.isCancelled { projectScan = .idle; return }
            discoveredProjects = found
            let ctx = await makeContext(progress: progressHandler { [weak self] p in
                if self?.projectScan.isLoading == true { self?.projectScan = .loading(p) }
            })
            var reports: [ProjectReport] = []
            for folder in allProjectFolders where FileManager.default.fileExists(atPath: folder.path) {
                if Task.isCancelled { break }
                let report = await ProjectAnalyzer().analyze(projectAt: URL(fileURLWithPath: folder.path), ctx: ctx)
                projects[folder.path] = .loaded(report, Date())
                reports.append(report)
            }
            if Task.isCancelled { projectScan = .idle; return }
            projectScan = .loaded(reports.sorted { $0.cleanable > $1.cleanable }, Date())
        }
        Task { await finish("projects", task) }
        return task
    }

    /// Everything the Smart Cleanup screen shows (respecting the feature switches).
    var junkCandidates: [CleanupCandidate] {
        (general.value?.candidates ?? [])
            + (settings.developerModeEnabled ? developer.value?.flatMap(\.candidates) ?? [] : [])
            + (settings.aiToolsEnabled ? ai.value?.flatMap(\.candidates) ?? [] : [])
            + (settings.developerModeEnabled ? projectScan.value?.flatMap(\.candidates) ?? [] : [])
    }

    func cancelMacScan() {
        for key in ["storage", "general", "developer", "ai", "projects"] { cancel(key) }
    }

    @discardableResult
    func scanStorage() -> Task<Void, Never> {
        let task = run("storage") { [self] in
            storage = .loading(ScanProgress(phase: "저장공간 분류 준비 중"))
            refreshVolume()
            guard let volume else {
                storage = .failed(volumeError ?? "볼륨 정보를 읽지 못했습니다")
                return
            }
            let startedAt = Date()
            let categories = StorageBreakdownScanner.categories(home: PathUtilities.realHomeDirectory,
                                                                personalFolders: settings.overviewFolders)
            let progress = progressHandler { [weak self] p in if self?.storage.isLoading == true { self?.storage = .loading(p) } }
            let result = await StorageBreakdownScanner().scan(categories: categories, volume: volume, progress: progress)
            if Task.isCancelled { storage = .idle; return }
            // Used space as of the end of the scan: files deleted while it ran must not
            // show up as unexplained "시스템 및 기타".
            refreshVolume()
            storeBreakdown(StorageBreakdown(segments: result.segments, volume: volume ?? result.volume))
            // The Trash may have been measured again (after a cleanup) while this scan ran.
            if let measuredAt = trashMeasuredAt, measuredAt > startedAt, let trashBytes {
                setBreakdownSegment("trash", bytes: trashBytes)
            }
        }
        Task { await finish("storage", task) }
        return task
    }

    private func storeBreakdown(_ result: StorageBreakdown, date: Date = Date()) {
        storage = .loaded(result, date)
        settingsStore.lastBreakdown = StoredBreakdown(
            date: date,
            categories: result.segments.map { .init(id: $0.id, title: $0.title, bytes: $0.bytes) },
            unattributed: result.unattributed)
    }

    private func setBreakdownSegment(_ id: String, bytes: Int64) {
        guard case .loaded(let breakdown, _) = storage,
              let current = breakdown.segments.first(where: { $0.id == id })?.bytes else { return }
        adjustBreakdown([id: bytes - current])
    }

    /// Moves cleaned bytes out of the chart's categories (and into the Trash slice
    /// when moved there), so the chart matches without measuring everything again.
    private func adjustBreakdown(after report: CleanupReport) {
        guard case .loaded(let breakdown, _) = storage else { return }
        var deltas: [String: Int64] = [:]
        for r in report.results where r.status.isSuccess {
            if r.category == .trash { deltas["trash", default: 0] -= r.estimatedBytes; continue }
            if let path = r.path, let segment = breakdown.segments.first(where: { s in
                s.id != "trash" && s.paths.contains { PathUtilities.isSameOrDescendant(path, of: $0) }
            }) {
                deltas[segment.id, default: 0] -= r.estimatedBytes
            }
            if r.status == .trashed { deltas["trash", default: 0] += r.estimatedBytes }
        }
        adjustBreakdown(deltas)
    }

    private func adjustBreakdown(_ deltas: [String: Int64]) {
        guard !deltas.isEmpty, case .loaded(let breakdown, let date) = storage else { return }
        let segments = breakdown.segments.map { s -> StorageSegment in
            guard let delta = deltas[s.id], let bytes = s.bytes else { return s }
            return StorageSegment(id: s.id, title: s.title, symbol: s.symbol, paths: s.paths,
                                  bytes: max(0, bytes + delta), isPartial: s.isPartial)
        }.sorted { ($0.bytes ?? -1) > ($1.bytes ?? -1) }
        storeBreakdown(StorageBreakdown(segments: segments, volume: volume ?? breakdown.volume), date: date)
    }

    @discardableResult
    func scanGeneral() -> Task<Void, Never> {
        let task = run("general") { [self] in
            general = .loading(ScanProgress(phase: "스캔 준비 중"))
            let ctx = await makeContext(progress: progressHandler { [weak self] p in
                if self?.general.isLoading == true { self?.general = .loading(p) }
            })
            do {
                let names = await runOffMain { AppCatalog.nameIndex() }
                var scanner = GeneralCleanupScanner()
                scanner.includeContainers = hasFullDiskAccess
                if settings.aiToolsEnabled {
                    scanner.agentScratchRoot = GeneralCleanupScanner.defaultAgentScratchRoot
                    scanner.asideRoot = GeneralCleanupScanner.defaultAsideRoot
                }
                scanner.sharedTempRoot = GeneralCleanupScanner.defaultSharedTempRoot
                var report = try await scanner.scan(ctx, appNames: names)
                // LaunchServices knows apps outside /Applications too (e.g. in ~/Downloads or
                // built by Xcode). Anything it can still resolve is not a leftover.
                report.candidates.removeAll { c in
                    guard c.category == .orphanedAppData else { return false }
                    let id = c.title.split(separator: " ").first.map(String.init) ?? ""
                    return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil
                }
                junkSelection.subtract(general.value?.candidates.map(\.id) ?? [])
                general = .loaded(report, Date())
                generalSelection = Set(report.candidates.filter(\.isDefaultSelected).map(\.id))
                junkSelection.formUnion(generalSelection)
            } catch is CancellationError {
                general = .idle
            } catch {
                general = .failed(error.localizedDescription)
            }
            updateLastScanSummary()
        }
        Task { await finish("general", task) }
        return task
    }

    static func developerAdapters(projects: [String] = []) -> [any ToolAdapter] {
        [XcodeAdapter(), NodeAdapter(), ExpoAdapter(), GradleAdapter(projectFolders: projects), HomebrewAdapter(), DockerAdapter(),
         VirtualMachineAdapter()]
    }

    @discardableResult
    func scanDeveloper() -> Task<Void, Never> {
        let task = run("developer") { [self] in
            developer = .loading(ScanProgress(phase: "개발 도구 감지 중"))
            let ctx = await makeContext(progress: progressHandler { [weak self] p in
                if self?.developer.isLoading == true { self?.developer = .loading(p) }
            })
            // Which Gradle/NDK versions are still needed depends on the projects.
            var projects = allProjectFolders.map(\.path)
            if discoveredProjects.isEmpty { projects += await runOffMain { ProjectDiscovery.find() } }
            let reports = await Self.scanAdapters(Self.developerAdapters(projects: projects), ctx: ctx)
            if Task.isCancelled { developer = .idle; return }
            junkSelection.subtract(developer.value?.flatMap(\.candidates).map(\.id) ?? [])
            developer = .loaded(reports, Date())
            developerSelection = Set(reports.flatMap(\.candidates).filter(\.isDefaultSelected).map(\.id))
            junkSelection.formUnion(developerSelection)
            updateLastScanSummary()
        }
        Task { await finish("developer", task) }
        return task
    }

    @discardableResult
    func scanAI() -> Task<Void, Never> {
        let task = run("ai") { [self] in
            ai = .loading(ScanProgress(phase: "AI 도구 감지 중"))
            let ctx = await makeContext(progress: progressHandler { [weak self] p in
                if self?.ai.isLoading == true { self?.ai = .loading(p) }
            })
            let reports = await Self.scanAdapters(AIToolAdapters.all(), ctx: ctx)
            if Task.isCancelled { ai = .idle; return }
            junkSelection.subtract(ai.value?.flatMap(\.candidates).map(\.id) ?? [])
            ai = .loaded(reports, Date())
            aiSelection = Set(reports.flatMap(\.candidates).filter(\.isDefaultSelected).map(\.id))
            junkSelection.formUnion(aiSelection)
            updateLastScanSummary()
        }
        Task { await finish("ai", task) }
        return task
    }

    /// Adapters run one after another: they share the hard-link-aware sizer, and
    /// running them serially keeps disk I/O polite.
    nonisolated static func scanAdapters(_ adapters: [any ToolAdapter], ctx: ScanContext) async -> [ToolReport] {
        var reports: [ToolReport] = []
        for adapter in adapters {
            if Task.isCancelled { break }
            reports.append(await adapter.scan(ctx))
        }
        return reports.sorted { a, b in
            if a.installed != b.installed { return a.installed }
            return a.measuredBytes > b.measuredBytes
        }
    }

    func analyzeProject(_ folder: ProjectFolder) {
        let key = "project:\(folder.path)"
        let task = run(key) { [self] in
            projects[folder.path] = .loading(ScanProgress(phase: "\(folder.name) 분석 중"))
            guard FileManager.default.fileExists(atPath: folder.path) else {
                projects[folder.path] = .failed("폴더를 찾을 수 없습니다. 이동되었거나 삭제되었을 수 있습니다.")
                return
            }
            let ctx = await makeContext(progress: progressHandler { [weak self] p in
                if self?.projects[folder.path]?.isLoading == true { self?.projects[folder.path] = .loading(p) }
            })
            let report = await ProjectAnalyzer().analyze(projectAt: URL(fileURLWithPath: folder.path), ctx: ctx)
            projects[folder.path] = Task.isCancelled ? .idle : .loaded(report, Date())
        }
        Task { await finish(key, task) }
    }

    func analyzeAllProjects() {
        for folder in settingsStore.resolvedProjectFolders() { analyzeProject(folder) }
        for folder in allProjectFolders where isDiscovered(folder) { analyzeProject(folder) }
    }

    // MARK: Aggregates

    var allScanCandidates: [CleanupCandidate] {
        (general.value?.candidates ?? []) + (developer.value?.flatMap(\.candidates) ?? []) + (ai.value?.flatMap(\.candidates) ?? [])
    }

    /// SAFE path items only — what one-click Smart Clean is allowed to touch.
    var smartCleanCandidates: [CleanupCandidate] {
        var items = general.value?.candidates.filter(\.isDefaultSelected) ?? []
        if settings.developerModeEnabled {
            items += developer.value?.flatMap(\.candidates).filter { $0.isDefaultSelected && $0.target.pathTarget != nil } ?? []
        }
        if settings.aiToolsEnabled {
            items += ai.value?.flatMap(\.candidates).filter { $0.isDefaultSelected && $0.target.pathTarget != nil } ?? []
        }
        return items
    }

    func cleanableBytes(_ candidates: [CleanupCandidate]) -> Int64 {
        candidates.filter { $0.risk != .blocked }.reduce(0) { $0 + $1.estimatedBytes }
    }

    var hasFreshScan: Bool {
        guard let date = general.date else { return false }
        return Date().timeIntervalSince(date) < freshness
    }

    /// One-click cleanup of SAFE items. Rescans first when results are missing or stale.
    func smartClean() {
        guard !cleanup.isRunning else { return }
        Task { @MainActor in
            if !hasFreshScan {
                var pending = [scanGeneral()]
                if settings.developerModeEnabled { pending.append(scanDeveloper()) }
                if settings.aiToolsEnabled { pending.append(scanAI()) }
                for t in pending { await t.value }
            }
            let items = smartCleanCandidates
            if items.isEmpty {
                cleanup.showMessage("지금은 안전하게 자동 정리할 항목이 없습니다. 스마트 청소 화면에서 확인이 필요한 항목을 직접 검토할 수 있습니다.")
            } else {
                cleanup.review(title: "스마트 정리", candidates: items)
            }
        }
    }

    // MARK: After cleanup

    private func didFinishCleanup(_ report: CleanupReport) {
        history.append(report, retentionDays: settings.historyRetentionDays)
        let done = Set(report.results.filter { $0.status.isSuccess }.map(\.candidateID))
        if case .loaded(var r, let d) = general {
            r.candidates.removeAll { done.contains($0.id) }
            general = .loaded(r, d)
        }
        if case .loaded(var reports, let d) = developer {
            for i in reports.indices { reports[i].candidates.removeAll { done.contains($0.id) } }
            developer = .loaded(reports, d)
        }
        if case .loaded(var reports, let d) = ai {
            for i in reports.indices { reports[i].candidates.removeAll { done.contains($0.id) } }
            ai = .loaded(reports, d)
        }
        if case .loaded(var reports, let d) = projectScan {
            for i in reports.indices { reports[i].candidates.removeAll { done.contains($0.id) } }
            projectScan = .loaded(reports, d)
        }
        for (key, state) in projects {
            if case .loaded(let r, let d) = state, r.candidates.contains(where: { done.contains($0.id) }) {
                projects[key] = .loaded(r, d)
                if let folder = allProjectFolders.first(where: { $0.path == key }) { analyzeProject(folder) }
            }
        }
        generalSelection.subtract(done)
        developerSelection.subtract(done)
        aiSelection.subtract(done)
        projectSelection.subtract(done)
        junkSelection.subtract(done)
        refreshVolume()   // before the chart update, so "시스템 및 기타" uses the new used space
        adjustBreakdown(after: report)
        if report.results.contains(where: { $0.category == .trash }) || report.trashedBytes > 0 { refreshTrashSize(after: report) }
        applications.didFinishCleanup(done)
        duplicates.didFinishCleanup(done)
        largeFiles.didFinishCleanup(done)
        startup.didFinishCleanup(done)
        refreshVolume()
        updateLastScanSummary()
    }

    func updateLastScanSummary() {
        guard general.value != nil, let volume else { return }
        let all = allScanCandidates
        settingsStore.lastScan = LastScanSummary(
            date: general.date ?? Date(),
            cleanableBytes: cleanableBytes(all),
            safeBytes: smartCleanCandidates.reduce(0) { $0 + $1.estimatedBytes },
            freeBytes: volume.availableForImportantUsage,
            totalBytes: volume.totalCapacity)
    }

    // MARK: Appearance

    func applyTheme() {
        switch settings.theme {
        case .system: NSApp.appearance = nil
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        }
    }
}
