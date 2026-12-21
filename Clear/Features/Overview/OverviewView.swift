import Charts
import SwiftUI

/// Home dashboard. Every figure comes from real data: the volume (always), the
/// last Mac scan (labelled with its age when not from this session), the Trash,
/// cleanup history and the locally recorded free-space samples.
struct OverviewView: View {
    @Environment(\.appModel) private var model

    var body: some View {
        PageContainer(title: "저장 공간") {
            Button("디스크 분석") { model.selection = .diskExplorer }
        } content: {
            VolumeSummary()
            if let error = model.general.error, !model.isScanningMac {
                ErrorStateView(message: error) { model.scanMac() }
            }
            CleanupSummary()
            if model.general.value != nil { RecommendationsSection() }
            DisclosureGroup("저장 공간 및 정리 추이") {
                HStack(alignment: .top, spacing: Space.xl) {
                    FreeSpaceTrend().frame(maxWidth: .infinity)
                    CleanupBars().frame(maxWidth: .infinity)
                }
                .padding(.vertical, Space.l)
            }
            .font(ClearFont.headline)
            if let restricted = model.general.value?.restrictedLocations, !restricted.isEmpty {
                PermissionNoticeView(title: "일부 위치는 읽을 수 없어 제외했습니다",
                                     message: "접근이 제한된 위치는 0 B가 아니라 ‘접근 제한’으로 표시됩니다.",
                                     paths: restricted)
            }
        }
    }
}

// MARK: - Volume and storage categories

private struct VolumeSummary: View {
    @Environment(\.appModel) private var model
    @State private var hoveredID: String?
    @State private var folders: [String: [String]] = [:]

