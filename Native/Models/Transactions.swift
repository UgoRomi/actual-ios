import Foundation

struct Transaction: Decodable, Identifiable, Sendable {
    let id: String
    var accountId: String
    var date: String
    var payeeId: String?
    var payeeName: String?
    var categoryId: String?
    var categoryName: String?
    var amount: Int
    var notes: String?
    var cleared: Bool
    var isParent: Bool
    var isChild: Bool
    var isTransfer: Bool

    var reconciled: Bool?
    /// Transfers only: the other account, which Actual stores as the payee.
    var transferAccountId: String? = nil
    /// The linked transaction in the other account.
    var transferId: String? = nil
    var transferReconciled: Bool? = nil
    /// The linked transaction is part of a split, which Actual would unbalance or move.
    var transferInSplit: Bool? = nil
    /// A split's parts, for its parent only.
    var splits: [SplitPart]? = nil
    /// The schedule this transaction is linked to.
    var scheduleId: String? = nil

    /// Reconciled transactions, transfers, and splits can be edited too, after any warning.
    /// A transfer linked to part of a split is edited from the split, as Actual does.
    var canEdit: Bool { !isChild && transferInSplit != true }
    var isReconciled: Bool { reconciled == true }
    var title: String {
        // As in Actual's mobile register, a transfer names the other account and the direction.
        if transferAccountId != nil, let payeeName, !payeeName.isEmpty {
            return amount > 0 ? "Transfer from \(payeeName)" : "Transfer to \(payeeName)"
        }
        return payeeName.flatMap { $0.isEmpty ? nil : $0 } ?? "No payee"
    }
    /// An uncategorized transfer, such as one between two on-budget accounts, shows as a transfer.
    var detail: String {
        if isParent { return "Split" + ((splits?.count).map { " · \($0) parts" } ?? "") }
        return transferAccountId != nil && categoryId == nil ? "Transfer" : categoryName ?? "Uncategorized"
    }

    /// Match Actual's cleanup list, including transfers to off-budget accounts.
    func needsCategory(offBudget: Set<String>) -> Bool {
        guard !isChild, !offBudget.contains(accountId) else { return false }
        if isParent { return (splits ?? []).contains { !$0.isTransfer && $0.categoryId == nil } }
        return categoryId == nil && (transferAccountId.map(offBudget.contains) ?? true)
    }

    var canQuickCategorize: Bool {
        canEdit && !isParent && !isTransfer && transferAccountId == nil && !isReconciled
            && transferReconciled != true && notes != Self.reconciliationNotes && categoryId == nil
    }

    /// What deleting this transaction does, as the confirmation explains it.
    var deleteMessage: String {
        switch (isReconciled, transferReconciled == true) {
        case (true, true): "This transaction and its linked transaction in another account are reconciled. Deleting them may bring their reconciliations out of balance."
        case (true, false): "Deleting reconciled transactions may bring your reconciliation out of balance."
        case (false, true): "This transfer has a linked transaction in another account that is reconciled. Deleting it may bring that account’s reconciliation out of balance."
        case (false, false): transferId == nil
            ? "This removes the transaction from your budget and updates your balances."
            : "This removes the transfer from both accounts and updates your balances."
        }
    }

    /// The notes Actual gives the adjustment a reconciliation creates; it marks one no other way.
    static let reconciliationNotes = "Reconciliation balance adjustment"

    /// How many categories the register asks for: one for a transaction without a category, or one
    /// for each such part of a split. Transfers and reconciliation adjustments ask for none, nor do
    /// off-budget accounts, which Actual never categorizes.
    func missingCategories(offBudget: Set<String>) -> Int {
        guard !offBudget.contains(accountId), notes != Self.reconciliationNotes else { return 0 }
        if isParent { return (splits ?? []).count { !$0.isTransfer && $0.categoryId == nil } }
        return categoryId == nil && !isTransfer && transferAccountId == nil ? 1 : 0
    }
}

/// One part of a split transaction.
struct SplitPart: Decodable, Identifiable, Sendable, Equatable {
    let id: String
    var amount: Int
    var categoryId: String?
    var categoryName: String?
    var notes: String
    var isTransfer: Bool
    var payeeId: String? = nil
    var payeeName: String? = nil
    /// A transfer part's other account.
    var transferAccountId: String? = nil
}

