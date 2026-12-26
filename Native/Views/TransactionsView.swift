import SwiftUI
import UniformTypeIdentifiers

struct TransactionsView: View {
    var accountID: String? = nil
    var accountName: String? = nil
    var embedsNavigation = true
    /// Only transactions whose notes have this #tag, as Actual's tag filter shows them.
    var tag: String? = nil
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var unclearedOnly = false
    @State private var uncategorizedOnly = false
    @State private var categorizing: Transaction?
    @State private var shownCount = TransactionSection.pageSize
    @State private var selectedTransaction: Transaction?
    @State private var isAdding = false
    @State private var showsReconcile = false
    @State private var renaming = false
    @State private var editingNotes = false
    @State private var closing = false
    @State private var choosingFile = false
    @State private var importing: ImportFile?
    @State private var fileError: String?
    @State private var selectedScheduled: ScheduledTransaction?
    @State private var linkingSchedule: Transaction?
    @State private var creatingSchedule: Transaction?
    @State private var viewingSchedule: ScheduleEditRoute?
    @State private var deleting: Transaction?
    @Environment(\.dismiss) private var dismiss

    private var account: Account? { accountID.flatMap { id in model.overview?.accounts.first { $0.id == id } } }
    private var reconciliation: Reconciliation? {
        model.reconciliation.flatMap { $0.accountID == accountID ? $0 : nil }
    }

    var body: some View {
        if embedsNavigation { NavigationStack { content } }
        else { content }
    }

