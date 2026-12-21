import QuickLook
import SwiftUI

struct LargeFilesView: View {
    @Environment(\.appModel) private var app
    @State private var sortOrder = [KeyPathComparator(\LargeFileItem.allocatedSize, order: .reverse)]
    @State private var preview: URL?

    var body: some View {
        let model = app.largeFiles
        @Bindable var bindable = model
        FixedPage(title: "대용량 파일", subtitle: model.state.value.map { "\($0.items.count)개 · \($0.scannedFiles.formatted())개 파일 검사" }) {
            if model.state.value != nil && !model.state.isLoading {
                Button { model.scan() } label: { Label("다시 스캔", systemImage: "arrow.clockwise") }
            }
        } content: {
            switch model.state {
            case .idle:
                PageBody {
                    PageHeading(title: "홈 폴더", detail: "50MB 이상인 파일을 찾고 아래 조건에 맞는 결과를 표시합니다.",
                                path: PathUtilities.realHomeDirectory.path) {
                        Button("스캔 시작") { model.scan() }.primaryButton()
                    }
                    PageSection(title: "표시 조건") {
                        LargeFileFilters(model: model, compact: false)
                    }
                    Text("iCloud에만 있는 파일은 내려받지 않습니다. 직접 선택한 파일만 휴지통으로 이동합니다.")
                        .font(ClearFont.callout).foregroundStyle(.secondary)
                }
            case .loading(let p):
                ScanProgressView(progress: p, onCancel: { model.cancel() }).padding(ClearMetrics.pagePadding)
                Spacer()
            case .failed(let e):
                ErrorStateView(message: e) { model.scan() }.padding(ClearMetrics.pagePadding)
                Spacer()
            case .loaded(let result, _):
                ControlBar {
                    LargeFileFilters(model: model, compact: true)
                    Spacer(minLength: 0)
                    SearchField(prompt: "파일 검색", text: $bindable.search)
                }
                let items = model.visibleItems.sorted(using: sortOrder)
                if items.isEmpty {
                    EmptyStateView(symbol: "line.3.horizontal.decrease", title: "조건에 맞는 파일이 없습니다",
                                   message: "크기 기준이나 필터를 바꿔 보세요.")
                        .frame(maxHeight: .infinity)
                } else {
                    selectAll(items, model: model)
                    Divider()
                    table(items, model: model)
                }
                actionBar(result, model: model)
            }
        }
        .quickLookPreview($preview)
    }

    private func selectAll(_ items: [LargeFileItem], model: LargeFilesModel) -> some View {
        let bindings = items.map { item in
            Binding<Bool>(get: { model.checked.contains(item.id) },
                          set: { on in if on { model.checked.insert(item.id) } else { model.checked.remove(item.id) } })
        }
        let checked = items.filter { model.checked.contains($0.id) }
        return HStack(spacing: Space.s) {
            Toggle(sources: bindings, isOn: \.self) { Text("전체 선택").font(ClearFont.callout) }.toggleStyle(.checkbox)
            Text("\(items.count)개 중 \(checked.count)개 · 전체 \(items.reduce(0) { $0 + $1.allocatedSize }.formattedBytes)")
                .font(ClearFont.numericSmall).foregroundStyle(ClearColor.textTertiary)
            Spacer()
            Text("스페이스로 미리보기 · 더블 클릭으로 Finder에서 보기").font(ClearFont.caption).foregroundStyle(ClearColor.textTertiary)
        }
        .padding(.leading, Space.l + 1).padding(.trailing, Space.l).padding(.vertical, 6)
    }