/// A transaction edit shown before the engine saves it, as Actual's mobile app
/// shows edits right away. It applies to the register and balances as last
/// loaded, so applying it where the engine has already saved it changes nothing.
/// A category balance that a saved transaction changed, shown for a moment after saving.
struct CategoryBalanceChange: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let before: Int
    let after: Int

    /// Expense categories whose balance differs between two loads of a month, in the budget's order.
    static func changes(from before: BudgetMonth, to after: BudgetMonth) -> [CategoryBalanceChange] {
        let previous = Dictionary(before.expenseCategories.map { ($0.id, $0.balance) }) { first, _ in first }
        return after.expenseCategories.compactMap { category in
            guard let balance = previous[category.id], balance != category.balance else { return nil }
            return CategoryBalanceChange(id: category.id, name: category.name, before: balance, after: category.balance)
        }
    }
}

/// The category balances one saved transaction changed.
struct BalanceFeedback: Identifiable, Equatable, Sendable {
    let id = UUID()
    let changes: [CategoryBalanceChange]
}

enum TransactionChange: Sendable {
    /// Adds a transaction, or replaces the one with its ID.
    case save(Transaction)
    /// Deletes a transaction and, for a transfer, its linked transaction.
    case delete(id: String)
    case setCleared(id: String, cleared: Bool)
    case unlock(id: String)

    func apply(to transactions: inout [Transaction], accounts: inout [Account]) {
        switch self {
        case .save(let saved):
            let previous = transactions.firstIndex { $0.id == saved.id }.map { transactions.remove(at: $0) }
            Self.insert(saved, into: &transactions)
            Self.adjust(&accounts, removing: previous, adding: saved)
            // Actual gives a transfer's linked transaction the same amount and notes.
            guard let previous, let linkedID = previous.transferId, previous.transferAccountId == saved.transferAccountId,
                  let index = transactions.firstIndex(where: { $0.id == linkedID }) else { return }
            var linked = transactions[index]
            let before = linked
            linked.amount = -saved.amount
            linked.notes = saved.notes
            transactions[index] = linked
            Self.adjust(&accounts, removing: before, adding: linked)
        case .delete(let id):
            guard let index = transactions.firstIndex(where: { $0.id == id }) else { return }
            let removed = transactions.remove(at: index)
            Self.adjust(&accounts, removing: removed, adding: nil)
            if let linkedID = removed.transferId, let linked = transactions.firstIndex(where: { $0.id == linkedID }) {
                Self.adjust(&accounts, removing: transactions.remove(at: linked), adding: nil)
            }
        case .setCleared(let id, let cleared):
            guard let index = transactions.firstIndex(where: { $0.id == id }), transactions[index].cleared != cleared else { return }
            let before = transactions[index]
            transactions[index].cleared = cleared
            Self.adjust(&accounts, removing: before, adding: transactions[index])
        case .unlock(let id):
            for index in transactions.indices {
                if transactions[index].id == id { transactions[index].reconciled = false }
                if transactions[index].transferId == id { transactions[index].transferReconciled = false }
            }
        }
    }

    /// In the engine's order: newest date first, then by ID.
    private static func insert(_ transaction: Transaction, into transactions: inout [Transaction]) {
        let index = transactions.firstIndex {
            $0.date < transaction.date || ($0.date == transaction.date && $0.id > transaction.id)
        } ?? transactions.endIndex
        transactions.insert(transaction, at: index)
    }

    /// Moves a transaction's amount out of, and into, its account's balances.
    private static func adjust(_ accounts: inout [Account], removing old: Transaction?, adding new: Transaction?) {
        for (transaction, sign) in [(old, -1), (new, 1)] {
            guard let transaction, let index = accounts.firstIndex(where: { $0.id == transaction.accountId }) else { continue }
            accounts[index].balance += sign * transaction.amount
            if transaction.cleared, let cleared = accounts[index].clearedBalance {
                accounts[index].clearedBalance = cleared + sign * transaction.amount
            }
        }
    }
}

