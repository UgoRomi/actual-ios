import SwiftUI

/// Actual's rules page: every rule in plain language, in the order they run, to edit, apply, or delete.
/// With a payee, as Actual's payees page opens it: that payee's rules.
struct RulesView: View {
    var payeeID: String? = nil
    var payeeName: String? = nil
    @Environment(AppModel.self) private var model
    @State private var rules: [Rule] = []
    @State private var loadError: String?
    @State private var search = ""
    @State private var editing: RuleEditRoute?
    @State private var editMode: EditMode = .inactive
    @State private var selection: Set<String> = []
    @State private var deleting: [String] = []

    private var describer: RuleDescriber { RuleDescriber(model: model) }
    private var shown: [Rule] {
        let describer = describer
        return rules.filter { search.isEmpty || describer.describe($0).localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        let describer = describer
        List(selection: $selection) {
            Group {
                if let error = model.errorMessage ?? loadError { Section { ErrorNotice(message: error) } }
                Section {
                    ForEach(shown) { rule in
                        row(rule, describer: describer)
                            .tag(rule.id)
                            // Schedules keep their rules, as in Actual.
                            .selectionDisabled(rule.isSchedule)
                            .swipeActions {
                                if !rule.isSchedule {
                                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = [rule.id] }
                                }
                            }
                    }
                } footer: {
                    if !shown.isEmpty { Text("Rules run in the order shown: those that run first, then the rest, then those that run last.") }
                }
            }.themedRows()
        }
        .themedPage()
        .environment(\.editMode, $editMode)
        .overlay {
            if shown.isEmpty && loadError == nil {
                ContentUnavailableView(search.isEmpty ? "No rules" : "No matching rules", systemImage: "wand.and.rays",
                                       description: Text(search.isEmpty ? "Rules categorize, rename, and tidy transactions as they arrive." : ""))
            }
        }
        .navigationTitle("Rules")
        .navigationSubtitle(payeeName ?? "")
        .searchable(text: $search, prompt: "Search rules")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(editMode.isEditing ? "Done" : "Select") {
                    withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                    selection = []
                }.disabled(rules.allSatisfy(\.isSchedule) && !editMode.isEditing)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add rule", systemImage: "plus") { editing = RuleEditRoute(rule: .new(payeeID: payeeID)) }
                    .disabled(model.isBusy || editMode.isEditing)
            }
            if editMode.isEditing {
                ToolbarItem(placement: .bottomBar) {
                    Button(selection.isEmpty ? "Delete" : "Delete \(selection.count)", role: .destructive) {
                        deleting = Array(selection)
                    }.disabled(selection.isEmpty || model.isBusy)
                }
            }
        }
        .task(id: model.dataRevision) { await load() }
        .sheet(item: $editing) { route in RuleEditor(rule: route.rule) }
        .confirmationDialog(deleting.count == 1 ? "Delete this rule?" : "Delete \(deleting.count) rules?",
                            isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }),
                            titleVisibility: .visible) {
            Button(deleting.count == 1 ? "Delete Rule" : "Delete Rules", role: .destructive) {
                let ids = deleting
                Task {
                    if await model.perform(.deleteRules, arguments: ["ids": .array(ids.map { .string($0) })]) {
                        selection = []
                        editMode = .inactive
                    }
                }
            }
        }
    }

    @ViewBuilder private func row(_ rule: Rule, describer: RuleDescriber) -> some View {
        let label = VStack(alignment: .leading, spacing: 6) {
            if let stage = rule.stage {
                Text(stage == "pre" ? "Runs first" : "Runs last").font(.caption.weight(.semibold))
                    .foregroundStyle(ActualTheme.accent)
            }
            Text(describer.describe(rule)).font(.subheadline).foregroundStyle(Color.primary)
                .multilineTextAlignment(.leading)
            if rule.isSchedule {
                Label("From a schedule", systemImage: "calendar").font(.caption).foregroundStyle(.secondary)
            } else if !rule.isEditable {
                Label("Edit in Actual", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
        // While selecting, a tap selects the rule instead of opening it.
        if editMode.isEditing { label } else { Button { editing = RuleEditRoute(rule: rule) } label: { label } }
    }

    private func load() async {
        do { rules = try await model.rules(payeeID: payeeID); loadError = nil }
        catch { loadError = error.localizedDescription }
    }
}

extension Rule {
    /// As Actual's "Create new rule": if the payee is the one given, set a category.
    static func new(payeeID: String?) -> Rule {
        var rule = Rule.new()
        if let payeeID { rule.conditions[0].raw["value"] = .string(payeeID) }
        return rule
    }
}

struct RuleEditRoute: Identifiable {
    let id = UUID()
    let rule: Rule
}

extension RuleDescriber {
    @MainActor init(model: AppModel) {
        self.init(
            payees: Dictionary((model.overview?.payees ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }),
            accounts: Dictionary((model.overview?.accounts ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }),
            categories: Dictionary((model.budget?.categories ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }),
            currency: model.currency,
            groups: Dictionary((model.budget?.groups ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }))
    }
}
