import Foundation

/// Old data inside a project's `.git` that no branch, tag, stash or reflog entry
/// reaches any more (rewritten history, deleted branches, duplicate packs). Git
/// removes it itself with a plain `git gc`, which keeps anything younger than two
/// weeks; Clear never adds `--prune=now`.
enum GitLeftovers {
    /// What `git gc` keeps regardless (its default `gc.pruneExpire`).
    static let graceAge: TimeInterval = 14 * 86_400
    /// Counting reachable objects is slow, so only large repositories are checked.
    static let minimumPackBytes: Int64 = 500 * 1024 * 1024
    static let minimumReclaimable: Int64 = 200 * 1024 * 1024

    /// Bytes in all packs, and in those old enough for `git gc` to drop objects from.
    /// nil for partial clones (missing objects are fetched on demand; left alone).
    static func packBytes(in gitDirectory: String, now: Date) -> (total: Int64, old: Int64)? {
        let directory = gitDirectory + "/objects/pack"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory),
              !names.contains(where: { $0.hasSuffix(".promisor") }) else { return nil }
        let all = Set(names)
        var total: Int64 = 0, old: Int64 = 0
        for name in names where name.hasSuffix(".pack") {
            // Packs marked `.keep` are never repacked.
            if all.contains(String(name.dropLast(5)) + ".keep") { continue }
            var st = stat()
            guard lstat(directory + "/" + name, &st) == 0 else { continue }
            total += Int64(st.st_size)
            if now.timeIntervalSince1970 - TimeInterval(st.st_mtimespec.tv_sec) >= graceAge { old += Int64(st.st_size) }
        }
        return (total, old)
    }

    static func candidate(projectAt path: String, ctx: ScanContext, minimumPackBytes: Int64 = minimumPackBytes,
                          minimumReclaimable: Int64 = minimumReclaimable) async -> CleanupCandidate? {
        // A `.git` file means a worktree or submodule; its data belongs to another repository.
        guard ctx.isDirectory(URL(fileURLWithPath: path + "/.git")),
              !ctx.policy.exclusions.contains(where: {
                  PathUtilities.isSameOrDescendant(path, of: $0) || PathUtilities.isStrictDescendant($0, of: path)
              }),
              let packs = packBytes(in: path + "/.git", now: ctx.scannedAt),
              packs.old >= minimumPackBytes else { return nil }
        ctx.progress(ScanProgress(phase: "\((path as NSString).lastPathComponent) 분석 중", detail: ".git"))
        guard let result = try? await ctx.commandRunner.run(
            .git, ["-C", path, "rev-list", "--disk-usage", "--objects", "--all", "--reflog", "--indexed-objects"], timeout: 60),
              result.succeeded,
              let reachable = Int64(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let reclaimable = min(packs.total - reachable, packs.old)
        guard reclaimable >= minimumReclaimable else { return nil }
        let name = (path as NSString).lastPathComponent
        return CleanupCandidate(
            id: "git-leftovers:\(path)", title: "\(name) · 옛 git 데이터",
            subtitle: PathUtilities.abbreviated(path + "/.git", home: ctx.home.path),
            category: .gitData, ruleID: "project.git.leftovers", risk: .manual,
            riskReason: "어떤 브랜치·태그에도 없는 옛 커밋과 중복 데이터",
            impact: "`git gc`로 정리합니다. 현재 파일, 브랜치, 태그, stash는 그대로이고 2주가 안 된 데이터도 남습니다.",
            regenerable: false,
            size: SizeInfo(logical: reclaimable, allocated: reclaimable, fileCount: 1),
            lastModified: nil,
            target: .command(TrustedCommand(tool: .git, arguments: ["-C", path, "gc"])),
            guards: [], preferredMethod: .permanent, allowsPermanentRemoval: true,
            warning: "지운 브랜치 등에서 떨어져 나간 옛 커밋은 되살릴 수 없게 됩니다. 크기는 예상치입니다.")
    }
}
