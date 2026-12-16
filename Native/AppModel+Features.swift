import Foundation

extension AppModel {
    /// The budget's report dashboards. Reading reports changes nothing.
    func reportsDashboard() async throws -> ReportsDashboard {
        try await client().call("reportsDashboard", as: ReportsDashboard.self)
    }

    /// One widget's data, with its saved range unless `timeFrame` chooses another.
    /// Cash flow `detail` adds income, expenses, and balance by day or month.
    func report(_ widgetID: String, timeFrame: ReportTimeFrame? = nil, interval: String? = nil,
                detail: Bool = false) async throws -> ReportData {
        var options: [String: JSONValue] = ["detail": .bool(detail)]
        if let timeFrame { options["timeFrame"] = timeFrame.json }
        if let interval { options["interval"] = .string(interval) }
        return try await client().call("report", arguments: ["id": .string(widgetID), "options": .object(options)],
                                       as: ReportData.self)
    }

    /// A widget's saved settings, with Actual's defaults filled in, for its editor.
    func reportSettings(_ widgetID: String) async throws -> ReportWidgetSettings {
        try await client().call("reportSettings", arguments: ["id": .string(widgetID)], as: ReportWidgetSettings.self)
    }

    /// Saves the given settings to a dashboard widget, as "Save widget" does in Actual,
    /// leaving its other settings as they are. Reports then reload.
    @discardableResult
    func saveReportWidget(_ widgetID: String, changes: [String: JSONValue]) async -> Bool {
        await perform(.saveReportWidget, arguments: ["id": .string(widgetID), "changes": .object(changes)])
    }

    /// The transactions a calendar widget counts on one day.
    func reportTransactions(_ widgetID: String, date: String) async throws -> [ReportTransaction] {
        try await client().call("reportTransactions", arguments: ["id": .string(widgetID), "date": .string(date)],
                                as: [ReportTransaction].self)
    }

    /// A category's average monthly activity over up to the last 12 months, as
    /// Actual's Yearly Average budgets it. Spending is negative.
    func categoryAverage(categoryID: String, month: String) async throws -> Int {
        struct Average: Decodable { let amount: Int }
        return try await client().call("categoryAverage", arguments: [
            "categoryId": .string(categoryID), "month": .string(month),
        ], as: Average.self).amount
    }

    /// A new transaction as Actual's rules would fill it in, for the editor to show before saving.
    func previewRules(_ arguments: [String: JSONValue]) async throws -> RuledTransaction {
        try await client().call("previewRules", arguments: arguments, as: RuledTransaction.self)
    }

    /// A category's targets for the editor. Reading them changes nothing.
    func categoryTargets(categoryID: String, month: String) async throws -> CategoryTargets {
        try await client().call("categoryTargets", arguments: [
            "categoryId": .string(categoryID), "month": .string(month),
        ], as: CategoryTargets.self)
    }

    /// What unsaved targets would budget for the month, and any problems with them.
    func previewTargets(categoryID: String, month: String, templates: [TargetTemplate]) async throws -> TargetPreview {
        try await client().call("previewTargets", arguments: [
            "categoryId": .string(categoryID), "month": .string(month), "templates": .array(templates.map(\.json)),
        ], as: TargetPreview.self)
    }

    /// Unsaved targets in Actual's notes syntax.
    func targetSource(templates: [TargetTemplate]) async throws -> String {
        struct Source: Decodable { let text: String }
        return try await client().call("renderTargets", arguments: [
            "templates": .array(templates.map(\.json)),
        ], as: Source.self).text
    }

    /// Reads targets written in Actual's notes syntax, with what they would budget for the month.
    func parseTargets(categoryID: String, month: String, text: String) async throws -> ParsedTargets {
        try await client().call("parseTargets", arguments: [
            "categoryId": .string(categoryID), "month": .string(month), "text": .string(text),
        ], as: ParsedTargets.self)
    }

    /// Saves a category's targets and updates the month's goal to match.
    func saveTargets(categoryID: String, month: String, templates: [TargetTemplate]) async -> Bool {
        await perform(.saveTargets, arguments: [
            "categoryId": .string(categoryID), "month": .string(month), "templates": .array(templates.map(\.json)),
        ])
    }

    /// Budgets what targets ask for, as Actual's budget menus do: for one category,
    /// for categories with nothing budgeted yet, or overwriting every category with targets.
    @discardableResult
    func applyTargets(month: String, categoryID: String? = nil, overwrite: Bool = false) async -> Bool {
        var arguments: [String: JSONValue] = ["month": .string(month), "overwrite": .bool(overwrite)]
        if let categoryID { arguments["categoryId"] = .string(categoryID) }
        var message: String?
        let applied = await perform(.applyTargets, arguments: arguments) { data in
            message = (try? JSONDecoder().decode(TargetsApplied.self, from: data))?.message
        }
        if applied, categoryID == nil { targetsMessage = message }
        return applied
    }

    /// One of Actual's budget menu actions for a month, such as copying last
    /// month's budget or moving money between categories.
    @discardableResult
    func budgetAction(_ action: BudgetAction, month: String) async -> Bool {
        await perform(.budgetAction, arguments: [
            "month": .string(month), "action": .string(action.name), "args": .object(action.arguments),
        ])
    }