    private var content: some View {
        let listed = tag.map { tag in model.transactions.filter { transaction in
            ([transaction.notes ?? ""] + (transaction.splits ?? []).map(\.notes)).contains { NoteTags.extract($0).contains(tag) }
        } } ?? model.transactions
        let offBudget = Set((model.overview?.accounts ?? []).filter(\.offbudget).map(\.id))
        let missing = listed.filter { (accountID == nil || $0.accountId == accountID) && $0.needsCategory(offBudget: offBudget) }
        let missingCount = search.isEmpty ? missing.count : TransactionSection.grouped(missing, search: search,
            currency: model.currency).reduce(0) { $0 + $1.transactions.count }
        let sections = TransactionSection.grouped(uncategorizedOnly ? missing : listed, accountID: accountID, search: search,
                                                  unclearedOnly: unclearedOnly, currency: model.currency, limit: shownCount)
        let hasMore = sections.reduce(0) { $0 + $1.transactions.count } == shownCount
        let unclearedCount = listed.reduce(0) { count, transaction in
            !transaction.isChild && !transaction.cleared && (accountID == nil || transaction.accountId == accountID) ? count + 1 : count
        }
        return ThemedList {
            if let account { AccountBalanceHeader(account: account, currency: model.currency) }
            if unclearedOnly || uncategorizedOnly || !listed.isEmpty { filterBar(unclearedCount: unclearedCount, missing: missingCount) }
            if let error = model.errorMessage { Section { ErrorNotice(message: error) { Task { await model.refresh() } } } }
            if let accountID { BankSyncNotice(accountID: accountID) }
            if let account, let reconciliation { ReconcilingBanner(account: account, reconciliation: reconciliation) }
            // Scheduled transactions are not in the register yet, so the uncleared filter leaves them out.
            let upcoming = model.upcoming.filter { scheduled in
                tag == nil && !uncategorizedOnly && !unclearedOnly && (accountID == nil || scheduled.accountId == accountID)
                    && (search.isEmpty || scheduled.title.localizedCaseInsensitiveContains(search)
                        || (scheduled.categoryName ?? "").localizedCaseInsensitiveContains(search))
            }
            if !upcoming.isEmpty {
                Section("Upcoming") {
                    ForEach(upcoming) { scheduled in
                        Button { selectedScheduled = scheduled } label: {
                            ScheduledTransactionRow(scheduled: scheduled, currency: model.currency)
                        }.buttonStyle(.plain).disabled(model.isBusy || model.writesBlocked)
                    }
                }
            }
            if sections.isEmpty && uncategorizedOnly && search.isEmpty {
                ContentUnavailableView {
                    Label("Everything is categorized", systemImage: "checkmark.circle")
                } actions: {
                    Button("Show All Transactions") { uncategorizedOnly = false }
                }
            } else if sections.isEmpty && upcoming.isEmpty && unclearedOnly && search.isEmpty {
                ContentUnavailableView {
                    Label("All cleared", systemImage: "checkmark.circle")
                } description: {
                    Text("Every transaction here has cleared.")
                } actions: {
                    Button("Show All Transactions") { withAnimation(.snappy) { unclearedOnly = false } }
                }
            } else if sections.isEmpty && upcoming.isEmpty {
                ContentUnavailableView(search.isEmpty ? "A fresh start" : "No matching transactions", systemImage: search.isEmpty ? "list.bullet.rectangle" : "magnifyingglass", description: Text(search.isEmpty ? "Your transactions will appear here. Add one to keep your budget up to date." : "Try a different payee, category, or amount."))
            }
            ForEach(sections) { section in
                Section {
                    ForEach(section.transactions) { transaction in
                        HStack(spacing: 4) {
                            Button { selectedTransaction = transaction } label: {
                                TransactionRow(transaction: transaction, currency: model.currency,
                                               missingCategories: transaction.missingCategories(offBudget: offBudget))
                            }.buttonStyle(.plain)
                            if uncategorizedOnly && transaction.canQuickCategorize {
                                CategorizeButton(transaction: transaction, selection: $categorizing)
                            } else { ClearedToggle(transaction: transaction) }
                        }
                        .contextMenu { quickActions(transaction) }
                    }
                } header: {
                    if let parsed = BudgetDate.date(section.date) { Text(parsed, format: .dateTime.weekday(.wide).month(.abbreviated).day()) }
                    else { Text(section.date) }
                }
            }
            if hasMore {
                // Shows the next page once the end of the list scrolls into view.
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                    .onAppear { shownCount += TransactionSection.pageSize }
            }
            Section { SyncFooter() }.listRowBackground(Color.clear)
        }
        .modifier(QuickCategorization(selection: $categorizing, remaining: missingCount))
        .onChange(of: uncategorizedOnly) { shownCount = TransactionSection.pageSize }
        .onChange(of: search) { shownCount = TransactionSection.pageSize }
        .onChange(of: unclearedOnly) { shownCount = TransactionSection.pageSize }
        .navigationTitle(accountName ?? "Transactions")
        .searchable(text: $search, prompt: "Payee, category, or amount")
        .toolbar {
            if accountID != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Reconcile", systemImage: "checkmark.seal") { showsReconcile = true }
                        .disabled(model.isBusy || model.writesBlocked || account == nil || account?.closed == true)
                }
                ToolbarItem(placement: .topBarTrailing) { accountMenu }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add transaction", systemImage: "plus") { isAdding = true }
                    .disabled(model.isBusy || model.writesBlocked || model.overview?.openAccounts.isEmpty != false)
            }
        }
        .refreshable {
            if let accountID { await model.refreshAccounts(accountID: accountID) }
            else { await model.pullToRefresh() }
        }
        .sheet(isPresented: $isAdding) { TransactionEditor(accountID: accountID) }
        .sheet(isPresented: $showsReconcile) { if let accountID { ReconcileSheet(accountID: accountID) } }
        .sheet(item: $selectedTransaction) { transaction in TransactionEditor(transaction: transaction, accountID: transaction.accountId) }
        .sheet(item: $linkingSchedule) { transaction in ScheduleLinkSheet(transaction: transaction) }
        .sheet(item: $creatingSchedule) { transaction in ScheduleEditor(schedule: nil, transaction: transaction) }
        .sheet(item: $viewingSchedule) { route in ScheduleEditor(schedule: route.schedule) }
        .confirmationDialog("Delete this transaction?", isPresented: $deleting.isPresent, titleVisibility: .visible,
                            presenting: deleting) { transaction in
            Button("Delete transaction", role: .destructive) {
                Task { await model.deleteTransaction(transaction) }
            }
            Button("Cancel", role: .cancel) { }
        } message: { transaction in Text(transaction.deleteMessage) }
        // Actual's scheduled transaction menu.
        .confirmationDialog(selectedScheduled?.title ?? "", isPresented: $selectedScheduled.isPresent,
                            titleVisibility: .visible, presenting: selectedScheduled) { scheduled in
            let id = scheduled.scheduleId
            Button("Post Transaction") { Task { await model.scheduleAction(.post(today: false), id: id) } }
            Button("Post Transaction Today") {
                Task { await model.scheduleAction(.post(today: true), id: id) }
            }
            if scheduled.recurring {
                Button("Skip Next Scheduled Date") { Task { await model.scheduleAction(.skip, id: id) } }
            } else {
                Button("Mark as Completed") {
                    Task { await model.scheduleAction(.complete(true), id: id) }
                }
            }
            Button("Cancel", role: .cancel) { }
        } message: { scheduled in
            if let date = BudgetDate.date(scheduled.date) {
                Text("Scheduled for \(date.formatted(.dateTime.month(.wide).day().year()))")
            }
        }
        // As Actual's import dialog: OFX/QFX, QIF, CSV/TSV, or CAMT XML from Files.
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: UTType.importable) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do { importing = ImportFile(name: url.lastPathComponent, data: try Data(contentsOf: url)) }
                catch { fileError = "The file could not be opened. \(error.localizedDescription)" }
            case .failure(let error): fileError = error.localizedDescription
            }
        }
        .sheet(item: $importing) { file in
            if let accountID { ImportSheet(accountID: accountID, fileName: file.name, data: file.data) }
        }
        .alert("Import", isPresented: $fileError.isPresent) {
            Button("OK") {}
        } message: { Text(fileError ?? "") }
        .sheet(isPresented: $renaming) {
            if let account {
                NameSheet(title: "Rename Account", initial: account.name) { name in
                    await model.perform(.updateAccount, arguments: ["id": .string(account.id), "name": .string(name)])
                }
            }
        }
        .sheet(isPresented: $editingNotes) {
            if let account { NotesSheet(id: "account-\(account.id)", title: account.name, initial: account.notes ?? "") }
        }
        .sheet(isPresented: $closing) {
            // A closed account without transactions is deleted; leave its page.
            if let account { CloseAccountSheet(account: account) { if self.account == nil { dismiss() } } }
        }
    }

    /// Actual's transaction menu: duplicate, link to a schedule or create one from it, and delete.
    @ViewBuilder private func quickActions(_ transaction: Transaction) -> some View {
        Group {
            if let scheduleID = transaction.scheduleId {
                Button("View Schedule", systemImage: "calendar") { viewSchedule(scheduleID) }
                Button("Unlink Schedule", systemImage: "link.badge.minus") {
                    Task {
                        await model.perform(.linkScheduleTransactions, arguments: [
                            "id": .string(scheduleID), "transactionIds": .array([.string(transaction.id)]),
                            "link": .bool(false),
                        ])
                    }
                }
            } else {
                Button("Link Schedule…", systemImage: "link") { linkingSchedule = transaction }
                Button("Create Schedule…", systemImage: "calendar.badge.plus") { creatingSchedule = transaction }
            }
            if transaction.canEdit {
                Divider()
                Button("Duplicate", systemImage: "plus.square.on.square") {
                    Task { await model.duplicateTransaction(transaction.id) }
                }
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = transaction }
            }
        }
        .disabled(model.isBusy || model.writesBlocked)
    }

    private func viewSchedule(_ id: String) {
        Task {
            do {
                guard let schedule = try await model.schedules().first(where: { $0.id == id }) else {
                    model.errorMessage = "This schedule no longer exists."
                    return
                }
                viewingSchedule = ScheduleEditRoute(schedule: schedule)
            } catch { model.errorMessage = error.localizedDescription }
        }
    }

    /// Actual's mobile account menu.
    /// Quick filters, as the budget shows them. Uncleared turns on and off, with how many transactions it shows.
    private func filterBar(unclearedCount: Int, missing: Int) -> some View {
        Section {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    FilterChip(title: "Uncleared", count: unclearedCount, isSelected: unclearedOnly,
                               countLabel: Text("^[\(unclearedCount) transaction](inflect: true)")) {
                        withAnimation(.snappy) { uncategorizedOnly = false; unclearedOnly.toggle() }
                    }
                    .accessibilityIdentifier("transactions.uncleared")
                    FilterChip(title: "Uncategorized", count: missing, tint: ActualTheme.warning, isSelected: uncategorizedOnly,
                               countLabel: Text("^[\(missing) transaction](inflect: true)")) {
                        withAnimation(.snappy) { unclearedOnly = false; uncategorizedOnly.toggle() }
                    }
                    .accessibilityIdentifier("transactions.uncategorized")
                }
            }
            .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .listSectionSpacing(.compact)
    }

    private var accountMenu: some View {
        Menu("Account options", systemImage: "ellipsis.circle") {
            Button("Rename Account", systemImage: "pencil") { renaming = true }
            Button("Account Notes", systemImage: "note.text") { editingNotes = true }
            if account?.closed != true {
                Button("Import Transactions", systemImage: "square.and.arrow.down") { choosingFile = true }
            }
            if account?.closed == true {
                Button("Reopen Account", systemImage: "arrow.uturn.backward") {
                    if let accountID { Task { await model.perform(.reopenAccount, arguments: ["id": .string(accountID)]) } }
                }
            } else {
                Button("Close Account", systemImage: "archivebox", role: .destructive) { closing = true }
            }
        }
        .disabled(model.isBusy || model.writesBlocked || account == nil)
    }
}