    var body: some View {
        if let volume = model.volume {
            let segments = breakdown(for: volume)
            VStack(alignment: .leading, spacing: Space.l) {
                PageHeading(title: volume.name,
                            detail: "\(volume.totalCapacity.formattedBytes) 중 \(volume.used.formattedBytes) 사용 중",
                            path: "/") {
                    if !model.isScanningMac {
                        Button(model.general.value == nil ? "Mac 스캔" : "다시 스캔") { model.scanMac() }
                            .primaryButton().fixedSize()
                            .help("저장 공간과 정리할 항목을 확인합니다 (⌘R)")
                    }
                }
                VStack(spacing: Space.s) {
                    CapacityBar(segments: segments, total: volume.totalCapacity, height: 22,
                                used: volume.used, highlighted: hoveredID, hover: { hoveredID = $0 })
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(volume.availableForImportantUsage.formattedBytes) 사용 가능")
                            .font(ClearFont.headline.monospacedDigit())
                        if volume.purgeable > 0 {
                            Text("제거 가능 공간 \(volume.purgeable.formattedBytes) 포함")
                                .font(ClearFont.callout).foregroundStyle(.secondary)
                                .help("공간이 필요하면 macOS가 자동으로 비웁니다.")
                        }
                        Spacer()
                        Text("\(volume.usedFraction, format: .percent.precision(.fractionLength(0))) 사용 중")
                            .font(ClearFont.numericSmall).foregroundStyle(.secondary)
                    }
                }
                if segments.first?.id != "used" {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 40), GridItem(.flexible())], spacing: 0) {
                        ForEach(segments) { segment in
                            categoryRow(segment, total: volume.totalCapacity)
                        }
                    }
                    .task(id: model.settings.overviewFolders) {
                        let personal = model.settings.overviewFolders
                        folders = await runOffMain {
                            let categories = StorageBreakdownScanner.categories(home: PathUtilities.realHomeDirectory,
                                                                               personalFolders: personal)
                            return Dictionary(uniqueKeysWithValues: categories.map { category in
                                let paths = category.browseRoot.map { [$0] }
                                    ?? category.paths.filter { FileManager.default.fileExists(atPath: $0) }
                                return (category.id, paths)
                            })
                        }
                    }
                }
                if model.isScanningMac {
                    MacScanProgress()
                } else if model.storage.value == nil, let stored = model.settingsStore.lastBreakdown {
                    Text("항목별 용량은 \(stored.date.formatted(.relative(presentation: .named))) 스캔 기준입니다.")
                        .font(ClearFont.callout).foregroundStyle(.secondary)
                } else if model.storage.value == nil {
                    Text("Mac을 스캔하면 폴더별 사용량이 표시됩니다.")
                        .font(ClearFont.callout).foregroundStyle(.secondary)
                }
            }
        } else {
            ErrorStateView(message: model.volumeError ?? "디스크 정보를 읽지 못했습니다.") { model.refreshVolume() }
            if model.isScanningMac {
                MacScanProgress()
            } else {
                Button("Mac 스캔") { model.scanMac() }.primaryButton()
            }
        }
    }

    private func categoryRow(_ segment: CapacitySegment, total: Int64) -> some View {
        let paths = folders[segment.id] ?? []
        let title = Text(segment.title).font(ClearFont.body).lineLimit(1)
        return HStack(spacing: Space.s) {
            Circle().fill(segment.color).frame(width: 8, height: 8)
            if let first = paths.first, paths.count == 1 {
                Button { explore(first) } label: {
                    HStack(spacing: Space.xs) {
                        title
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .help("디스크 분석에서 \(PathUtilities.abbreviated(first)) 열기")
            } else if !paths.isEmpty {
                // macOS menu labels keep only the title and icon. The measurements
                // belong to the row so they remain visible beside the menu.
                Menu {
                    ForEach(paths, id: \.self) { path in Button(PathUtilities.abbreviated(path)) { explore(path) } }
                } label: { title }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("디스크 분석에서 열 폴더 선택")
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                title
            }
            Spacer(minLength: 0)
            Text(segment.bytes.formattedBytes).font(ClearFont.numeric).fixedSize()
            Text(Double(segment.bytes) / Double(max(total, 1)), format: .percent.precision(.fractionLength(0)))
                .font(ClearFont.numericSmall).foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
        .padding(.horizontal, Space.s).frame(height: 30)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .background(hoveredID == segment.id ? ClearColor.hover : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
        .onHover { inside in
            if inside { hoveredID = segment.id }
            else if hoveredID == segment.id { hoveredID = nil }
        }
    }

    private func explore(_ path: String) {
        model.selection = .diskExplorer
        model.diskExplorer.scan(URL(fileURLWithPath: path))
    }

    /// Keep category sizes from the last scan and recalculate "시스템 및 기타"
    /// against the current used space as the volume changes.
    private func breakdown(for volume: VolumeInfo) -> [CapacitySegment] {
        let items: [(String, String, Int64?)]
        if let breakdown = model.storage.value {
            items = breakdown.segments.map { ($0.id, $0.title, $0.bytes) }
        } else if let stored = model.settingsStore.lastBreakdown {
            items = stored.categories.map { ($0.id, $0.title, $0.bytes) }
        } else {
            return [CapacitySegment(id: "used", title: "사용 중", bytes: volume.used, color: ClearColor.accentBright)]
        }
        let unattributed = max(0, volume.used - items.reduce(0) { $0 + ($1.2 ?? 0) })
        let total = Double(max(volume.totalCapacity, 1))
        let palette = ClearColor.seriesColors
        var result: [CapacitySegment] = []
        var small: Int64 = 0
        for (id, title, size) in items {
            guard let bytes = size, bytes > 0 else { continue }
            if Double(bytes) / total >= 0.01 && result.count < palette.count {
                result.append(CapacitySegment(id: id, title: title, bytes: bytes, color: palette[result.count]))
            } else {
                small += bytes
            }
        }
        if small > 0 {
            result.append(CapacitySegment(id: "small", title: "그 밖의 폴더", bytes: small, color: ClearColor.chart[6]))
        }
        result.append(CapacitySegment(id: "other", title: "시스템 및 기타", bytes: unattributed, color: ClearColor.chart[7]))
        return result
    }
}

private struct MacScanProgress: View {
    @Environment(\.appModel) private var model

    var body: some View {
        let progress = model.general.progress ?? model.developer.progress ?? model.ai.progress
            ?? model.projectScan.progress ?? model.storage.progress ?? ScanProgress(phase: "마무리 중")
        ScanProgressView(progress: progress, onCancel: { model.cancelMacScan() })
    }
}

// MARK: - Cleanup summary

private struct CleanupSummary: View {
    @Environment(\.appModel) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeader("공간 확보") {
                FreshnessLabel(date: model.general.date)
            }
            VStack(spacing: 0) {
                safeRow
                if model.general.value != nil {
                    RowDivider(leading: 36)
                    agentRow
                }
                RowDivider(leading: 36)
                trashRow
                RowDivider(leading: 36)
                historyRow
            }
            .ruledRows()
        }
    }

    private var safeRow: some View {
        let safe = model.smartCleanCandidates
        let scanned = model.general.value != nil
        let lastScan = model.settingsStore.lastScan.map {
            "\($0.date.formatted(.relative(presentation: .named))) 분석 결과 \($0.safeBytes.formattedBytes) · 다시 스캔해 확인하세요"
        }
        return SummaryRow(title: scanned ? "안전하게 정리 가능" : "캐시 및 임시 파일", symbol: SidebarItem.smartCleanup.symbol,
                          value: scanned ? safe.reduce(0) { $0 + $1.estimatedBytes }.formattedBytes : nil,
                          detail: scanned ? "검증된 캐시·로그 \(safe.count)개"
                                          : lastScan ?? "캐시, 로그 및 임시 작업 폴더") {
            if scanned {
                Button("정리…") { model.smartClean() }.primaryButton()
                    .disabled(safe.isEmpty || model.cleanup.isRunning || model.isScanningMac)
            } else {
                Button("스마트 청소") { model.selection = .smartCleanup }.secondaryButton()
            }
        }
    }

    /// Build folders, project copies and session folders AI agents left behind.
    private var agentRow: some View {
        let all = model.agentLeftovers
        let ready = all.filter { $0.risk.isSelectable }
        let busy = all.filter { $0.risk == .blocked }
        let detail = busy.isEmpty ? "끝난 작업이 남긴 빌드·사본 \(ready.count)개"
            : "\(ready.count)개 정리 가능 · 사용 중 \(busy.count)개(\(busy.reduce(0) { $0 + $1.estimatedBytes }.formattedBytes))는 제외"
        return SummaryRow(title: "AI 작업 폴더", symbol: "tray.full",
                          value: ready.reduce(0) { $0 + $1.estimatedBytes }.formattedBytes, detail: detail) {
            Button("검토…") { model.reviewAgentLeftovers() }
                .secondaryButton()
                .disabled(ready.isEmpty || model.cleanup.isRunning || model.isScanningMac)
                .help("쓰는 중이거나 최근에 쓰인 폴더는 빼고, 확인 후 정리합니다")
        }
    }

    private var trashRow: some View {
        let detail: String
        if let bytes = model.trashBytes {
            detail = bytes > 0 ? "휴지통을 비우면 공간이 확보됩니다." : "비어 있습니다."
        } else if model.hasFullDiskAccess {
            detail = "아직 크기를 확인할 수 없습니다."
        } else {
            detail = model.settings.fullDiskAccessNoticeDismissed ? "전체 디스크 접근이 필요합니다."
                : "전체 디스크 접근을 허용하면 휴지통과 앱 데이터를 확인할 수 있습니다."
        }
        return SummaryRow(title: "휴지통", symbol: "trash", value: model.trashBytes?.formattedBytes, detail: detail) {
            if let bytes = model.trashBytes {
                Button("비우기…") { model.emptyTrash() }.secondaryButton().disabled(bytes == 0)
            } else if !model.hasFullDiskAccess {
                Button("시스템 설정…") { model.openFullDiskAccessSettings() }.secondaryButton()
            } else {
                Button("다시 확인") { model.refreshTrash(force: true) }.secondaryButton()
            }
        }
    }

    private var historyRow: some View {
        let records = model.history.records
        // Only space actually freed: moving to the Trash frees nothing until it is
        // emptied, and counting both would count the same files twice.
        let total = records.reduce(Int64(0)) { $0 + $1.removedBytes }
        return SummaryRow(title: "지금까지 확보한 공간", symbol: "clock.arrow.circlepath",
                          value: total.formattedBytes,
                          detail: records.first.map { "\(records.count)회 · 최근 \($0.finishedAt.formatted(.relative(presentation: .named)))" }
                                 ?? "아직 정리 기록이 없습니다") {
            Button("기록 보기") { model.selection = .history }.secondaryButton().disabled(records.isEmpty)
        }
    }
}

private struct SummaryRow<Action: View>: View {
    let title: String
    let symbol: String
    let value: String?
    let detail: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        DetailRow(title, detail: detail, symbol: symbol) {
            if let value {
                Text(value).font(ClearFont.numeric).contentTransition(.numericText()).fixedSize()
            }
            action().frame(width: 94, alignment: .trailing)
        }
    }
}

