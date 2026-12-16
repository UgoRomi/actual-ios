import SwiftUI

private struct RuleEditableKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var ruleEditable: Bool {
        get { self[RuleEditableKey.self] }
        set { self[RuleEditableKey.self] = newValue }
    }
}

/// A condition's field, how it matches, and its value. Rules and report filters share it.
struct ConditionEditor: View {
    @Binding var item: RuleItem
    /// The fields offered: a rule's, or a report filter's.
    var fields = RuleItem.conditionFields
    var title = "Condition"
    @Environment(\.ruleEditable) private var editable

    private var direction: String {
        if item.options["inflow"] == .bool(true) { return "inflow" }
        if item.options["outflow"] == .bool(true) { return "outflow" }
        return ""
    }

    var body: some View {
        ThemedForm {
            Section {
                Picker("Field", selection: Binding(get: { item.field }, set: { item = item.changing(field: $0) })) {
                    ForEach(fields, id: \.self) { Text(RuleDescriber.fieldName($0).capitalized).tag($0) }
                }
                if item.field == "amount" {
                    Picker("Direction", selection: Binding(get: { direction }, set: { value in
                        item.raw["options"] = value.isEmpty ? nil : .object([value: .bool(true)])
                    })) {
                        Text("Any").tag("")
                        Text("Inflow").tag("inflow")
                        Text("Outflow").tag("outflow")
                    }
                }
                Picker("Match", selection: Binding(get: { item.op }, set: { item = item.changing(op: $0) })) {
                    ForEach(RuleItem.ops(for: item.field), id: \.self) { Text(RuleDescriber.opNames[$0] ?? $0).tag($0) }
                }
            }
            if item.valueKind != .empty {
                Section("Value") { RuleValueEditor(item: $item, signed: direction.isEmpty) }
            }
        }
        .disabled(!editable)
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}

/// An action: set a field, add to notes, or delete the transaction. In a split, it applies to that part.
struct ActionEditor: View {
    @Binding var item: RuleItem
    @Environment(\.ruleEditable) private var editable

    var body: some View {
        ThemedForm {
            Section {
                Picker("Action", selection: Binding(get: { item.op }, set: { item = item.withActionOp($0) })) {
                    Text("Set a field").tag("set")
                    Text("Add to start of notes").tag("prepend-notes")
                    Text("Add to end of notes").tag("append-notes")
                    Text("Delete transaction").tag("delete-transaction")
                }
                if item.op == "set" {
                    Picker("Field", selection: Binding(get: { item.field }, set: { item = item.changing(field: $0) })) {
                        ForEach(RuleItem.actionFields(split: item.splitIndex, current: item.field), id: \.self) {
                            Text(RuleDescriber.fieldName($0).capitalized).tag($0)
                        }
                    }
                }
            }
            if item.op != "delete-transaction" {
                Section("Value") { RuleValueEditor(item: $item, signed: true) }
            }
        }
        .disabled(!editable)
        .navigationTitle("Action").navigationBarTitleDisplayMode(.inline)
    }
}

/// A split's share of the transaction's amount, by Actual's allocation methods.
struct SplitAmountEditor: View {
    @Binding var item: RuleItem
    @Environment(\.ruleEditable) private var editable
    @State private var percent = ""

