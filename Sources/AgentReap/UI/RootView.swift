import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    var scrolls = true

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 1190
            let sidebarWidth: CGFloat = wide ? 232 : 208
            HStack(alignment: .top, spacing: 0) {
                Sidebar().frame(width: sidebarWidth, height: geometry.size.height)
                page(width: geometry.size.width - sidebarWidth, windowWidth: geometry.size.width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .background(Theme.bg)
        .foregroundStyle(Theme.text)
        .tint(Theme.text)
        .ignoresSafeArea()
        .frame(minWidth: 720, minHeight: 580)
    }

    @ViewBuilder private func page(width: CGFloat, windowWidth: CGFloat) -> some View {
        switch model.page {
        case .checkup:
            CheckupPage(contentWidth: width, windowWidth: windowWidth, scrolls: scrolls)
        case .tools: ToolsPage()
        case .rules: RulesPage()
        case .guardLog: GuardLogPage()
        case .settings: SettingsPage()
        }
    }
}

private struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                AppMark(size: 42)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("TailClear").font(.system(size: 20, weight: .semibold)).tracking(-0.6)
                    Text("清尾 · AI 耗电与残留体检").font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 66)
            .padding(.bottom, 28)

            VStack(spacing: 4) {
                ForEach(Page.sidebar.filter { $0 != .settings }) { SidebarItem(page: $0) }
            }

            Spacer(minLength: 20)
            SidebarItem(page: .settings)

            HStack(spacing: 8) {
                StatusDot(color: model.health.healthy ? Theme.safe : Theme.warning)
                Text(model.health.detail).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
            .padding(.horizontal, 4)
            .rowRule()
            .padding(.horizontal, 4)
            .padding(.top, 12)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 20)
        .background(Theme.sidebar)
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 1) }
    }
}

private struct SidebarItem: View {
    @Environment(AppModel.self) private var model
    @State private var hovered = false
    let page: Page

    private var selected: Bool { model.page == page }

    private var description: String {
        switch page {
        case .checkup: return "查看能耗和待处理进程"
        case .tools: return "管理已发现的 AI 工具"
        case .rules: return "设置提醒与关闭条件"
        case .guardLog: return "查看守护状态和处理记录"
        case .settings: return "调整外观、告警和诊断方式"
        }
    }

    private var count: Int {
        switch page {
        case .checkup: return model.checkup.aiSuspects.count
        case .tools: return model.discoveredTools.filter(\.running).count
        case .rules: return model.rulesCorrupted ? 1 : 0
        default: return 0
        }
    }

    var body: some View {
        Button { model.go(page) } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: page.symbol)
                    .font(.system(size: 15))
                    .frame(width: 18, height: 19)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.title).font(.system(size: 13, weight: .semibold))
                    Text(description).font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
                if count > 0 { CountBadge(count: count) }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovered ? Theme.hover : selected ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.border, lineWidth: 1) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Theme.text : Theme.secondary)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