// MARK: - Charts

private struct FreeSpaceTrend: View {
    @Environment(\.appModel) private var model

    var body: some View {
        let samples = model.freeSpace.samples(lastDays: 30)
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeader("여유 공간 추이", subtitle: "최근 30일")
            if samples.count < 2 {
                ChartPlaceholder(symbol: "chart.xyaxis.line", text: "Clear를 사용하는 동안 30분 간격으로 기록이 쌓입니다.")
            } else {
                let values = samples.map { Double($0.available) / 1e9 }
                let low = (values.min() ?? 0), high = (values.max() ?? 1)
                let pad = max(2, (high - low) * 0.25)
                Chart(samples) { s in
                    LineMark(x: .value("시각", s.date), y: .value("여유 공간", Double(s.available) / 1e9))
                        .foregroundStyle(ClearColor.accentBright)
                        .lineStyle(StrokeStyle(lineWidth: 1.8))
                        .interpolationMethod(.monotone)
                }
                .chartYScale(domain: max(0, low - pad)...(high + pad))
                .chartYAxis { gbAxis }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisValueLabel(format: .dateTime.month(.defaultDigits).day()).font(ClearFont.caption)
                    }
                }
                .frame(height: 150)
            }
        }
    }
}

private struct CleanupBars: View {
    @Environment(\.appModel) private var model

