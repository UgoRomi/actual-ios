import SwiftUI

/// Search existing payees, add a new one by name, or choose another account for a transfer.
struct PayeePicker: View {
    @Binding var selection: String
    @Binding var transferAccount: String
    let payees: [Payee]
    /// Accounts to transfer with.
    let accounts: [Account]
    /// The choice for no payee of its own.
    var noneLabel = "No payee"
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @FocusState private var searchFocused: Bool

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var matchingAccounts: [Account] {
        query.isEmpty ? accounts : accounts.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        let query = self.query
        let found = PayeeSearch(payees: payees, suggestedIDs: model.overview?.suggestedPayeeIds ?? [], query: query)
        let matchingAccounts = self.matchingAccounts
        ThemedList {
            if found.canAdd {
                Section {
                    Button { choose(query) } label: { Label("Add “\(query)”", systemImage: "plus.circle") }
                }
            }
            if query.isEmpty { Section { choice(noneLabel, value: "") } }
            if !found.suggested.isEmpty {
                Section("Suggested Payees") {
                    ForEach(found.suggested) { payee in choice(payee.name, value: payee.name, favorite: payee.favorite) }
                }
            }
            // Before payees: the account list is short, and payees can number in the hundreds.
            if !matchingAccounts.isEmpty {
                Section("Transfer to/from") {
                    ForEach(matchingAccounts) { account in
                        Button {
                            transferAccount = account.id
                            selection = ""
                            dismiss()
                        } label: {
                            CheckRow(title: account.name, detail: account.offbudget ? "Off budget" : nil,
                                selected: transferAccount == account.id)
                        }
                        .accessibilityLabel("Transfer to or from \(account.name)")
                        .accessibilityValue(account.offbudget ? "Off budget" : "")
                    }
                }
            }
            if !found.others.isEmpty {
                Section("Payees") { ForEach(found.others) { payee in choice(payee.name, value: payee.name) } }
            }
        }
        .navigationTitle("Payee").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search or add a payee")
        .searchFocused($searchFocused)
        .onAppear { searchFocused = true }
    }

    /// A favorite shows a bookmark, as in Actual's payee autocomplete.
    private func choice(_ title: String, value: String, favorite: Bool = false) -> some View {
        Button { choose(value) } label: {
            HStack {
                if favorite {
                    Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(ActualTheme.accent)
                        .accessibilityLabel("Favorite")
                }
                CheckRow(title: title, selected: transferAccount.isEmpty && selection == value)
            }
        }
    }


    private func choose(_ value: String) {
        selection = value
        transferAccount = ""
        dismiss()
    }
}

/// Search categories by their own or their group's name. As in Actual, each
/// category shows its balance for the month: the transaction's, or the open one.
struct CategoryPicker: View {
    @Binding var selection: String
    let groups: [CategoryGroup]
    var month: String? = nil
    var allowsUncategorized = true
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    /// Another month than the open one, loaded when the picker appears.
    @State private var loadedMonth: BudgetMonth?

    private var balanceMonth: BudgetMonth? {
        if let budget = model.budget, month == nil || budget.month == month { return budget }
        return loadedMonth?.month == month ? loadedMonth : nil
    }
    private var balances: [String: Int] {
        guard let balanceMonth else { return [:] }
        // Envelope income categories have no balance, so Actual shows none.
        let categories = balanceMonth.budgetType == .envelope ? balanceMonth.expenseCategories : balanceMonth.categories
        return Dictionary(categories.map { ($0.id, $0.balance) }, uniquingKeysWith: { first, _ in first })
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var matches: [CategoryGroup] {
        guard !query.isEmpty else { return groups }
        return groups.compactMap { group in
            let categories = group.name.localizedCaseInsensitiveContains(query)
                ? group.categories : group.categories.filter { $0.name.localizedCaseInsensitiveContains(query) }
            return categories.isEmpty ? nil : CategoryGroup(id: group.id, name: group.name, categories: categories)
        }
    }

    var body: some View {
        ThemedList {
            if allowsUncategorized && query.isEmpty { Section { choice("Uncategorized", id: "") } }
            ForEach(matches) { group in
                Section(group.name) {
                    ForEach(group.categories) { category in choice(category.name, id: category.id) }
                }
            }
        }
        .overlay { if matches.isEmpty && !query.isEmpty { ContentUnavailableView.search(text: query) } }
        .navigationTitle("Category").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search categories")
        .task(id: month) {
            guard let month, model.budget?.month != month else { return }
            loadedMonth = await model.balances(in: month)
        }
    }

    private func choice(_ title: String, id: String) -> some View {
        Button {
            selection = id
            dismiss()
        } label: {
            HStack {
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                if let balance = balances[id] {
                    MoneyText(value: balance, currency: model.currency, positiveColor: ActualTheme.positive)
                        .font(.subheadline)
                }
                if selection == id { Image(systemName: "checkmark").foregroundStyle(ActualTheme.accent) }
            }
        }
        .accessibilityAddTraits(selection == id ? .isSelected : [])
    }
}
