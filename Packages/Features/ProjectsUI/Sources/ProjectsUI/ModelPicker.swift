import DesignSystem
import ProjectKit
import SwiftUI

/// The model something runs on, as a badge that opens the picker.
struct ModelMenu: View {
    var model: ProjectsModel
    var current: ModelChoice
    /// Given, the popover also sets how hard the model thinks, for models
    /// that take an effort.
    var onEffort: ((Effort?) -> Void)? = nil
    var onSelect: (ModelChoice) -> Void
    @Environment(\.composerDensity) private var density
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 5) {
                Circle().fill(ModelBadge.tint(current)).frame(width: 7, height: 7)
                if density < .tight {
                    Text(ModelBadge.name(current)).font(Theme.ui(12, .medium)).foregroundStyle(Theme.textSecondary)
                        .lineLimit(1).fixedSize()
                }
                if density == .regular, let via = ModelBadge.via(current) {
                    Text(via).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                }
                if density == .regular, onEffort != nil, let effort = current.effort {
                    Text(effort.title).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                }
                Image(systemName: "chevron.down").font(Theme.ui(8, .bold)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7).fill(hovering || open ? Theme.fill : Color.clear))
            .contentShape(Rectangle())
        }
        .pointingHandCursor()
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(current.label): change the model" + (onEffort != nil && current.supportsEffort ? " or its effort" : ""))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(spacing: 0) {
                if let onEffort, current.supportsEffort {
                    EffortRow(current: current.effort, onSelect: onEffort)
                    Divider().overlay(Theme.hairline)
                }
                ModelPicker(model: model, current: current) { choice in
                    open = false
                    onSelect(choice)
                }
            }
            .background(Theme.surfaceSunken)
        }
    }
}

/// How hard the model thinks, at the top of the model popover: higher thinks
/// longer and uses more of the plan's limits.
private struct EffortRow: View {
    var current: Effort?
    var onSelect: (Effort?) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("Effort").font(Theme.ui(11.5, .medium)).foregroundStyle(Theme.textSecondary)
            Picker("Effort", selection: Binding(get: { current }, set: { onSelect($0) })) {
                Text("Default").tag(Effort?.none)
                ForEach(Effort.allCases, id: \.self) { effort in
                    Text(effort.title).tag(Effort?.some(effort))
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .pointingHandCursor()
        }
        .padding(10)
        .help("How hard the model thinks. Higher thinks longer and uses more of your limits.")
    }
}

/// Every model OpenConvoy knows, searchable, grouped by how it runs.
struct ModelPicker: View {
    var model: ProjectsModel
    var current: ModelChoice?
    var onSelect: (ModelChoice) -> Void
    @State private var query = ""
    @State private var showUnavailable = false

    private struct Group: Identifiable {
        var id: String
        var title: String
        var models: [CatalogModel]
    }

    private var groups: [Group] {
        let found = model.catalog.search(query).filter { item in
            if isCurrent(item) { return true }
            // Hidden in Settings ▸ Models; still found by name.
            if model.isHidden(item.choice) && query.isEmpty { return false }
            return showUnavailable || model.isAvailable(item.choice)
        }
        var order: [String] = []
        var byKey: [String: Group] = [:]
        for item in found {
            let key = item.choice.runtime == .api ? "api-\(item.choice.provider.rawValue)" : item.choice.runtime.rawValue
            if byKey[key] == nil {
                let title = item.choice.runtime == .api
                    ? "\(item.choice.provider.displayName) API"
                    : item.choice.runtime.displayName
                byKey[key] = Group(id: key, title: title, models: [])
                order.append(key)
            }
            byKey[key]?.models.append(item)
        }
        return order.compactMap { byKey[$0] }.map { group in
            var group = group
            group.models = Array(group.models.prefix(query.isEmpty ? 40 : 200))
            return group
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.textTertiary)
                TextField("Search \(model.catalog.usable.count) models", text: $query)
                    .textFieldStyle(.plain)
                    .font(Theme.ui(12.5))
            }
            .padding(10)
            Divider().overlay(Theme.hairline)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.title.uppercased())
                                .font(Theme.ui(9.5, .heavy)).tracking(0.6)
                                .foregroundStyle(Theme.textTertiary)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 2)
                            ForEach(group.models) { item in
                                row(item)
                            }
                        }
                    }
                    if groups.isEmpty {
                        Text(showUnavailable ? "No model matches." : "No model you can run matches. Add a key in Settings, show every model, or unhide models in Settings ▸ Models.")
                            .font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                            .padding(10)
                    }
                }
                .padding(8)
            }
            .frame(height: 360)

            Divider().overlay(Theme.hairline)
            HStack {
                Toggle("Show models without a key", isOn: $showUnavailable)
                    .pointingHandCursor()
                    .toggleStyle(.checkbox)
                    .font(Theme.ui(11))
                Spacer()
                if model.refreshingCatalog {
                    ProgressView().controlSize(.mini)
                } else {
                    Button {
                        model.refreshCatalog()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .pointingHandCursor()
                    .buttonStyle(.borderless)
                    .help("Fetch each provider's model list again")
                }
            }
            .padding(10)
        }
        .frame(width: 380)
        .background(Theme.surfaceSunken)
    }

    private func row(_ item: CatalogModel) -> some View {
        let available = model.isAvailable(item.choice)
        let selected = isCurrent(item)
        return Button {
            onSelect(item.choice)
        } label: {
            HStack(spacing: 8) {
                Circle().fill(ModelBadge.tint(item.choice)).frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(Theme.ui(12, .medium)).foregroundStyle(available ? Theme.textPrimary : Theme.textTertiary).lineLimit(1)
                    Text(Self.detail(item, available: available) + (model.isHidden(item.choice) ? " · hidden" : "")).font(Theme.ui(10)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark").font(Theme.ui(10, .bold)).foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Theme.fill : Color.clear))
            .contentShape(Rectangle())
        }
        .pointingHandCursor()
        .buttonStyle(.plain)
    }

    private func isCurrent(_ item: CatalogModel) -> Bool {
        current.map { $0.runtime == item.choice.runtime && $0.provider == item.choice.provider && $0.model == item.choice.model } ?? false
    }

    static func detail(_ item: CatalogModel, available: Bool) -> String {
        var parts = [item.choice.model]
        if let context = item.contextLength { parts.append("\(context / 1000)k context") }
        if let input = item.inputPrice, let output = item.outputPrice {
            parts.append(String(format: "$%.2f / $%.2f per M", input, output))
        }
        if !available {
            parts.append(item.choice.runtime == .api ? "needs a key" : "not installed")
        }
        return parts.joined(separator: " · ")
    }
}