/// A new transaction's fields after Actual's rules ran on it.
struct RuledTransaction: Decodable, Sendable, Equatable {
    let accountId: String
    let date: String
    let payeeId: String?
    let categoryId: String?
    let amount: Int
    let notes: String
    let cleared: Bool
}

/// An account being compared with a balance from the bank. As in Actual, it is not saved.
struct Reconciliation: Equatable, Sendable {
    let accountID: String
    let targetBalance: Int
}

/// A transaction, or one part of a split, as Actual's category and uncategorized lists show them.
struct CategoryEntry: Identifiable, Sendable {
    enum Filter: Hashable, Sendable {
        /// A category's transactions in a month (`yyyy-MM`).
        case category(id: String, month: String)
        /// On-budget transactions without a category, other than transfers between on-budget accounts.
        case uncategorized
    }

    /// The whole transaction, which opens in the editor.
    let transaction: Transaction
    let part: SplitPart?
    var id: String { part?.id ?? transaction.id }
    var amount: Int { part?.amount ?? transaction.amount }
    var notes: String? { part.map(\.notes) ?? transaction.notes }

    /// Newest first, as the register orders them, with a split's parts in its order.
    static func entries(_ transactions: [Transaction], filter: Filter, accounts: [Account]) -> [CategoryEntry] {
        let offBudget = Set(accounts.filter(\.offbudget).map(\.id))
        func matches(_ category: String?) -> Bool {
            switch filter {
            case .category(let id, _): return category == id
            case .uncategorized: return category == nil
            }
        }
        return transactions.flatMap { transaction -> [CategoryEntry] in
            guard !transaction.isChild else { return [] }
            if case .category(_, let month) = filter, !transaction.date.hasPrefix(month) { return [] }
            if case .uncategorized = filter, !transaction.needsCategory(offBudget: offBudget) { return [] }
            if transaction.isParent {
                // Transfers inside a split are left to Actual, which links them to another account.
                return (transaction.splits ?? []).filter { !$0.isTransfer && matches($0.categoryId) }
                    .map { CategoryEntry(transaction: transaction, part: $0) }
            }
            return matches(transaction.categoryId)
                ? [CategoryEntry(transaction: transaction, part: nil)] : []
        }
    }
}

struct TransactionSection: Identifiable {
    let date: String
    let transactions: [Transaction]
    var id: String { date }

    /// How many transactions a register shows at first and adds as it scrolls, as Actual pages its queries.
    /// Listing years of transactions at once stalls the register as it opens.
    static let pageSize = 200

    /// Filter once, then group once. Section rendering must never rescan the full register.
    /// `limit` keeps only the first matching transactions of the newest-first register, and stops filtering once it has them.
    /// `unclearedOnly` keeps those Actual counts in an account's uncleared balance (`cleared: false`).
    static func grouped(_ transactions: [Transaction], accountID: String? = nil, search: String = "",
                        unclearedOnly: Bool = false, currency: String = "", locale: Locale = Money.locale,
                        limit: Int = .max) -> [Self] {
        let formatter = search.isEmpty ? nil : Money.formatter(currency: currency, locale: locale)
        let matching = transactions.lazy.filter { transaction in
            guard !transaction.isChild, accountID == nil || transaction.accountId == accountID,
                  !unclearedOnly || !transaction.cleared else { return false }
            guard let formatter else { return true }
            return transaction.title.localizedCaseInsensitiveContains(search)
                || transaction.detail.localizedCaseInsensitiveContains(search)
                || (transaction.notes ?? "").localizedCaseInsensitiveContains(search)
                // A split matches its parts' categories and notes.
                || (transaction.isParent && (transaction.categoryName ?? "").localizedCaseInsensitiveContains(search))
                || (transaction.splits ?? []).contains {
                    ($0.categoryName ?? "").localizedCaseInsensitiveContains(search)
                        || $0.notes.localizedCaseInsensitiveContains(search)
                }
                || Money.formatted(transaction.amount, formatter: formatter).localizedCaseInsensitiveContains(search)
        }
        let grouped = Dictionary(grouping: matching.prefix(limit), by: \.date)
        // Preserve the engine's ordering within each day, including its ID tie-breaker.
        return grouped.keys.sorted(by: >).map { Self(date: $0, transactions: grouped[$0] ?? []) }
    }
}