/// An upcoming scheduled transaction, with its date and status, as Actual's register shows it.
/// An account's cleared, total, and uncleared balances, as Actual's mobile account page shows them.
struct AccountBalanceHeader: View {
    let account: Account
    let currency: String

    var body: some View {
        let cleared = account.clearedBalance ?? 0
        Section {
            HStack(alignment: .firstTextBaseline) {
                column("Cleared", value: cleared)
                VStack(spacing: 2) {
                    Text("Balance").font(.caption).foregroundStyle(.secondary)
                    MoneyText(value: account.balance, currency: currency, positiveColor: ActualTheme.positive)
                        .font(.title3.weight(.semibold))
                }.frame(maxWidth: .infinity)
                // Both totals sum the same transactions, so what isn't cleared is the difference.
                column("Uncleared", value: account.balance - cleared)
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            .accessibilityElement(children: .combine)
        }
    }

    private func column(_ title: String, value: Int) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            MoneyText(value: value, currency: currency, negativeColor: .primary).font(.footnote.weight(.medium))
        }.frame(maxWidth: .infinity)
    }
}

struct ScheduledTransactionRow: View {
    let scheduled: ScheduledTransaction
    let currency: String
    var body: some View {
        // Actual's register shows previews in light text.
        let amount = MoneyText(value: scheduled.amount, currency: currency, positiveColor: ActualTheme.positive, negativeColor: .secondary)
            .font(.body.weight(.semibold))
        RegisterColumns {
            Text(scheduled.title).font(.body.weight(.medium)).foregroundStyle(.primary)
        } detail: {
            Text(scheduled.categoryName ?? "")
        } notes: {
            statusLine(includeCategory: false)
        } amount: { amount } compactDetails: {
            statusLine(includeCategory: true).font(.caption).foregroundStyle(.secondary)
        }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityHint("Post or skip this scheduled transaction")
    }

