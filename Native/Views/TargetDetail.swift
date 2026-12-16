import SwiftUI

/// One target's settings, like the web editor's automation pane.
struct TargetDetail: View {
    @Binding var template: TargetTemplate
    let all: [TargetTemplate]
    let targets: CategoryTargets
    let currency: String
    let contribution: Int?
    let problem: String?
    let delete: () -> Void
    let addCap: () -> Void

    private var kind: TargetTemplate.Kind { template.kind ?? .fixed }

    var body: some View {
        ThemedForm {
            Section {
                if TargetTemplate.Kind.automations.contains(kind) {
                    Picker("Type", selection: Binding(get: { kind }, set: { template.change(to: $0) })) {
                        ForEach(TargetTemplate.Kind.automations) { option in
                            Label(option.title, systemImage: option.systemImage).tag(option)
                                .selectionDisabled(option.isSingleton && option != kind && all.contains { $0.kind == option })
                        }
                    }
                }
                fields
            } footer: {
                Text(kind.detail)
            }
            if contribution != nil || problem != nil {
                Section {
                    if let contribution {
                        LabeledContent("This month") { MoneyText(value: contribution, currency: currency) }
                    }
                    if let problem { Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(ActualTheme.negative) }
                }
            }
            if let priority = template.priority {
                Section {
                    Stepper("Priority \(priority)", value: Binding(get: { priority }, set: { template.priority = $0 }), in: 0...99)
                } footer: {
                    Text("Lower priorities are budgeted first. Cover schedule and save by date automations must share one priority.")
                }
            }
            Section("Note") {
                TextField("Note", text: $template.note, axis: .vertical)
            }
            Section {
                Button("Delete Target", systemImage: "trash", role: .destructive, action: delete)
            }
        }
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var fields: some View {
        switch kind {
        case .fixed:
            TargetAmountField(title: "Amount", value: $template.amount)
            Stepper(template.periodCount == 1 ? "Every \(template.periodUnit)" : "Every \(template.periodCount) \(template.periodUnit)s",
                    value: $template.periodCount, in: 1...366)
            Picker("Period", selection: $template.periodUnit) {
                Text("Day").tag("day"); Text("Week").tag("week"); Text("Month").tag("month"); Text("Year").tag("year")
            }
            DatePicker("Starting", selection: day("starting"), displayedComponents: .date)
        case .schedule:
            if targets.schedules.isEmpty {
                Text("No schedules found. Create one in Actual.").foregroundStyle(.secondary)
            } else {
                Picker("Schedule", selection: schedule) {
                    if !targets.schedules.contains(where: { $0.id == schedule.wrappedValue }) { Text("Choose").tag("") }
                    ForEach(targets.schedules) { Text($0.name).tag($0.id) }
                }
            }
            Picker("Savings mode", selection: flag("full")) {
                Text("Save up for the next occurrence").tag(false)
                Text("Cover each occurrence when it occurs").tag(true)
            }
            adjustment
        case .by:
            TargetAmountField(title: "Total amount", value: $template.amount)
            MonthPicker(title: "Target month", month: text("month"))
            Toggle("Allow early spending", isOn: $template.allowsEarlySpending)
            if template.allowsEarlySpending { MonthPicker(title: "Start spending in", month: text("from")) }
            Toggle("Repeats", isOn: $template.repeats)
            if template.repeats {
                let count = whole("repeat").wrappedValue, unit = template.bool("annual") ? "year" : "month"
                Stepper(count == 1 ? "Every \(unit)" : "Every \(count) \(unit)s", value: whole("repeat"), in: 1...120)
                Picker("Period", selection: flag("annual")) { Text("Months").tag(false); Text("Years").tag(true) }
            }
        case .percentage:
            let previous = template.bool("previous")
            Picker("Source", selection: text("category")) {
                let source = template.string("category") ?? ""
                let known = ["all income", "available funds"] + targets.incomeCategories.map(\.id)
                if !known.contains(source) || (previous && source == "available funds") { Text("Choose").tag(source) }
                Text("Total of all income").tag("all income")
                if !previous { Text("Available funds to budget").tag("available funds") }
                ForEach(targets.incomeCategories) { Text($0.name).tag($0.id) }
            }
            LabeledContent("Percentage") {
                HStack(spacing: 4) {
                    TextField("Percentage", value: number("percent"), format: .number)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                    Text("%")
                }
            }
            Picker("Percentage of", selection: Binding(get: { previous }, set: { value in
                template.set("previous", .bool(value))
                // Last month's available funds are not a source, as in Actual.
                if value, template.string("category") == "available funds" { template.set("category", "") }
            })) {
                Text("This month").tag(false); Text("Last month").tag(true)
            }
        case .historical:
            let isCopy = template.type == "copy"
            Picker("Mode", selection: Binding(get: { template.type }, set: { setHistoricalMode($0) })) {
                Text("Average of previous months").tag("average")
                Text("Copy a previous month").tag("copy")
            }
            let key = isCopy ? "lookBack" : "numMonths"
            let count = whole(key).wrappedValue
            Stepper(isCopy ? (count == 1 ? "1 month ago" : "\(count) months ago") : (count == 1 ? "Last month" : "Last \(count) months"),
                    value: whole(key), in: 1...120)
            if !isCopy { adjustment }
        case .limit:
            TargetAmountField(title: "Amount", value: $template.amount)
            Picker("Every", selection: Binding(get: { template.string("period") ?? "monthly" }, set: { period in
                template.set("period", .string(period))
                if period == "weekly", !template.has("start") { template.set("start", .string(BudgetDate.month(Date()) + "-01")) }
            })) {
                Text("Day").tag("daily"); Text("Week").tag("weekly"); Text("Month").tag("monthly")
            }
            if template.string("period") == "weekly" {
                Picker("Weekday", selection: weekday) {
                    ForEach(Array(Calendar.current.weekdaySymbols.enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
                }
            }
            Toggle("Retain existing funds over the cap", isOn: flag("hold"))
        case .refill:
            if !all.contains(where: { $0.kind == .limit }) {
                Label("Add a balance cap for this category to refill to.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(ActualTheme.warning)
                Button("Add Balance Cap", systemImage: "plus", action: addCap)
            } else {
                Text("Budgets enough to bring the balance back up to the balance cap.").foregroundStyle(.secondary)
            }
        case .remainder:
            Stepper("Weight \(whole("weight").wrappedValue)", value: whole("weight"), in: 1...100)
        case .goal:
            TargetAmountField(title: "Target amount", value: $template.amount)
        }
    }

    /// Schedule and average targets may be increased or decreased, by a percentage or an amount.
    @ViewBuilder private var adjustment: some View {
        Picker("Adjustment", selection: $template.adjustmentKind) {
            Text("None").tag(TargetTemplate.Adjustment.none)
            Text("Percentage").tag(TargetTemplate.Adjustment.percent)
            Text("Amount").tag(TargetTemplate.Adjustment.fixed)
        }
        if template.adjustmentKind != .none {
            let value = template.double("adjustment") ?? 0
            Picker("Direction", selection: Binding(get: { value >= 0 }, set: { increase in
                setAdjustment(increase ? abs(value) : -abs(value))
            })) {
                Text("Increase").tag(true); Text("Decrease").tag(false)
            }
            if template.adjustmentKind == .percent {
                LabeledContent("By") {
                    HStack(spacing: 4) {
                        TextField("Percentage", value: Binding(get: { abs(value) }, set: { setAdjustment(value < 0 ? -abs($0) : abs($0)) }), format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                        Text("%")
                    }
                }
            } else {
                TargetAmountField(title: "By", value: Binding(get: { abs(Int(value)) }, set: { setAdjustment(Double(value < 0 ? -$0 : $0)) }))
            }
        }
    }

    private func setAdjustment(_ value: Double) {
        template.set("adjustment", template.adjustmentKind == .fixed ? .number(Int(value)) : Self.json(value))
    }

    private func setHistoricalMode(_ type: String) {
        guard type != template.type else { return }
        let count = template.int(type == "copy" ? "numMonths" : "lookBack") ?? (type == "copy" ? 1 : 3)
        template.set("type", .string(type))
        template.set(type == "copy" ? "numMonths" : "lookBack", nil)
        template.set(type == "copy" ? "lookBack" : "numMonths", .number(count))
        if type == "copy" { template.adjustmentKind = .none }
    }


    private var schedule: Binding<String> {
        Binding(
            get: {
                if let id = template.string("scheduleId") { return id }
                return targets.schedules.first { $0.name == template.string("name") }?.id ?? ""
            },
            set: { id in
                guard let schedule = targets.schedules.first(where: { $0.id == id }) else { return }
                template.set("scheduleId", .string(schedule.id))
                template.set("name", .string(schedule.name))
            })
    }

    /// The weekly cap's weekday, which moves its start within the same week, as in Actual.
    private var weekday: Binding<Int> {
        let calendar = Calendar(identifier: .gregorian)
        let start = BudgetDate.date(template.string("start") ?? "") ?? Date()
        let current = calendar.component(.weekday, from: start) - 1
        return Binding(get: { current }, set: { value in
            if let moved = calendar.date(byAdding: .day, value: value - current, to: start) {
                template.set("start", .string(BudgetDate.day(moved)))
            }
        })
    }

    private func text(_ key: String) -> Binding<String> {
        Binding(get: { template.string(key) ?? "" }, set: { template.set(key, .string($0)) })
    }
    private func flag(_ key: String) -> Binding<Bool> {
        Binding(get: { template.bool(key) }, set: { template.set(key, .bool($0)) })
    }
    private func whole(_ key: String) -> Binding<Int> {
        Binding(get: { template.int(key) ?? 1 }, set: { template.set(key, .number($0)) })
    }
    private func number(_ key: String) -> Binding<Double> {
        Binding(get: { template.double(key) ?? 0 }, set: { template.set(key, Self.json($0)) })
    }
    private func day(_ key: String) -> Binding<Date> {
        Binding(get: { BudgetDate.date(template.string(key) ?? "") ?? Date() }, set: { template.set(key, .string(BudgetDate.day($0))) })
    }
    private static func json(_ value: Double) -> JSONValue {
        if value.rounded() == value, abs(value) < 1e15 { return .number(Int(value)) }
        return .double(value)
    }
}

/// A non-negative amount entered with the calculator keypad, kept as integer minor units.
/// The amount updates whenever the entry is a complete amount or calculation.
private struct TargetAmountField: View {
    let title: String
    @Binding var value: Int
    @State private var text = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(title)
            AmountField(label: title, text: $text)
        }
        .onAppear { text = Money.editable(value) }
        .onChange(of: text) { _, entry in
            if let amount = Money.parse(entry), amount >= 0 { value = amount }
        }
        // Another change, such as a new kind of target, replaces the entry.
        .onChange(of: value) { _, amount in
            if Money.parse(text) != amount { text = Money.editable(amount) }
        }
    }
}

/// Chooses a `yyyy-MM` month, from two years back to ten years ahead.
private struct MonthPicker: View {
    let title: String
    @Binding var month: String

    var body: some View {
        Picker(title, selection: $month) {
            if !options.contains(month) { Text("Choose").tag(month) }
            ForEach(options, id: \.self) { Text(TargetTemplate.monthLabel($0)).tag($0) }
        }
    }

    private var options: [String] {
        let now = BudgetDate.month(Date())
        var months = (-24...120).map { TargetTemplate.month(now, adding: $0) }
        if BudgetDate.date(month + "-01") != nil, !months.contains(month) { months.append(month); months.sort() }
        return months
    }
}