    var body: some View {
        ThemedForm {
            Section {
                Picker("Allocate", selection: Binding(get: { item.splitMethod }, set: { item = item.withSplitMethod($0) })) {
                    Text("A fixed amount").tag("fixed-amount")
                    Text("A percent of the remainder").tag("fixed-percent")
                    Text("An equal portion of the remainder").tag("remainder")
                }.pickerStyle(.inline).labelsHidden()
            } header: { Text("Allocate") } footer: {
                Text("Fixed amounts are taken first, then percentages of what remains. Equal portions share the rest, and the last takes any rounding.")
            }
            if item.splitMethod == "fixed-amount" {
                Section("Amount") {
                    AmountValueField(label: "Amount", value: Binding(
                        get: { if case .number(let value) = item.value { value } else { 0 } },
                        set: { item.raw["value"] = .number($0) }), signed: true)
                }
            } else if item.splitMethod == "fixed-percent" {
                Section("Percent") {
                    HStack {
                        TextField("Percent", text: $percent).keyboardType(.decimalPad)
                        Text("%").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .disabled(!editable)
        .navigationTitle("Split Amount").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            percent = switch item.value {
            case .number(let value): String(value)
            case .double(let value): value.formatted(.number.grouping(.never))
            default: ""
            }
        }
        .onChange(of: percent) {
            guard item.splitMethod == "fixed-percent",
                  let value = Double(percent.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: "."))
            else { return }
            item.raw["value"] = value == value.rounded() ? .number(Int(value)) : .double(value)
        }
    }
}

/// A condition's or action's value, edited by its field's type.
private struct RuleValueEditor: View {
    @Binding var item: RuleItem
    /// Amounts without a direction are signed: payments are negative.
    var signed: Bool
    @Environment(AppModel.self) private var model

    private var options: [(id: String, name: String)] {
        switch item.field {
        case "payee": (model.overview?.payees ?? []).map { ($0.id, $0.name) }
        case "account": (model.overview?.accounts ?? []).map { ($0.id, $0.name) }
        case "category": (model.budget?.categories ?? []).map { ($0.id, $0.name) }
        case "category_group": (model.budget?.groups ?? []).map { ($0.id, $0.name) }
        default: []
        }
    }

    var body: some View {
        let type = RuleItem.type(of: item.field)
        let textMatch = RuleItem.matchesText(item.op)
        if item.valueKind == .multiple {
            if type == "id" {
                NavigationLink {
                    IDMultiPicker(options: options, selection: Binding(
                        get: { if case .array(let values) = item.value { values.compactMap { if case .string(let id) = $0 { id } else { nil } } } else { [] } },
                        set: { item.raw["value"] = .array($0.map { .string($0) }) }))
                } label: {
                    LabeledContent("Values", value: RuleDescriber(model: model).value(item.value, field: item.field))
                }
            } else {
                TextField("One value per line", text: Binding(
                    get: { if case .array(let values) = item.value { values.compactMap { if case .string(let text) = $0 { text } else { nil } }.joined(separator: "\n") } else { "" } },
                    set: { item.raw["value"] = .array($0.split(separator: "\n").map { .string(String($0)) }) }),
                          axis: .vertical).lineLimit(3...8)
            }
        } else if type == "id" && !textMatch {
            NavigationLink {
                IDPicker(title: RuleDescriber.fieldName(item.field).capitalized, options: options, selection: stringValue)
            } label: {
                LabeledContent(RuleDescriber.fieldName(item.field).capitalized,
                               value: options.first { $0.id == stringValue.wrappedValue }?.name ?? "Choose")
            }
        } else if type == "number" {
            if item.valueKind == .range {
                AmountValueField(label: "From", value: rangeValue("num1"), signed: signed)
                AmountValueField(label: "To", value: rangeValue("num2"), signed: signed)
            } else {
                AmountValueField(label: "Amount", value: numberValue, signed: signed)
            }
        } else if type == "date" {
            DatePicker("Date", selection: Binding(
                get: { BudgetDate.date(stringValue.wrappedValue) ?? Date() },
                set: { stringValue.wrappedValue = BudgetDate.day($0) }), displayedComponents: .date)
        } else if type == "boolean" {
            Toggle(RuleDescriber.fieldName(item.field).capitalized, isOn: Binding(
                get: { item.value == .bool(true) }, set: { item.raw["value"] = .bool($0) }))
        } else {
            TextField(textMatch && item.op == "matches" ? "Regular expression" : "Text", text: stringValue, axis: .vertical)
        }
    }

    private var stringValue: Binding<String> {
        Binding(get: { if case .string(let text) = item.value { text } else { "" } },
                set: { item.raw["value"] = .string($0) })
    }
    private var numberValue: Binding<Int> {
        Binding(get: { if case .number(let value) = item.value { value } else { 0 } },
                set: { item.raw["value"] = .number($0) })
    }
    private func rangeValue(_ key: String) -> Binding<Int> {
        Binding(get: {
            if case .object(let range) = item.value, case .number(let value) = range[key] { value } else { 0 }
        }, set: { value in
            var range: [String: JSONValue] = [:]
            if case .object(let current) = item.value { range = current }
            range[key] = .number(value)
            item.raw["value"] = .object(range)
        })
    }
}

/// An amount in minor units, entered with the calculator keypad.
private struct AmountValueField: View {
    let label: String
    @Binding var value: Int
    var signed: Bool
    @State private var text = ""
    @State private var isOutflow = true
    @State private var loaded = false

    var body: some View {
        Group {
            if signed {
                Picker("Type", selection: $isOutflow) {
                    Text("Payment").tag(true)
                    Text("Deposit").tag(false)
                }.pickerStyle(.segmented)
            }
            AmountField(label: label, text: $text)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            isOutflow = value <= 0
            text = Money.editable(abs(value))
        }
        .onChange(of: text) { update() }
        .onChange(of: isOutflow) { update() }
    }

    private func update() {
        guard let cents = Money.parse(text) else { return }
        value = signed && isOutflow ? -abs(cents) : abs(cents)
    }
}

private struct IDPicker: View {
    let title: String
    let options: [(id: String, name: String)]
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        List(options.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }, id: \.id) { option in
            Button { selection = option.id; dismiss() } label: {
                CheckRow(title: option.name, selected: selection == option.id)
            }.themedRows()
        }
        .themedPage()
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
    }
}

private struct IDMultiPicker: View {
    let options: [(id: String, name: String)]
    @Binding var selection: [String]
    @State private var search = ""

    var body: some View {
        List(options.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }, id: \.id) { option in
            Button {
                if let index = selection.firstIndex(of: option.id) { selection.remove(at: index) }
                else { selection.append(option.id) }
            } label: {
                CheckRow(title: option.name, selected: selection.contains(option.id))
            }.themedRows()
        }
        .themedPage()
        .navigationTitle("Values").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
    }
}
