import SwiftUI

/// "정크 파일" hub: one scan over everyday junk, developer and AI caches.
/// Summary first (what was found, what the smart selection would clean),
/// details on demand (the full table).
struct SmartCleanupView: View {
    @Environment(\.appModel) private var model
    @State private var showDetails = false
    @State private var group: JunkGroup?

    var body: some View {
        FixedPage(title: "스마트 청소", subtitle: model.general.date.map { "\($0.formatted(.relative(presentation: .named))) 스캔" }) {
            if !model.isJunkScanning && model.general.value != nil {
                Button { model.scanJunk() } label: { Label("다시 스캔", systemImage: "arrow.clockwise") }
                    .keyboardShortcut("r", modifiers: [.command, .option])
            }
        } content: {
            if model.isJunkScanning {
                ScanProgressView(progress: model.general.progress ?? model.developer.progress ?? model.ai.progress
                                 ?? ScanProgress(phase: "마무리 중"),
                                 onCancel: { model.cancelJunkScan() })
                    .padding(ClearMetrics.pagePadding)
                Spacer()
            } else if let error = model.general.error {
                ErrorStateView(message: error) { model.scanJunk() }.padding(ClearMetrics.pagePadding)
                Spacer()
            } else if let report = model.general.value {
                if showDetails {
                    JunkDetailView(report: report, back: { showDetails = false }, group: $group)
                } else {
                    JunkSummary(report: report, showDetails: openDetails)
                }
            } else {
                PageBody {
                    PageHeading(title: "정리할 항목 찾기", detail: "스캔 후 지울 항목을 선택할 수 있습니다.",
                                symbol: SidebarItem.smartCleanup.symbol) {
                        Button("스캔 시작") { model.scanJunk() }.primaryButton()
                    }
                    PageSection(title: "스캔 대상") {
                        DetailRow("캐시 및 로그", detail: "앱과 브라우저가 저장한 임시 데이터와 로그", symbol: "square.stack.3d.up")
                        RowDivider(leading: 36)
                        DetailRow("파일 및 첨부 파일", detail: "스크린샷, 다운로드한 설치 파일, 메일 첨부 파일 사본", symbol: "doc.on.doc")
                        RowDivider(leading: 36)
                        DetailRow("앱 잔여 파일", detail: "제거한 앱의 데이터와 연결이 끊긴 시작 항목", symbol: "app.dashed")
                        if model.settings.developerModeEnabled {
                            RowDivider(leading: 36)
                            DetailRow("개발자 도구", detail: "개발 도구 캐시와 프로젝트 빌드 결과물", symbol: SidebarItem.developer.symbol)
                        }
                        if model.settings.aiToolsEnabled {
                            RowDivider(leading: 36)
                            DetailRow("AI 도구", detail: "도구별 캐시와 로그, 직접 선택할 수 있는 모델과 기록", symbol: SidebarItem.aiTools.symbol)
                        }
                    }
                }
            }
        }
    }

    private func openDetails(_ g: JunkGroup?) {
        group = g
        showDetails = true
    }
}

/// Summary in the spirit of "발견된 파일 → 종류별 → 스마트 선택 → 정리".
private struct JunkSummary: View {
    let report: GeneralScanReport
    let showDetails: (JunkGroup?) -> Void
    @Environment(\.appModel) private var model

