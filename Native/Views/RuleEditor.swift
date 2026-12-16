import SwiftUI

/// Creates or edits a rule, as Actual's rule editor does.
struct RuleEditor: View {
    @State var rule: Rule
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var matches: [RuleMatch]?
    @State private var confirmsDelete = false

    private var editable: Bool { rule.isEditable }
    private var describer: RuleDescriber { RuleDescriber(model: model) }

    var body: some View {
        let describer = describer
        NavigationStack {
            ThemedForm {
                if !editable {
                    Section {
                        Label(rule.isSchedule ? "From a schedule" : "View only", systemImage: "lock")
                        Text(rule.isSchedule
                             ? "Edit this rule by editing its schedule."
                             : "This rule uses settings this app doesn’t edit yet, such as templates or formulas. Edit it in the Actual web or desktop app.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Picker("Runs", selection: Binding(get: { rule.stage ?? "" }, set: { rule.stage = $0.isEmpty ? nil : $0 })) {
                        Text("First").tag("pre")
                        Text("Normally").tag("")
                        Text("Last").tag("post")
                    }.pickerStyle(.segmented)
                } header: { Text("Stage") } footer: {
                    Text("Rules run in stages: first, then normally, then last.")
                }.disabled(!editable)
                Section {
                    if rule.conditions.count > 1 {
                        Picker("Match", selection: $rule.conditionsOp) {
                            Text("All conditions").tag("and")
                            Text("Any condition").tag("or")
                        }
                    }
                    ForEach($rule.conditions) { $item in
                        NavigationLink { ConditionEditor(item: $item) } label: {
                            Text(describer.condition(item)).foregroundStyle(Color.primary)
                        }
                    }
                    .onDelete { rule.conditions.remove(atOffsets: $0) }
                    if editable {
                        Button("Add Condition", systemImage: "plus") { rule.conditions.append(.condition(field: "payee")) }
                    }
                } header: { Text("If") } footer: {
                    if rule.conditions.isEmpty { Text("Without conditions, the rule applies to every transaction.") }
                }.disabled(!editable)
                actions(split: 0, describer: describer)
                if rule.splitCount > 0 {
                    ForEach(1...rule.splitCount, id: \.self) { split in actions(split: split, describer: describer) }
                }
                if editable && !rule.isSchedule {
                    Section {
                        Button(rule.splitCount > 0 ? "Add Another Split" : "Split into Multiple Transactions",
                               systemImage: "arrow.triangle.branch") { rule.addSplit() }
                    } footer: {
                        Text(rule.splitCount > 0
                             ? "Fixed amounts are taken first, then percentages of what remains; equal portions share the rest."
                             : "A split rule divides each matching transaction into parts, each with its own category, payee, or notes.")
                    }
                }
                Section {
                    NavigationLink {
                        RuleMatchesView(rule: rule, matches: matches ?? [], editable: editable) { matches = $0 }
                    } label: {
                        LabeledContent("Matching Transactions", value: matches.map { "\($0.count)" } ?? "…")
                    }.disabled(matches == nil)
                } footer: {
                    Text("Rules run on new and imported transactions. You can also apply this rule’s actions to transactions that match now.")
                }
                if let error = model.errorMessage { Section { ErrorNotice(message: error) } }
                if !rule.id.isEmpty && !rule.isSchedule {
                    Section { Button("Delete Rule", role: .destructive) { confirmsDelete = true } }
                }
            }
            .disabled(model.isBusy)
            .deleteDisabled(!editable)
            .navigationTitle(rule.id.isEmpty ? "New Rule" : "Rule").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(editable ? "Cancel" : "Done") { dismiss() } }
                if editable {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            Task { if await model.perform(.saveRule, arguments: rule.json) { dismiss() } }
                        }.bold()
                    }
                }
            }
            .task(id: rule.conditions.map(\.raw).description + rule.conditionsOp + "\(rule.splitCount > 0)") {
                // Wait for typing to pause: each count queries every transaction.
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                matches = try? await model.ruleMatches(rule)
            }
            .confirmationDialog("Delete this rule?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete Rule", role: .destructive) {
                    Task { if await model.perform(.deleteRule, arguments: ["id": .string(rule.id)]) { dismiss() } }
                }
            }
        }
        .environment(\.ruleEditable, editable)
    }

    /// The actions before splitting, or one split's share and actions, as Actual's editor groups them.
    @ViewBuilder private func actions(split: Int, describer: RuleDescriber) -> some View {
        let indices = rule.actionIndices(split: split)
        Section {
            ForEach(indices.map { rule.actions[$0].id }, id: \.self) { id in
                if let index = rule.actions.firstIndex(where: { $0.id == id }) {
                    let item = rule.actions[index]
                    NavigationLink {
                        if item.op == "set-split-amount" { SplitAmountEditor(item: $rule.actions[index]) }
                        else { ActionEditor(item: $rule.actions[index]) }
                    } label: {
                        Text(describer.action(item)).foregroundStyle(Color.primary)
                    }
                    // A split's share is removed with the split.
                    .deleteDisabled(item.op == "set-split-amount")
                }
            }
            .onDelete { offsets in
                let ids = Set(offsets.map { rule.actions[indices[$0]].id })
                rule.actions.removeAll { ids.contains($0.id) }
            }
            if editable { Button("Add Action", systemImage: "plus") { rule.addAction(split: split) } }
            if editable && split > 0 {
                Button("Remove Split", systemImage: "minus.circle", role: .destructive) { rule.removeSplit(split) }
            }
        } header: {
            Text(split == 0 ? (rule.splitCount > 0 ? "Then, before splitting" : "Then") : "Split \(split)")
        }.disabled(!editable)
    }
}

