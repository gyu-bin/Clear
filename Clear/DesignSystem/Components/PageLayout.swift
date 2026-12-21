import SwiftUI

/// Scrolling page. The title and actions live in the window toolbar (native
/// macOS), so content starts directly without a duplicated in-page header.
struct PageContainer<Actions: View, Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var content: () -> Content

    var body: some View {
        PageBody(content: content)
            .background(ClearColor.background)
            .pageChrome(title: title, subtitle: subtitle, actions: actions)
    }
}

/// Shared by top-level pages and the scrolling states of fixed pages.
struct PageBody<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl, content: content)
                .padding(.horizontal, ClearMetrics.pagePadding)
                .padding(.vertical, Space.l)
                .frame(maxWidth: ClearMetrics.contentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
    }
}

/// Finder icon for a path.
struct AppIcon: View {
    let path: String
    var size: CGFloat = 32

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable().interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The subject of a scan and its primary action share one baseline across pages.
struct PageHeading<Actions: View>: View {
    let title: String
    let detail: String
    var symbol: String? = nil
    var path: String? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: Space.m) {
            if let path {
                AppIcon(path: path, size: 54)
            } else if let symbol {
                Image(systemName: symbol).font(.system(size: 32, weight: .regular))
                    .foregroundStyle(.secondary).frame(width: 54, height: 54)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(title).font(ClearFont.pageTitle).lineLimit(1).truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                Text(detail).font(ClearFont.body).monospacedDigit().foregroundStyle(.secondary)
                    .lineSpacing(2)
            }
            Spacer(minLength: Space.s)
            actions().fixedSize()
        }
    }
}

struct PageSection<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeader(title, subtitle: subtitle)
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .ruledRows()
        }
    }
}

/// Single row with a native control or right-aligned measurement.
struct DetailRow<Accessory: View>: View {
    let title: String
    var detail: String? = nil
    var symbol: String? = nil
    @ViewBuilder var accessory: () -> Accessory

    init(_ title: String, detail: String? = nil, symbol: String? = nil,
         @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.accessory = accessory
    }

    var body: some View {
        HStack(spacing: Space.m) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.secondary).frame(width: 24).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(ClearFont.body.weight(.medium))
                if let detail {
                    Text(detail).font(ClearFont.callout).foregroundStyle(ClearColor.textTertiary)
                        .lineSpacing(2)
                }
            }
            Spacer(minLength: Space.s)
            accessory()
        }
        .padding(.vertical, Space.m)
        .accessibilityElement(children: .contain)
    }
}

extension View {
    func ruledRows() -> some View {
        overlay(alignment: .top) { RowDivider() }
            .overlay(alignment: .bottom) { RowDivider() }
    }

    func resultTable() -> some View {
        tableStyle(.inset(alternatesRowBackgrounds: false))
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 30)
    }
}

/// Non-scrolling page for table / list layouts that manage their own scrolling.
struct FixedPage<Actions: View, Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var content: () -> Content

    var body: some View {
        // One container, so modifiers apply once (not to each child of a multi-view builder).
        VStack(spacing: 0) { content() }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(ClearColor.background)
            .pageChrome(title: title, subtitle: subtitle, actions: actions)
    }
}

extension View {
    func pageChrome<Actions: View>(title: String, subtitle: String?, @ViewBuilder actions: () -> Actions) -> some View {
        navigationTitle(title)
            .navigationSubtitle(subtitle ?? "")
            .toolbar { ToolbarItemGroup(placement: .primaryAction) { actions() } }
    }
}

/// Section title with optional trailing accessory; no container.
struct SectionHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Text(title).font(ClearFont.sectionTitle).foregroundStyle(ClearColor.textPrimary).accessibilityAddTraits(.isHeader)
            if let subtitle { Text(subtitle).font(ClearFont.caption).foregroundStyle(ClearColor.textTertiary) }
            Spacer()
            trailing()
        }
    }
}

/// "3분 전 스캔"
struct FreshnessLabel: View {
    let date: Date?
    var prefix = "스캔"

    var body: some View {
        if let date {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                Text("\(date.formatted(.relative(presentation: .named))) \(prefix)")
                    .font(ClearFont.caption).foregroundStyle(ClearColor.textTertiary)
            }
        }
    }
}

/// Slim control bar under the toolbar for view switches and filters, so the
/// window toolbar stays small (a crowded toolbar forces a minimum width on the
/// detail column and squeezes the sidebar).
struct ControlBar<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.m) { content() }
                .padding(.horizontal, ClearMetrics.pagePadding)
                .padding(.vertical, Space.s)
            Divider()
        }
    }
}

/// Compact search field for control bars.
struct SearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: "magnifyingglass").foregroundStyle(ClearColor.textTertiary).font(.system(size: 11))
            TextField(prompt, text: $text).textFieldStyle(.plain).font(ClearFont.callout)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(ClearColor.textTertiary)
                    .accessibilityLabel("검색어 지우기")
            }
        }
        .padding(.horizontal, Space.s).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: Radius.m, style: .continuous).fill(ClearColor.elevated))
        .frame(minWidth: 110, idealWidth: 180, maxWidth: 200)
    }
}

/// Selection and review controls stay visible while results scroll.
struct ActionBar<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: Space.m, content: content)
                .padding(.horizontal, Space.l)
                .padding(.vertical, 10)
        }
        .background(.bar)
    }
}