    var body: some View {
        let all = model.junkCandidates.filter { $0.risk != .blocked }
        let groups = Dictionary(grouping: all, by: JunkGroup.of)
            .map { (group: $0.key, items: $0.value, bytes: $0.value.reduce(0) { $0 + $1.estimatedBytes }) }
            .sorted { $0.bytes > $1.bytes }
        let total = all.reduce(0) { $0 + $1.estimatedBytes }
        let selected = all.filter { model.junkSelection.contains($0.id) }
        let selectedBytes = selected.reduce(0) { $0 + $1.estimatedBytes }

        PageBody {
            PageHeading(title: "\(total.formattedBytes) 발견", detail: "정리 후보 \(all.count)개",
                        symbol: SidebarItem.smartCleanup.symbol) {
                Button("세부 정보 보기") { showDetails(nil) }.secondaryButton()
            }
            if total > 0 {
                CapacityBar(segments: groups.map {
                    CapacitySegment(id: $0.group.id, title: $0.group.title, bytes: $0.bytes, color: $0.group.color)
                }, total: total, height: 22)
            }
            PageSection(title: "항목별 용량") {
                if groups.isEmpty {
                    DetailRow("정리할 항목이 없습니다.", symbol: "checkmark.circle")
                }
                ForEach(Array(groups.enumerated()), id: \.element.group) { index, entry in
                    if index > 0 { RowDivider(leading: 36) }
                    Button { showDetails(entry.group) } label: {
                        HStack(spacing: Space.m) {
                            Image(systemName: entry.group.symbol).foregroundStyle(entry.group.color).frame(width: 24)
                            Text(entry.group.title).font(ClearFont.body)
                            Spacer()
                            let safe = entry.items.filter { $0.risk == .safe }.count
                            if safe > 0 { Text("안전 \(safe)").font(ClearFont.caption).foregroundStyle(.secondary) }
                            let held = model.junkCandidates.filter { $0.risk == .blocked && JunkGroup.of($0) == entry.group }
                            if !held.isEmpty {
                                Text("보호 \(held.count) · \(held.reduce(0) { $0 + $1.estimatedBytes }.formattedBytes)")
                                    .font(ClearFont.caption).foregroundStyle(ClearColor.textTertiary)
                                    .help("사용 중이거나 지우면 안 되는 항목 — 합계에서 빠짐")
                            }
                            Text("\(entry.items.count)개").font(ClearFont.numericSmall).foregroundStyle(ClearColor.textTertiary)
                            Text(entry.bytes.formattedBytes).font(ClearFont.numeric).frame(minWidth: 76, alignment: .trailing)
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(ClearColor.textTertiary)
                        }
                        .padding(.vertical, Space.m)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverHighlight()
                    .accessibilityHint("세부 정보 보기")
                }
                infoRows
            }
            let heldBack = all.filter { $0.risk == .safe && !$0.runningGuards.isEmpty }
            if !heldBack.isEmpty {
                let apps = Array(Set(heldBack.flatMap(\.runningGuards))).sorted().prefix(3).joined(separator: ", ")
                Text("\(apps) 실행 중 · \(heldBack.count)개(\(heldBack.reduce(0) { $0 + $1.estimatedBytes }.formattedBytes))는 선택에서 제외했습니다. 앱을 종료한 뒤 다시 스캔하세요.")
                    .font(ClearFont.callout).foregroundStyle(.secondary)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ActionBar {
                Text("스마트 선택").font(ClearFont.headline)
                Text(selected.isEmpty ? "세부 정보에서 항목을 선택하세요." : "\(selected.count)개 선택")
                    .font(ClearFont.callout).foregroundStyle(.secondary)
                Spacer()
                ByteFigure(bytes: selectedBytes, font: ClearFont.figureSmall)
                Button("정리…") {
                    model.cleanup.review(title: "스마트 청소", candidates: selected)
                }
                .primaryButton()
                .disabled(selected.isEmpty || model.cleanup.isRunning)
            }
        }
    }

    /// Facts that are not cleanable by Clear, shown so the numbers add up.
    @ViewBuilder private var infoRows: some View {
        if let volume = model.volume, volume.purgeable > 0 {
            RowDivider(leading: 36)
            infoRow("internaldrive", "제거 가능 공간", volume.purgeable,
                    "macOS가 공간이 필요할 때 자동으로 비웁니다. 직접 지울 수 없어 합계에서 제외했습니다.")
        }
        if let logs = report.systemLogBytes, logs > 0 {
            RowDivider(leading: 36)
            infoRow("lock.doc", "시스템 로그", logs, "관리자 권한이 필요해 Clear는 지우지 않습니다.")
        }
        if let trash = model.trashBytes, trash > 0 {
            RowDivider(leading: 36)
            HStack(spacing: Space.m) {
                Image(systemName: "trash").foregroundStyle(ClearColor.textTertiary).frame(width: 24)
                Text("휴지통").font(ClearFont.body).foregroundStyle(ClearColor.textSecondary)
                Spacer()
                Button("비우기…") { model.emptyTrash() }.buttonStyle(.link).font(ClearFont.callout)
                Text(trash.formattedBytes).font(ClearFont.numeric).foregroundStyle(ClearColor.textSecondary)
                    .frame(minWidth: 76, alignment: .trailing)
                Color.clear.frame(width: 10)
            }
            .padding(.vertical, Space.m)
        }
    }

    private func infoRow(_ symbol: String, _ title: String, _ bytes: Int64, _ help: String) -> some View {
        HStack(spacing: Space.m) {
            Image(systemName: symbol).foregroundStyle(ClearColor.textTertiary).frame(width: 24)
            Text(title).font(ClearFont.body).foregroundStyle(ClearColor.textSecondary)
            Image(systemName: "info.circle").font(.system(size: 11)).foregroundStyle(ClearColor.textTertiary).help(help)
            Spacer()
            Text("정리 대상 아님").font(ClearFont.caption).foregroundStyle(ClearColor.textTertiary)
            Text(bytes.formattedBytes).font(ClearFont.numeric).foregroundStyle(ClearColor.textSecondary)
                .frame(minWidth: 76, alignment: .trailing)
            Color.clear.frame(width: 10)
        }
        .padding(.vertical, Space.m)
        .help(help)
    }
}