/// The transactions a rule matches now, to choose which its actions apply to, as Actual's editor lists them.
private struct RuleMatchesView: View {
    let rule: Rule
    let matches: [RuleMatch]
    let editable: Bool
    var reloaded: ([RuleMatch]) -> Void
    @Environment(AppModel.self) private var model
    @State private var selection: Set<String> = []
    @State private var confirmsApply = false
    @State private var applied: String?

    var body: some View {
        let names = RuleDescriber(model: model)
        List(selection: $selection) {
            Group {
                if let applied { Section { Label(applied, systemImage: "checkmark.circle").foregroundStyle(.secondary) } }
                if let error = model.errorMessage { Section { ErrorNotice(message: error) } }
                Section {
                    ForEach(matches) { match in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(match.payeeId.flatMap { names.payees[$0] } ?? "No payee")
                                Text([BudgetDate.display(match.date), names.accounts[match.accountId],
                                      match.categoryId.flatMap { names.categories[$0] }]
                                    .compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                                if !match.notes.isEmpty {
                                    Text(match.notes).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer()
                            Text(Money.formatted(match.amount, currency: model.currency)).monospacedDigit()
                                .foregroundStyle(match.amount > 0 ? ActualTheme.positive : Color.primary)
                        }.tag(match.id)
                    }
                } footer: {
                    if editable && !matches.isEmpty {
                        Text("Choose transactions to apply this rule’s actions to, as they are in the editor now.")
                    }
                }
            }.themedRows()
        }
        .listStyle(.insetGrouped)
        .themedPage()
        .environment(\.editMode, .constant(editable ? .active : .inactive))
        .overlay {
            if matches.isEmpty { ContentUnavailableView("No matching transactions", systemImage: "line.3.horizontal.decrease") }
        }
        .navigationTitle("Matching Transactions").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if editable && !matches.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selection.count == matches.count ? "Select None" : "Select All") {
                        selection = selection.count == matches.count ? [] : Set(matches.map(\.id))
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button(selection.isEmpty ? "Apply Actions" : "Apply to \(selection.count)", systemImage: "wand.and.stars") {
                        confirmsApply = true
                    }.disabled(selection.isEmpty || model.isBusy)
                }
            }
        }
        .confirmationDialog(selection.count == 1 ? "Apply this rule to 1 transaction?" : "Apply this rule to \(selection.count) transactions?",
                            isPresented: $confirmsApply, titleVisibility: .visible) {
            Button("Apply") { Task { await apply() } }
        } message: { Text("The rule’s actions change these transactions now.") }
    }

    private func apply() async {
        var arguments = rule.json
        arguments["ids"] = .array(selection.map { .string($0) })
        let count = selection.count
        guard await model.perform(.applyRule, arguments: arguments) else { return }
        applied = count == 1 ? "Applied to 1 transaction." : "Applied to \(count) transactions."
        selection = []
        // Applied actions can change which transactions match.
        if let fresh = try? await model.ruleMatches(rule) { reloaded(fresh) }
    }
}
