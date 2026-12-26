import SwiftUI

struct BudgetEditor: View {
    let category: BudgetCategory
    let month: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var amount = ""
    @State private var validation: String?
    @State private var path = NavigationPath()
    @State private var detent = PresentationDetent.medium
    @State private var didAppear = false
    /// The 12-month average once loaded; nil inside when it could not be read.
    @State private var average: Int??

    /// Applies a budget menu action and closes, as Actual's category menu does.
    private func run(_ action: BudgetAction) {
        Task { if await model.budgetAction(action, month: month) { dismiss() } }
    }

    /// The category as last loaded, so saved targets show here.
    private var current: BudgetCategory { model.budget?.categories.first { $0.id == category.id } ?? category }

    var body: some View {
        NavigationStack(path: $path) {
            ThemedForm {
                Section {
                    AmountField(label: "Budgeted amount", text: $amount, placeholder: "Budgeted amount", focusesOnAppear: !model.writesBlocked)
                        .disabled(model.writesBlocked)
                } header: { Text("Budgeted for \(month)") } footer: { Text("Set the total amount you want to budget for this category.") }
                Section {
                    NavigationLink(value: BudgetRoute.transactions(.category(id: category.id, month: month), title: current.name)) {
                        LabeledContent(current.isIncome ? "Received" : "Spent") {
                            MoneyText(value: current.spent, currency: model.currency)
                        }
                    }
                    .accessibilityHint("Show transactions this month")
                    .accessibilityIdentifier("category-transactions")
                    LabeledContent("Available") { MoneyText(value: current.balance, currency: model.currency) }
                    LabeledContent(category.isIncome ? "12-month average received" : "12-month average spent") {
                        switch average {
                        case .some(.some(let amount)): MoneyText(value: amount, currency: model.currency)
                        case .some(.none): Text("—").foregroundStyle(.secondary)
                        case .none: ProgressView()
                        }
                    }
                    .accessibilityIdentifier("category-average")
                    .task {
                        // Runs again when returning from transactions, whose edits can change it.
                        let loaded = try? await model.categoryAverage(categoryID: category.id, month: month)
                        if !Task.isCancelled { average = .some(loaded) }
                    }
                } footer: {
                    Text("The monthly average over up to 12 months before this one, from when the category was first used.")
                }
                Section {
                    if let goal = current.goal {
                        LabeledContent(current.longGoal ? "Long-term goal" : "Target this month") {
                            MoneyText(value: goal, currency: model.currency)
                        }
                        let status = TargetStatus(current)
                        LabeledContent("Status") {
                            Text(status.label(currency: model.currency)).foregroundStyle(status.labelColor)
                        }
                    }
                    NavigationLink(value: TargetsRoute()) {
                        Label(current.hasTargets ? "Edit Targets" : "Add Targets", systemImage: "target")
                    }
                    if current.hasTargets {
                        Button("Apply Target", systemImage: "wand.and.stars") {
                            Task { if await model.applyTargets(month: month, categoryID: category.id) { dismiss() } }
                        }.disabled(model.isBusy || model.writesBlocked)
                    }
                } header: {
                    Text("Targets")
                } footer: {
                    if current.hasTargets { Text("Applying replaces the budgeted amount with what the targets ask for this month.") }
                }
                .disabled(model.writesBlocked)
                Section("Budget actions") {
                    Button("Copy Last Month’s Budget", systemImage: "doc.on.doc") {
                        run(.copyLastMonthFor(category: category.id))
                    }
                    Menu {
                        ForEach([3, 6, 12], id: \.self) { months in
                            Button(months == 12 ? "Yearly Average" : "\(months)-Month Average") {
                                run(.setAverageFor(category: category.id, months: months))
                            }
                        }
                    } label: { Label("Set to Average", systemImage: "chart.line.flattrend.xyaxis") }
                }.disabled(model.isBusy || model.writesBlocked)
                Section {
                    // As in Actual's balance menu, a positive balance can move, and overspending can be covered.
                    if model.budget?.budgetType == .envelope {
                        if current.balance > 0 {
                            NavigationLink(value: BudgetRoute.move(.transfer(from: category.id))) {
                                Label("Transfer to Another Category", systemImage: "arrow.right.circle")
                            }
                        }
                        if current.balance < 0 {
                            NavigationLink(value: BudgetRoute.move(.cover(category: category.id))) {
                                Label("Cover Overspending", systemImage: "arrow.uturn.left.circle")
                            }
                        }
                    }
                    Toggle("Rollover Overspending", isOn: Binding(
                        get: { current.carryover },
                        set: { enabled in
                            Task { await model.budgetAction(.rollover(category: category.id, enabled: enabled), month: month) }
                        }))
                } header: { Text("Balance") } footer: {
                    Text("With rollover, overspending carries into next month’s balance instead of reducing To Budget. It applies from this month onward.")
                }.disabled(model.isBusy || model.writesBlocked)
                Section {
                    NavigationLink(value: ManageCategoryRoute()) {
                        Label("Edit Category", systemImage: "pencil")
                    }
                } footer: { Text("Rename, add notes, hide, reorder, move to another group, or delete.") }
                .disabled(model.writesBlocked)
                if let validation { Section { Text(validation).foregroundStyle(ActualTheme.negative) } }
                if let error = model.errorMessage { Section { ErrorNotice(message: error) } }
            }
            .navigationTitle(category.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(model.isBusy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let cents = Money.parse(amount) else { validation = "Enter an amount or calculation, with no more than two decimal places."; return }
                        validation = nil
                        Task {
                            if await model.perform(.budget, arguments: ["month": .string(month), "categoryId": .string(category.id), "amount": .number(cents)]) { dismiss() }
                        }
                    }.disabled(model.isBusy || model.writesBlocked).bold()
                }
            }
            .navigationDestination(for: TargetsRoute.self) { _ in
                TargetsEditor(category: current, month: month, path: $path)
            }
            .navigationDestination(for: BudgetRoute.self) { route in
                BudgetRouteView(route: route, month: month) { dismiss() }
            }
            .navigationDestination(for: ManageCategoryRoute.self) { _ in
                CategoryManageForm(categoryID: category.id) { dismiss() }
            }
            .onAppear {
                // Also runs when returning from targets; keep what was typed.
                guard !didAppear else { return }
                didAppear = true
                amount = Money.editable(category.budgeted)
            }
            .interactiveDismissDisabled(model.isBusy || !path.isEmpty)
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .onChange(of: path.isEmpty) { _, isEmpty in if !isEmpty { detent = .large } }
    }
}
