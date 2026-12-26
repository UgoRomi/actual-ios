import SwiftUI

/// A category's transactions for a month, or every uncategorized transaction,
/// as Actual's mobile category and uncategorized pages list them.
struct CategoryTransactionsView: View {
    let filter: CategoryEntry.Filter
    let title: String
    @Environment(AppModel.self) private var model
    @State private var selected: Transaction?
    @State private var categorizing: Transaction?

    private var entries: [CategoryEntry] {
        CategoryEntry.entries(model.transactions, filter: filter, accounts: model.overview?.accounts ?? [])
    }

    var body: some View {
        let entries = entries
        let days = Dictionary(grouping: entries, by: \.transaction.date)
        ThemedList {
            if let error = model.errorMessage { Section { ErrorNotice(message: error) } }
            if entries.isEmpty {
                ContentUnavailableView(filter == .uncategorized ? "Everything is categorized" : "No transactions",
                                       systemImage: filter == .uncategorized ? "checkmark.circle" : "tray",
                                       description: Text(filter == .uncategorized
                                                         ? "Every transaction in your budget has a category."
                                                         : "Nothing was spent or received in this category this month."))
            } else {
                Section {
                    LabeledContent("Total") {
                        MoneyText(value: entries.reduce(0) { $0 + $1.amount }, currency: model.currency)
                            .font(.headline)
                    }
                } footer: {
                    if filter == .uncategorized {
                        Text("Tap a tag to categorize, or a transaction to edit it.")
                    }
                }
            }
            ForEach(days.keys.sorted(by: >), id: \.self) { day in
                Section {
                    ForEach(days[day] ?? []) { entry in
                        HStack {
                            Button { selected = entry.transaction } label: { row(entry) }
                                .buttonStyle(.plain).disabled(model.isBusy)
                            if filter == .uncategorized && entry.transaction.canQuickCategorize {
                                CategorizeButton(transaction: entry.transaction, selection: $categorizing)
                            }
                        }
                    }
                } header: {
                    if let date = BudgetDate.date(day) { Text(date, format: .dateTime.weekday(.wide).month(.abbreviated).day()) }
                }
            }
        }
        .modifier(QuickCategorization(selection: $categorizing, remaining: entries.count))
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selected) { transaction in
            TransactionEditor(transaction: transaction, accountID: transaction.accountId)
        }
    }

    private func row(_ entry: CategoryEntry) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.transaction.title).font(.body.weight(.medium))
                Text([entry.part == nil ? nil : "Part of a split",
                      model.overview?.accounts.first { $0.id == entry.transaction.accountId }?.name]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                if let notes = entry.notes, !notes.isEmpty {
                    Text(notes).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            MoneyText.transaction(entry.amount, currency: model.currency).font(.body.weight(.semibold))
        }.padding(.vertical, 4).contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }
}

struct CategorizeButton: View {
    let transaction: Transaction
    @Binding var selection: Transaction?
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { selection = transaction } label: {
            Image(systemName: "tag").frame(width: 44, height: 44)
        }
        .buttonStyle(.borderless)
        .disabled(model.isBusy || model.writesBlocked)
        .accessibilityLabel("Categorize \(transaction.title)")
    }
}

/// A category-only edit so a stale picker cannot write back other transaction fields.
struct QuickCategorization: ViewModifier {
    @Binding var selection: Transaction?
    let remaining: Int
    @Environment(AppModel.self) private var model
    @State private var lastChange: Change?
    @State private var failure: String?

    private struct Change {
        let transaction: Transaction
        let categoryID: String
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: $selection) { transaction in
                NavigationStack {
                    CategoryPicker(selection: Binding(get: { "" }, set: { id in
                        update(Change(transaction: transaction, categoryID: id))
                    }), groups: model.budget?.visibleGroups ?? [], month: String(transaction.date.prefix(7)),
                    allowsUncategorized: false)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { selection = nil } }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let change = lastChange {
                    HStack {
                        Text("Categorized \(change.transaction.title)").lineLimit(2)
                        Spacer()
                        Button("Undo") { update(change, undo: true) }.disabled(model.isBusy || model.writesBlocked)
                        Button("Dismiss", systemImage: "xmark") { lastChange = nil }.labelStyle(.iconOnly)
                    }
                    .padding().glassEffect(in: .rect(cornerRadius: 20)).padding(.horizontal)
                }
            }
            .onChange(of: lastChange?.transaction.id) { _, _ in
                AccessibilityNotification.Announcement("\(remaining) remaining").post()
            }
            .alert("Category wasn’t changed", isPresented: $failure.isPresent) {
                Button("OK") { failure = nil }
            } message: { Text(failure ?? "") }
    }

    private func update(_ change: Change, undo: Bool = false) {
        Task {
            let success = await model.perform(.categorizeTransaction, arguments: [
                "id": .string(change.transaction.id),
                "previous": undo ? .string(change.categoryID) : .null,
                "categoryId": undo ? .null : .string(change.categoryID)
            ])
            if success {
                lastChange = undo ? nil : change
            } else { failure = model.errorMessage ?? "Try again when the current operation finishes." }
        }
    }
}