    /// Every rule, or a payee's, as Actual's rules page lists them.
    func rules(payeeID: String? = nil) async throws -> [Rule] {
        try await client().call("rules", arguments: payeeID.map { ["payeeId": .string($0)] } ?? [:], as: [Rule].self)
    }

    /// The transactions a rule's conditions match now.
    func ruleMatches(_ rule: Rule) async throws -> [RuleMatch] {
        struct Matches: Decodable { let transactions: [RuleMatch] }
        return try await client().call("ruleMatches", arguments: rule.json, as: Matches.self).transactions
    }

    /// A rule for transactions like this one, as Actual's register's "Create rule" drafts it.
    func ruleDraft(transactionID: String) async throws -> Rule {
        try await client().call("ruleFromTransaction", arguments: ["id": .string(transactionID)], as: Rule.self)
    }

    /// Payees with their rule counts, as Actual's payees page lists them.
    func managedPayees() async throws -> [ManagedPayee] {
        try await client().call("payees", as: [ManagedPayee].self)
    }

    /// Every schedule with its status. Reading schedules changes nothing.
    func schedules() async throws -> [Schedule] {
        try await client().call("schedules", as: [Schedule].self)
    }

    /// Reads a transaction file and previews its import. Nothing is saved yet.
    func prepareImport(accountID: String, fileName: String, data: Data,
                       settings: ImportPreview.Settings?) async throws -> ImportPreview {
        var arguments: [String: JSONValue] = [
            "accountId": .string(accountID), "fileName": .string(fileName), "data": .string(data.base64EncodedString()),
        ]
        if let settings { arguments["settings"] = settings.json }
        return try await client().call("prepareImport", arguments: arguments, as: ImportPreview.self)
    }

    /// Imports the chosen rows, matching existing transactions as Actual does. Returns how many were added and updated.
    func commitImport(accountID: String, fileName: String, transactions: [JSONValue],
                      settings: ImportPreview.Settings) async -> (added: Int, updated: Int)? {
        struct Counts: Decodable { let added: Int; let updated: Int }
        var counts: Counts?
        let imported = await perform(.commitImport, arguments: [
            "accountId": .string(accountID), "fileName": .string(fileName),
            "transactions": .array(transactions), "settings": settings.json,
        ]) { data in counts = try? JSONDecoder().decode(Counts.self, from: data) }
        guard imported, let counts else { return nil }
        return (counts.added, counts.updated)
    }

    /// A schedule's linked transactions, and unlinked ones its conditions match.
    func scheduleTransactions(_ id: String) async throws -> ScheduleTransactions {
        try await client().call("scheduleTransactions", arguments: ["id": .string(id)], as: ScheduleTransactions.self)
    }

    /// The next dates a schedule's date falls on.
    func upcomingDates(_ date: ScheduleDate, count: Int = 5) async throws -> [String] {
        try await client().call("upcomingDates", arguments: ["date": date.json, "count": .number(count)], as: [String].self)
    }

    @discardableResult
    func deleteTransaction(_ transaction: Transaction) async -> Bool {
        await edit(.deleteTransaction, arguments: [
            "id": .string(transaction.id),
            "allowReconciled": .bool(transaction.isReconciled),
            "allowReconciledTransfer": .bool(transaction.transferReconciled == true),
        ], showing: .delete(id: transaction.id))
    }

    @discardableResult
    func scheduleAction(_ action: ScheduleAction, id: String) async -> Bool {
        let request = action.request(id: id)
        return await perform(request.operation, arguments: request.arguments)
    }

    /// Adds a copy of a transaction and its split parts, uncleared, as Actual's Duplicate does.
    @discardableResult
    func duplicateTransaction(_ id: String) async -> Bool {
        await perform(.duplicateTransaction, arguments: ["id": .string(id)])
    }

    /// Whether deleting a category must move its transactions and budgets to another one, as Actual asks.
    func categoryNeedsTransfer(_ id: String) async throws -> Bool {
        struct Answer: Decodable { let required: Bool }
        return try await client().call("categoryNeedsTransfer", arguments: ["id": .string(id)], as: Answer.self).required
    }

    func startReconciliation(accountID: String, targetBalance: Int) {
        reconciliation = Reconciliation(accountID: accountID, targetBalance: targetBalance)
    }

    /// Adds a cleared transaction for the difference from the bank balance.
    func createReconciliationTransaction() async {
        guard let reconciliation else { return }
        await perform(.createReconciliationTransaction, arguments: [
            "accountId": .string(reconciliation.accountID), "targetBalance": .number(reconciliation.targetBalance),
        ])
    }

    /// Ends reconciliation. As in Actual, cleared transactions are locked only
    /// when they match the bank balance, and the time is recorded either way.
    func finishReconciliation(lock: Bool) async {
        guard let current = reconciliation else { return }
        let finished = await perform(.finishReconciliation, arguments: [
            "accountId": .string(current.accountID), "targetBalance": .number(current.targetBalance),
            "lock": .bool(lock),
        ])
        if finished && reconciliation == current { reconciliation = nil }
    }
}
