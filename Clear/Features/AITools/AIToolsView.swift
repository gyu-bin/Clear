import SwiftUI

struct AIToolsView: View {
    @Environment(\.appModel) private var model

    var body: some View {
        @Bindable var model = model
        FixedPage(title: "AI 도구", subtitle: model.ai.date.map { "\($0.formatted(.relative(presentation: .named))) 스캔" }) {
            if model.settings.aiToolsEnabled && !model.ai.isLoading && model.ai.value != nil {
                Button { model.scanAI() } label: { Label("다시 스캔", systemImage: "arrow.clockwise") }
            }
        } content: {
            if !model.settings.aiToolsEnabled {
                EmptyStateView(symbol: "brain", title: "AI 도구 관리가 꺼져 있습니다", message: "켜면 AI 도구의 캐시·로그·모델 사용량을 분석합니다.",
                               actionTitle: "켜기") { model.settingsStore.settings.aiToolsEnabled = true }
                    .frame(maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    switch model.ai {
                    case .idle:
                        ToolScanStart(kind: .ai) { model.scanAI() }
                    case .loading(let p):
                        ScanProgressView(progress: p, onCancel: { model.cancel("ai") }).padding(ClearMetrics.pagePadding)
                        Spacer()
                    case .failed(let e):
                        ErrorStateView(message: e) { model.scanAI() }.padding(ClearMetrics.pagePadding)
                        Spacer()
                    case .loaded(let reports, _):
                        AISelectionNotice()
                            .padding(.horizontal, ClearMetrics.pagePadding).padding(.vertical, 10)
                        Divider()
                        ToolBrowser(reports: reports, checked: $model.aiSelection, reviewTitle: "AI 도구 정리")
                    }
                }
            }
        }
    }
}

struct AISelectionNotice: View {
    var body: some View {
        Label("오래된 Codex 대화, Cursor 대화 저장소와 로컬 모델은 직접 선택해야 정리됩니다. Cursor 대화 저장소를 지우면 로그인 정보도 함께 사라집니다.", systemImage: "info.circle")
            .font(ClearFont.callout).foregroundStyle(.secondary).lineSpacing(2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