    private func table(_ items: [LargeFileItem], model: LargeFilesModel) -> some View {
        @Bindable var model = model
        return Table(items, selection: $model.focused, sortOrder: $sortOrder) {
            TableColumn("") { (item: LargeFileItem) in
                Toggle("", isOn: Binding(get: { model.checked.contains(item.id) },
                                         set: { on in if on { model.checked.insert(item.id) } else { model.checked.remove(item.id) } }))
                    .toggleStyle(.checkbox).labelsHidden()
                    .accessibilityLabel("\(item.name) 선택")
            }
            .width(18)
            TableColumn("이름", value: \.name) { (item: LargeFileItem) in
                HStack(spacing: Space.s) {
                    AppIcon(path: item.path, size: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: Space.xs) {
                            Text(item.name).lineLimit(1)
                            if item.isHidden { TagBadge(text: "숨김") }
                        }
                        Text(PathUtilities.abbreviated(item.folder)).font(ClearFont.caption).foregroundStyle(ClearColor.textTertiary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .padding(.vertical, 2)
            }
            .width(min: 148, ideal: 300)
            TableColumn("크기", value: \.allocatedSize) { (item: LargeFileItem) in
                Text(item.allocatedSize.formattedBytes).font(ClearFont.numeric).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 60, ideal: 76)
            TableColumn("최근 사용", value: \.lastUsed) { (item: LargeFileItem) in
                Text(item.lastOpened.map { $0.formatted(.relative(presentation: .named)) } ?? "기록 없음")
                    .foregroundStyle(item.lastOpened == nil ? ClearColor.textTertiary : ClearColor.textSecondary)
            }
            .width(min: 90, ideal: 120)
            TableColumn("수정일", value: \.modified) { (item: LargeFileItem) in
                Text(item.modified.formatted(date: .numeric, time: .omitted)).foregroundStyle(ClearColor.textSecondary)
            }
            .width(min: 90, ideal: 100)
            TableColumn("종류") { (item: LargeFileItem) in
                Text(item.type.title).foregroundStyle(ClearColor.textSecondary)
            }
            .width(min: 60, ideal: 80)
        }
        .resultTable()
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first {
                Button("미리보기") { preview = URL(fileURLWithPath: id) }
                Button("Finder에서 보기") { FinderActions.reveal(id) }
                Button("경로 복사") { FinderActions.copyPath(id) }
            }
        } primaryAction: { ids in
            if let id = ids.first { FinderActions.reveal(id) }
        }
        .onKeyPress(.space) {
            guard let id = model.focused else { return .ignored }
            preview = preview == nil ? URL(fileURLWithPath: id) : nil
            return .handled
        }
    }

    private func actionBar(_ result: LargeFileScanResult, model: LargeFilesModel) -> some View {
        let selected = result.items.filter { model.checked.contains($0.id) }
        return ActionBar {
            Text("\(selected.count)개 선택").font(ClearFont.callout)
            Text(selected.reduce(0) { $0 + $1.allocatedSize }.formattedBytes).font(ClearFont.numeric).foregroundStyle(ClearColor.textSecondary)
            if result.skippedCloudOnly > 0 {
                Text("iCloud에만 있는 파일 \(result.skippedCloudOnly)개는 건너뜀").font(ClearFont.caption).foregroundStyle(ClearColor.textTertiary)
            }
            Spacer()
            FreshnessLabel(date: model.state.date)
            Button("휴지통으로 이동…") { model.requestCleanup() }.primaryButton().disabled(selected.isEmpty)
        }
    }
}

private struct LargeFileFilters: View {
    @Bindable var model: LargeFilesModel
    let compact: Bool

    var body: some View {
        if compact {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.m) {
                    sizePicker
                    typePicker.labelsHidden().fixedSize()
                    agePicker.labelsHidden().fixedSize()
                    Toggle("숨김 파일", isOn: $model.includeHidden).toggleStyle(.checkbox).font(ClearFont.callout)
                }
                HStack(spacing: Space.m) {
                    sizePicker
                    Menu {
                        typePicker
                        agePicker
                        Divider()
                        Toggle("숨김 파일 표시", isOn: $model.includeHidden)
                    } label: {
                        let count = [model.type != nil, model.age != .any, !model.includeHidden].filter { $0 }.count
                        Label(count == 0 ? "필터" : "필터 \(count)", systemImage: "line.3.horizontal.decrease")
                    }
                    .fixedSize()
                }
            }
        } else {
            DetailRow("최소 크기", symbol: "externaldrive") { sizePicker }
            RowDivider(leading: 36)
            DetailRow("파일 종류", symbol: "doc") { typePicker.labelsHidden().fixedSize() }
            RowDivider(leading: 36)
            DetailRow("마지막 사용", symbol: "clock") { agePicker.labelsHidden().fixedSize() }
            RowDivider(leading: 36)
            DetailRow("숨김 파일 표시", symbol: "eye.slash") {
                Toggle("숨김 파일 표시", isOn: $model.includeHidden).labelsHidden().toggleStyle(.switch)
            }
        }
    }

    private var sizePicker: some View {
        Picker("최소 크기", selection: $model.thresholdMB) {
            ForEach([50, 100, 500, 1024], id: \.self) { size in
                Text(size == 1024 ? "1GB 이상" : "\(size)MB 이상").tag(size)
            }
        }.labelsHidden().fixedSize()
    }

    private var typePicker: some View {
        Picker("파일 종류", selection: $model.type) {
            Text("모든 종류").tag(FileTypeGroup?.none)
            Divider()
            ForEach(FileTypeGroup.allCases.filter { $0 != .folder }, id: \.self) { Text($0.title).tag(FileTypeGroup?.some($0)) }
        }
    }

    private var agePicker: some View {
        Picker("마지막 사용", selection: $model.age) {
            ForEach(LargeFilesModel.AgeFilter.allCases) { Text($0.title).tag($0) }
        }.help("마지막으로 연 날짜가 없으면 수정일을 기준으로 합니다.")
    }
}
