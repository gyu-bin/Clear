import SwiftUI

struct SettingsView: View {
    @Environment(\.appModel) private var model

    var body: some View {
        @Bindable var store = model.settingsStore
        PageBody {
            SettingsBlock("화면") {
                LabeledContent("테마") {
                    Picker("테마", selection: $store.settings.theme) {
                        ForEach(AppSettings.Theme.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden().fixedSize()
                }
                PreferenceSwitch("메뉴 막대 아이콘 표시", isOn: $store.settings.showMenuBarIcon)
            }

            SettingsBlock("기능") {
                PreferenceSwitch("개발자 모드", isOn: $store.settings.developerModeEnabled)
                PreferenceSwitch("AI 도구 관리", isOn: $store.settings.aiToolsEnabled)
            }

            SettingsBlock("홈에서 스캔할 폴더", note: "처음 스캔할 때 macOS에서 폴더 접근 권한을 요청합니다.") {
                ForEach([("Documents", "문서"), ("Desktop", "데스크탑"), ("Downloads", "다운로드"), ("Pictures", "사진"),
                         ("Movies", "동영상"), ("Music", "음악")], id: \.0) { folder, title in
                    PreferenceSwitch(title, isOn: Binding(
                        get: { store.settings.overviewFolders.contains(folder) },
                        set: { on in
                            if on { store.settings.overviewFolders.append(folder) }
                            else { store.settings.overviewFolders.removeAll { $0 == folder } }
                        }))
                }
            }

            SettingsBlock("개발 프로젝트 폴더") {
                ForEach(store.settings.projectFolders) { folder in
                    HStack {
                        Label(PathUtilities.abbreviated(folder.path), systemImage: "folder")
                        Spacer()
                        Button("해제") { store.removeProjectFolder(folder) }.buttonStyle(.borderless)
                    }
                }
                Button("프로젝트 폴더 추가…") {
                    FinderActions.chooseFolders(message: "개발 프로젝트 폴더를 선택하세요").forEach { store.addProjectFolder($0) }
                }
            }

            SettingsBlock("제외 경로", note: "이 폴더와 하위 항목은 정리 대상에서 제외됩니다.") {
                ForEach(store.settings.excludedPaths, id: \.self) { path in
                    HStack {
                        Label(PathUtilities.abbreviated(path), systemImage: "nosign")
                        Spacer()
                        Button("제외 해제") { store.settings.excludedPaths.removeAll { $0 == path } }.buttonStyle(.borderless)
                    }
                }
                Button("제외할 폴더 추가…") {
                    for url in FinderActions.chooseFolders(message: "정리에서 제외할 폴더를 선택하세요") {
                        let path = PathUtilities.canonicalPath(url.path) ?? url.path
                        if !store.settings.excludedPaths.contains(path) { store.settings.excludedPaths.append(path) }
                    }
                }
            }

            SettingsBlock("정리 방식", note: "휴지통 우선을 끄면 재생성 가능한 캐시만 즉시 삭제합니다. 사용자 파일·앱·중복 파일·모델은 항상 휴지통으로 이동합니다. 정리 전 확인은 안전을 위해 끌 수 없습니다.") {
                PreferenceSwitch("휴지통 우선", isOn: $store.settings.preferTrash)
                PreferenceSwitch("정리 전 항상 확인", isOn: .constant(true))
                    .disabled(true)
            }

            SettingsBlock("정리 기록") {
                LabeledContent("보관 기간") {
                    Picker("보관 기간", selection: $store.settings.historyRetentionDays) {
                        Text("30일").tag(30); Text("90일").tag(90); Text("180일").tag(180); Text("1년").tag(365); Text("무제한").tag(0)
                    }
                    .labelsHidden().fixedSize()
                }
                .onChange(of: store.settings.historyRetentionDays) { _, days in model.history.prune(retentionDays: days) }
                LabeledContent("저장된 기록", value: "\(model.history.records.count)개")
            }

            SettingsBlock("정리 알림", note: "Clear가 실행 중일 때 캐시, 삭제한 앱의 잔여 파일, 6개월 넘게 열지 않은 대용량 파일을 확인합니다. 파일은 자동으로 삭제되지 않습니다.") {
                PreferenceSwitch("주기적으로 정리할 항목 알려주기", isOn: Binding(
                    get: { store.settings.autoScanEnabled },
                    set: { on in
                        store.settings.autoScanEnabled = on
                        if on { Task { _ = await BackgroundMonitor.requestAuthorization() } }
                    }))
                LabeledContent("주기") {
                    Picker("주기", selection: $store.settings.autoScanIntervalHours) {
                        Text("매일").tag(24); Text("매주").tag(168); Text("매달").tag(720)
                    }
                    .labelsHidden().fixedSize()
                }
                .disabled(!store.settings.autoScanEnabled)
                LabeledContent("정리할 항목이 \(store.settings.reminderThresholdGB)GB 이상일 때 알림") {
                    Stepper("정리 알림 기준", value: $store.settings.reminderThresholdGB, in: 1...200)
                        .labelsHidden()
                }
                .disabled(!store.settings.autoScanEnabled)
                PreferenceSwitch("로그인할 때 메뉴 막대에서 조용히 실행", isOn: Binding(
                    get: { model.launchAtLogin }, set: { model.launchAtLogin = $0 }))
                if let error = model.loginItemError {
                    Text(error).font(ClearFont.caption).foregroundStyle(ClearColor.danger)
                }
                if let last = store.settings.lastReminderCheck {
                    LabeledContent("마지막 확인", value: last.formatted(.relative(presentation: .named)))
                }
            }

            SettingsBlock("저장 공간 알림", note: "15분마다 여유 공간을 확인하고 하루에 한 번만 알립니다.") {
                PreferenceSwitch("저장공간 부족 알림", isOn: Binding(
                    get: { store.settings.lowStorageAlertEnabled },
                    set: { on in
                        store.settings.lowStorageAlertEnabled = on
                        if on { Task { _ = await BackgroundMonitor.requestAuthorization() } }
                    }))
                LabeledContent("여유 공간이 \(store.settings.lowStorageThresholdGB)GB 미만일 때 알림") {
                    Stepper("여유 공간 기준", value: $store.settings.lowStorageThresholdGB, in: 5...500, step: 5)
                        .labelsHidden()
                }
                .disabled(!store.settings.lowStorageAlertEnabled)
            }

            SettingsBlock("권한", note: "전체 디스크 접근을 한 번 허용하면 문서·데스크탑 등 폴더마다 접근을 묻지 않고, 휴지통 비우기도 사용할 수 있습니다. 허용하지 않아도 다른 기능은 동작하며 일부 위치는 ‘접근 제한’으로 표시됩니다. Clear는 관리자 권한(sudo)을 요청하지 않고, 데이터를 외부로 보내지 않습니다.") {
                LabeledContent("전체 디스크 접근") {
                    Label(model.hasFullDiskAccess ? "허용됨" : "허용 안 됨", systemImage: model.hasFullDiskAccess ? "checkmark.circle.fill" : "minus.circle")
                        .foregroundStyle(model.hasFullDiskAccess ? ClearColor.success : ClearColor.textSecondary)
                }
                Button("개인정보 보호 및 보안 설정 열기") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
                }
                Button("권한 상태 다시 확인") { model.refreshPermissions() }
            }
        }
        .labeledContentStyle(SettingRowStyle())
        .background(ClearColor.background)
        .navigationTitle("설정")
    }
}

private struct SettingRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Space.m) {
            configuration.label
            Spacer()
            configuration.content
        }
    }
}

private struct SettingsBlock<Content: View>: View {
    let title: String
    let note: String?
    @ViewBuilder let content: () -> Content

    init(_ title: String, note: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.note = note
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            PageSection(title: title) {
                Group { content() }
                    .padding(.vertical, Space.s)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .overlay(alignment: .bottom) { RowDivider() }
            }
            if let note {
                Text(note).font(ClearFont.callout).foregroundStyle(.secondary)
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct PreferenceSwitch: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        LabeledContent(title) {
            Toggle(title, isOn: $isOn).toggleStyle(.switch).labelsHidden()
        }
    }
}