    private func statusLine(includeCategory: Bool) -> some View {
        HStack(spacing: 6) {
            ScheduleStatusBadge(status: scheduled.shownStatus)
            Text(BudgetDate.display(scheduled.date))
            if includeCategory, let category = scheduled.categoryName { Text("· \(category)") }
        }
    }
}

struct TransactionRow: View {
    let transaction: Transaction
    let currency: String
    /// Categories the transaction still needs; see `Transaction.missingCategories`.
    var missingCategories = 0
    var body: some View {
        let title = Text(transaction.title).font(.body.weight(.medium)).foregroundStyle(.primary)
        let amount = MoneyText.transaction(transaction.amount, currency: currency).font(.body.weight(.semibold))
        RegisterColumns { title } detail: { detail } notes: { notes } amount: { amount } compactDetails: {
            detail.font(.caption).foregroundStyle(.secondary)
            notes.font(.caption).foregroundStyle(.secondary)
        }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }

    /// As in Actual's mobile register, transfers and splits are marked beside the category.
    /// The title and detail already say so to VoiceOver.
    private var detail: some View {
        HStack(spacing: 4) {
            if transaction.isTransfer { Image(systemName: "arrow.left.arrow.right").accessibilityHidden(true) }
            else if transaction.isParent { Image(systemName: "square.split.2x2").accessibilityHidden(true) }
            // Actual highlights a missing category; a split says how many of its parts lack one.
            if missingCategories == 0 || transaction.isParent {
                Text(transaction.canEdit ? transaction.detail : "\(transaction.detail) · view only")
            }
            if missingCategories > 0 {
                UncategorizedBadge(parts: transaction.isParent ? missingCategories : nil)
            }
        }
    }

