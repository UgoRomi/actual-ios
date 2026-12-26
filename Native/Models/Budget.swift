import Foundation

/// Envelope budgets lead with money left to budget; tracking budgets with savings, as in Actual's mobile web app.
struct BudgetHeadline: Sendable {
    /// Money waiting for a job, every unit assigned, or more assigned than there is.
    enum State: Sendable { case surplus, balanced, deficit }

    let title: String
    let widgetTitle: String
    let spokenLabel: String
    let systemImage: String
    let amount: Int
    let state: State
    /// What tapping the card offers, when an envelope budget has money left.
    let hint: String?

    init(_ budget: BudgetMonth) {
        amount = switch budget.budgetType {
        case .envelope: budget.toBudget ?? 0
        case .tracking: budget.saved ?? 0
        }
        state = amount > 0 ? .surplus : amount < 0 ? .deficit : .balanced
        switch budget.budgetType {
        case .envelope:
            widgetTitle = state == .deficit ? "Overbudgeted" : "To Budget"
            spokenLabel = state == .deficit ? "You have budgeted more than you have, by" : "Left to budget:"
            switch state {
            case .surplus:
                (title, systemImage, hint) = ("Available to budget", "tray.and.arrow.down.fill", "Assign it to categories")
            case .balanced:
                (title, systemImage, hint) = budget.overspent.isEmpty
                    ? ("Fully budgeted", "checkmark.circle.fill", nil)
                    : ("All funds assigned", "tray.fill", nil)
            case .deficit:
                // The overbudgeted banner below already offers to cover it.
                (title, systemImage, hint) = ("Over budget", "exclamationmark.triangle.fill", nil)
            }
        case .tracking:
            hint = nil
            systemImage = amount < 0 ? "exclamationmark.triangle.fill" : "banknote"
            let savings = budget.savedIsProjected ? "Projected savings" : "Saved"
            widgetTitle = savings
            spokenLabel = savings + ":"
            title = !budget.savedIsProjected && state == .deficit ? "Overspent" : savings
        }
    }

    /// Signed when not zero, so the state also reads without color.
    func amountText(currency: String) -> String {
        let formatted = Money.formatted(amount, currency: currency)
        return amount > 0 ? "+" + formatted : formatted
    }
}

/// One month of the budget.
struct BudgetMonth: Decodable, Sendable {
    let month: String
    let budgetType: BudgetType
    /// Envelope budgets only.
    let toBudget: Int?
    /// Tracking budgets only: projected savings for current and future months, otherwise actual savings.
    let saved: Int?
    let savedIsProjected: Bool
    let totalBudgeted: Int
    let totalSpent: Int
    /// Envelope budgets only: how To Budget adds up.
    let envelope: EnvelopeSummary?
    /// The month's notes, where Actual records money moved between categories.
    var notes: String? = nil
    /// Every group, including hidden groups and categories.
    let groups: [CategoryGroup]

    var headline: BudgetHeadline { BudgetHeadline(self) }

    /// Groups and categories that are not hidden, as Actual lists them by default.
    var visibleGroups: [CategoryGroup] { groups(showingHidden: false) }

    func groups(showingHidden: Bool) -> [CategoryGroup] {
        guard !showingHidden else { return groups }
        return groups.filter { !$0.hidden }.map { group in
            var visible = group
            visible.categories = group.categories.filter { !$0.hidden }
            return visible
        }
    }

    var categories: [BudgetCategory] { groups.flatMap(\.categories) }
    var expenseCategories: [BudgetCategory] { categories.filter { !$0.isIncome } }
    var overspent: [BudgetCategory] { expenseCategories.filter { $0.balance < 0 } }

    /// Expense groups with the categories the filter shows, leaving out groups with none.
    /// Hidden groups and categories show only on request, as in Actual.
    func expenseGroups(_ filter: BudgetFilter, showingHidden: Bool = false) -> [CategoryGroup] {
        groups(showingHidden: showingHidden).compactMap { group in
            let categories = group.categories.filter { !$0.isIncome && filter.includes($0) }
            // Without a filter, an empty expense group still shows, so categories can be added to it.
            guard !categories.isEmpty || (filter == .all && !group.isIncome) else { return nil }
            var filtered = group
            filtered.categories = categories
            return filtered
        }
    }

    func count(_ filter: BudgetFilter, showingHidden: Bool = false) -> Int {
        groups(showingHidden: showingHidden).flatMap(\.categories).count { !$0.isIncome && filter.includes($0) }
    }
}

/// The Budget screen's quick filters for expense categories.
enum BudgetFilter: CaseIterable, Identifiable, Sendable {
    case all
    /// A negative balance, which the category's row shows in red.
    case overspent
    /// Budgeted less than the targets ask for. Long-term goals are left out, since
    /// they are saved toward over many months.
    case underfunded

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "All"
        case .overspent: "Overspent"
        case .underfunded: "Underfunded"
        }
    }

    func includes(_ category: BudgetCategory) -> Bool {
        switch self {
        case .all: true
        case .overspent: category.balance < 0
        case .underfunded: !category.longGoal && (category.goalDifference ?? 0) < 0
        }
    }
}

