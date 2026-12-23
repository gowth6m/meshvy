import DesignSystem
import SwiftUI

/// A page in one of the settings dialogs: its sidebar title and icon.
protocol SettingsTab: CaseIterable, Identifiable, Hashable where AllCases: RandomAccessCollection {
    var title: String { get }
    var icon: String { get }
    /// A gap above this item in the sidebar, as in Claude's settings.
    var startsGroup: Bool { get }
}

/// The frame both settings dialogs share, Settings and Project settings: a
/// title bar with a close button, a sidebar of pages, and the page.
struct SettingsDialog<Tab: SettingsTab, Content: View>: View {
    var title: String
    @Binding var tab: Tab
    var close: () -> Void
    @ViewBuilder var page: (Tab) -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(Theme.ui(14, .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").font(Theme.ui(13, .medium)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .keyboardShortcut(.cancelAction)
                .help("Close (esc)")
            }
            .padding(.horizontal, 18)
            .frame(height: 48)

            Divider().overlay(Theme.hairline)

            HStack(spacing: 0) {
                sidebar
                Divider().overlay(Theme.hairline)
                page(tab)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(width: 940, height: 760)
        .background(Theme.surfaceSunken)
        .tint(Theme.accent)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Tab.allCases) { item in
                if item.startsGroup { Spacer().frame(height: 12) }
                Button {
                    tab = item
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.icon).font(Theme.ui(13)).frame(width: 18)
                        Text(item.title).font(Theme.ui(13, tab == item ? .medium : .regular))
                        Spacer()
                    }
                    .foregroundStyle(tab == item ? Theme.textPrimary : Theme.textSecondary)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 7).fill(tab == item ? Theme.fill : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
            }
            Spacer()
        }
        .padding(12)
        .frame(width: 190)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Building blocks

/// A page's title and the line under it.
struct PageHeader: View {
    var title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.ui(15, .semibold)).foregroundStyle(Theme.textPrimary)
            if let subtitle {
                Text(subtitle).font(Theme.ui(12.5)).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 10)
    }
}

/// A scrolling page with even margins.
struct Page<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) { content }
                .padding(.horizontal, 26)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A label on the left, its control on the right.
struct SettingRow<Trailing: View>: View {
    var title: String
    var detail: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: detail == nil ? .center : .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.ui(13)).foregroundStyle(Theme.textPrimary)
                if let detail {
                    Text(detail).font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
        .frame(minHeight: 30)
    }
}

/// A label with a switch.
struct ToggleRow: View {
    var title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingRow(title: title, detail: detail) {
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .pointingHandCursor()
        }
    }
}

/// A title in bold over a group of rows.
struct GroupTitle: View {
    var title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Theme.ui(13, .semibold)).foregroundStyle(Theme.textPrimary)
            if let detail {
                Text(detail).font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