    @ViewBuilder private var notes: some View {
        if let notes = transaction.notes, !notes.isEmpty { NotesText(notes: notes).lineLimit(1) }
    }
}

/// A register row on one line where there is room, in columns as Actual's desktop register lists them:
/// title, category or other detail, notes, and amount. Otherwise, its stacked layout.
struct RegisterColumns<Title: View, Detail: View, Notes: View, Amount: View, CompactDetails: View>: View {
    var compactPadding: CGFloat = 6
    @ViewBuilder var title: Title
    @ViewBuilder var detail: Detail
    @ViewBuilder var notes: Notes
    @ViewBuilder var amount: Amount
    @ViewBuilder var compactDetails: CompactDetails
    @ScaledMetric(relativeTo: .subheadline) private var detailWidth: CGFloat = 200
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var stacked: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                title
                compactDetails
            }
            Spacer(minLength: 8)
            amount
        }.padding(.vertical, compactPadding)
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize { stacked } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    title.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    detail.lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
                        .frame(width: detailWidth, alignment: .leading)
                    notes.lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    amount.lineLimit(1).frame(minWidth: 96, alignment: .trailing)
                }
                .padding(.vertical, 2)
                // Fits from this width, however long its text.
                .frame(minWidth: 600, idealWidth: 600, maxWidth: .infinity)
                stacked
            }
        }
    }
}

/// Marks a transaction that still needs a category, in the color of the budget's uncategorized banner.
struct UncategorizedBadge: View {
    /// A split's parts without a category; nil for an ordinary transaction.
    var parts: Int? = nil
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "tag.fill").accessibilityHidden(true)
            Text(parts.map { "\($0) uncategorized" } ?? "Uncategorized")
        }
        .font(.caption2.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 2)
        .foregroundStyle(ActualTheme.warning).background(ActualTheme.warning.opacity(0.12), in: Capsule())
    }
}

/// A file chosen for import.
struct ImportFile: Identifiable {
    let id = UUID()
    let name: String
    let data: Data
}