/// Actual's envelope budget summary. To Budget is available funds, less last
/// month's overspending, what is budgeted, and what is held for next month.
struct EnvelopeSummary: Decodable, Sendable, Equatable {
    let income: Int
    let fromLastMonth: Int
    let availableFunds: Int
    /// Zero or negative.
    let lastMonthOverspent: Int
    /// Negative: budgeted amounts reduce To Budget.
    let budgeted: Int
    /// Held for next month, by hand or automatically.
    let forNextMonth: Int
    let manualHold: Int
    /// Income that rolls over automatically, as Actual's income carryover does.
    let autoHold: Int
}

enum BudgetType: String, Decodable, Sendable { case envelope, tracking }

/// Where money moves from or to: a category, or the envelope budget's To Budget.
enum BudgetSource: Hashable, Sendable {
    case toBudget
    case category(String)
    var id: String { if case .category(let id) = self { id } else { "to-budget" } }
}

/// Actual's budget menu actions, as desktop-client's useBudgetActions names them.
enum BudgetAction: Sendable, Equatable {
    case copyLastMonth, setZero
    /// Every category's budget set to its average over 3, 6, or 12 months.
    case setAverage(months: Int)
    case copyLastMonthFor(category: String)
    case setAverageFor(category: String, months: Int)
    /// Overspending rolls over into next month instead of reducing To Budget.
    case rollover(category: String, enabled: Bool)
    /// Moves part of a category's balance to another category or To Budget.
    case transfer(from: String, to: BudgetSource, amount: Int)
    /// Covers a category's overspending from another category or To Budget.
    case coverOverspending(category: String, from: BudgetSource, amount: Int)
    /// Budgets money left in To Budget to a category.
    case transferAvailable(to: String, amount: Int)
    /// Takes money from a category's balance to cover a negative To Budget.
    case coverOverbudgeted(from: String, amount: Int)
    case hold(amount: Int)
    case resetHold
    /// Stops income from rolling over automatically into next month.
    case disableAutoHold

    var name: String {
        switch self {
        case .copyLastMonth: "copy-last"
        case .setZero: "set-zero"
        case .setAverage(let months): "set-\(months)-avg"
        case .copyLastMonthFor: "copy-single-last"
        case .setAverageFor: "set-single-avg"
        case .rollover: "carryover"
        case .transfer: "transfer-category"
        case .coverOverspending: "cover-overspending"
        case .transferAvailable: "transfer-available"
        case .coverOverbudgeted: "cover-overbudgeted"
        case .hold: "hold"
        case .resetHold: "reset-hold"
        case .disableAutoHold: "disable-auto-hold"
        }
    }

    var arguments: [String: JSONValue] {
        switch self {
        case .copyLastMonth, .setZero, .setAverage, .resetHold, .disableAutoHold: [:]
        case .copyLastMonthFor(let category): ["category": .string(category)]
        case .setAverageFor(let category, let months): ["category": .string(category), "months": .number(months)]
        case .rollover(let category, let enabled): ["category": .string(category), "flag": .bool(enabled)]
        case .transfer(let from, let to, let amount):
            ["from": .string(from), "to": .string(to.id), "amount": .number(amount)]
        case .coverOverspending(let category, let from, let amount):
            ["to": .string(category), "from": .string(from.id), "amount": .number(amount)]
        case .transferAvailable(let to, let amount): ["category": .string(to), "amount": .number(amount)]
        case .coverOverbudgeted(let from, let amount): ["category": .string(from), "amount": .number(amount)]
        case .hold(let amount): ["amount": .number(amount)]
        }
    }
}

struct CategoryGroup: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    var categories: [BudgetCategory]
    var hidden = false
    var isIncome = false
    var notes: String? = nil
    /// Actual's group totals, which include the group's hidden categories.
    var budgeted = 0
    var spent = 0
    var balance = 0
}

struct BudgetCategory: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    var hidden = false
    var notes: String? = nil
    let budgeted: Int
    let spent: Int
    let balance: Int
    let isIncome: Bool
    /// Targets set in Actual's budget automations editor or in the category's notes.
    let hasTargets: Bool
    /// The amount the category's targets ask for, set when targets are applied to the month.
    let goal: Int?
    /// A long-term goal, which Actual compares with the balance instead of the budgeted amount.
    let longGoal: Bool
    /// Overspending rolls over to next month instead of reducing To Budget.
    let carryover: Bool

    /// How far the category is from its goal, as Actual's balance tooltip shows it.
    var goalDifference: Int? {
        goal.map { (longGoal ? balance : budgeted) - $0 }
    }
}