    private struct Bar: Identifiable {
        let id: UUID
        let label: String
        let gigabytes: Double
        let trash: Bool
    }

    var body: some View {
        let records = Array(model.history.records.prefix(8).reversed())
        let bars = records.flatMap { r -> [Bar] in
            let label = r.finishedAt.formatted(.dateTime.month(.defaultDigits).day().hour().minute())
            return [Bar(id: r.id, label: label, gigabytes: Double(r.removedBytes) / 1e9, trash: false),
                    Bar(id: UUID(), label: label, gigabytes: Double(r.trashedBytes) / 1e9, trash: true)]
        }
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeader("최근 정리", subtitle: records.isEmpty ? nil : "최근 \(records.count)회")
            if records.isEmpty {
                ChartPlaceholder(symbol: "chart.bar", text: "정리를 실행하면 확보한 용량이 여기에 쌓입니다.")
            } else {
                Chart(bars) { b in
                    BarMark(x: .value("정리", b.label), y: .value("용량", b.gigabytes), width: .ratio(0.55))
                        .foregroundStyle(by: .value("방법", b.trash ? "휴지통으로 이동" : "즉시 삭제"))
                        .cornerRadius(3)
                }
                .chartForegroundStyleScale(["즉시 삭제": ClearColor.accentBright, "휴지통으로 이동": ClearColor.chart[1]])
                .chartLegend(position: .top, alignment: .trailing)
                .chartYAxis { gbAxis }
                .chartXAxis(.hidden)
                .frame(height: 150)
            }
        }
    }
}

private var gbAxis: some AxisContent {
    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(ClearColor.separator)
        AxisValueLabel {
            if let v = value.as(Double.self) { Text("\(v, format: .number.precision(.fractionLength(0...1)))GB").font(ClearFont.caption) }
        }
    }
}

private struct ChartPlaceholder: View {
    let symbol: String
    let text: String

    var body: some View {
        VStack(spacing: Space.s) {
            Image(systemName: symbol).font(.system(size: 22, weight: .light)).foregroundStyle(ClearColor.textTertiary)
            Text(text).font(ClearFont.caption).foregroundStyle(ClearColor.textTertiary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 150)
    }
}

// MARK: - Recommendations

private struct RecommendationsSection: View {
    @Environment(\.appModel) private var model

    var body: some View {
        let top = Array(model.allScanCandidates.filter { $0.risk == .safe || $0.risk == .review }
            .sorted { $0.estimatedBytes > $1.estimatedBytes }.prefix(6))
        if !top.isEmpty {
            VStack(alignment: .leading, spacing: Space.m) {
                SectionHeader("용량이 큰 정리 추천", subtitle: "전체 후보 \(model.cleanableBytes(model.allScanCandidates).formattedBytes)")
                VStack(spacing: 0) {
                    ForEach(Array(top.enumerated()), id: \.element.id) { index, c in
                        if index > 0 { RowDivider(leading: 32) }
                        Button { model.selection = destination(for: c) } label: {
                            HStack(spacing: Space.s) {
                                SymbolTile(symbol: c.category.symbol)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(c.title).font(ClearFont.body).lineLimit(1)
                                    Text(c.riskReason).font(ClearFont.caption).foregroundStyle(ClearColor.textTertiary).lineLimit(1)
                                }
                                Spacer()
                                RiskBadge(risk: c.risk)
                                Text(c.estimatedBytes.formattedBytes).font(ClearFont.numeric).frame(minWidth: 72, alignment: .trailing)
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(ClearColor.textTertiary)
                            }
                            .padding(.horizontal, Space.s).padding(.vertical, Space.s)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverHighlight()
                    }
                }
            }
        }
    }

    private func destination(for c: CleanupCandidate) -> SidebarItem {
        switch c.domain {
        case .developer, .projects: .developer
        case .aiTools: .aiTools
        default: .smartCleanup
        }
    }
}
