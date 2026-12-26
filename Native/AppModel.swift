import Foundation
import Observation

@MainActor @Observable
final class AppModel {
    private var engine: EngineClient?
    private var engineTask: Task<EngineClient, Error>?
    var overview: BudgetOverview?
    var budget: BudgetMonth?
    var transactions: [Transaction] = []
    /// Upcoming scheduled transactions, as Actual's registers show them before saved ones.
    var upcoming: [ScheduledTransaction] = []
    var localBudgets: [BudgetFile] = []
    var serverBudgets: [BudgetFile] = []
    var selectedMonth = Date()
    var isBusy = false
    var isOpeningBudget = false
    var isSyncingBudget = false
    /// The opening sync is holding the saved budget back; the user may continue without it.
    var isAwaitingOpeningSync = false
    var syncErrorMessage: String?
    var hasStarted = false
    var errorMessage: String?
    var refreshNotice: String?
    var writesBlocked: Bool { overview?.syncWarning != nil }
    var syncStatus = "On this device"
    var lastSyncedAt: Date?
    var syncingAccountIDs: Set<String> = []
    var bankSyncResult: BankSyncResult?
    var bankSyncErrorMessage: String?
    var bankSyncAccountID: String?
    var reconciliation: Reconciliation?
    /// The result of applying targets to the month.
    var targetsMessage: String?
    /// Category balances the latest saved transaction changed, shown for a moment over the app.
    var balanceFeedback: BalanceFeedback?
    /// Changes whenever saved budget data may have changed, so reports reload.
    var dataRevision = 0
    /// The engine's latest register and accounts, before pending edits.
    private var loadedOverview: BudgetOverview?
    private var loadedTransactions: [Transaction] = []
    /// Transaction edits shown before the engine has saved and reloaded them.
    private var pendingEdits: [(id: Int, change: TransactionChange)] = []
    private var editCount = 0
    /// An allocation or targets changed the month's budgeted amounts.
    private var budgetChanged = false
    private var syncTask: Task<Bool, Never>?
    private var syncRequested = false
    private var budgetGeneration = 0
    private var loadRequests: [BudgetPart: Int] = [:]
    private var needsForegroundSync = false
    private var isAppActive = true
    @ObservationIgnored private var openingSyncWait: CheckedContinuation<Void, Never>?
    private var openingSyncWaits = 0
    /// Why the last start failed, as when iOS launched the app in the background before the device was unlocked.
    private var startError: String?

    /// The last start failed and its error is still shown, so opening the app should start again.
    /// Anything the person did since replaced or cleared the error.
    var startNeedsRetry: Bool { startError != nil && startError == errorMessage && !isBudgetOpen }

    /// Returning to the app this soon after a successful sync skips the opening sync.
    static let recentSyncInterval: TimeInterval = 5 * 60

    init(engine: EngineClient? = nil) { self.engine = engine }

    /// The app's model, for Shortcuts that run without the app's window.
    static weak var current: AppModel?

    /// Opens the last budget if needed and syncs it, as opening the app does. For background refresh.
    func backgroundRefresh() async {
        guard !isBusy else { return }
        if !hasStarted || startNeedsRetry { await start(); return }
        guard canSyncBudget, let task = beginBudgetSync() else { return }
        _ = await task.value
    }

    var month: String { BudgetDate.month(selectedMonth) }
    var currency: String { overview?.currencyCode ?? "" }
    var canSyncBudget: Bool { overview?.cloudFileId != nil }
    var isBudgetOpen: Bool { overview != nil }

    /// Loading the engine takes a moment, so it happens off the main thread.
    func client() async throws -> EngineClient {
        if let engine { return engine }
        let task = engineTask ?? Task { try await EngineClient.create() }
        engineTask = task
        do {
            let created = try await task.value
            engine = created
            return created
        } catch {
            engineTask = nil
            throw error
        }
    }

    func start() async {
        guard !hasStarted || startNeedsRetry, !isBusy else { return }
        isBusy = true
        isOpeningBudget = true
        defer { hasStarted = true; finishOperation() }
        do {
            let bootstrap = try await client().call("bootstrap", as: Bootstrap.self)
            localBudgets = bootstrap.budgets
            if let id = bootstrap.activeBudgetId {
                _ = try await client().call(EngineOperation.open.rawValue, arguments: ["id": .string(id)])
                try await load()
                await awaitOpeningSync()
            }
            errorMessage = nil
            startError = nil
        } catch {
            errorMessage = error.localizedDescription
            startError = errorMessage
        }
    }

    /// Loads the requested parts concurrently and decodes them off the main thread.
    /// Drops results for another budget or month, or superseded by a newer request.
    private func load(_ parts: Set<BudgetPart> = BudgetPart.all) async throws {
        let generation = budgetGeneration, requestedMonth = month
        var tickets: [BudgetPart: Int] = [:]
        for part in parts {
            loadRequests[part, default: 0] += 1
            tickets[part] = loadRequests[part]
        }
        let engine = try await client()
        async let newOverview = parts.contains(.overview)
            ? engine.call("overview", as: BudgetOverview.self) : nil
        async let newBudget = parts.contains(.month)
            ? engine.call("budgetMonth", arguments: ["month": .string(requestedMonth)], as: BudgetMonth.self) : nil
        async let newTransactions = parts.contains(.register)
            ? engine.call("register", as: [Transaction].self) : nil
        // Upcoming scheduled transactions depend on the register, which marks them paid.
        async let newUpcoming = parts.contains(.register)
            ? engine.call("schedulePreviews", as: [ScheduledTransaction].self) : nil
        let (loadedOverview, loadedBudget, loadedTransactions) = try await (newOverview, newBudget, newTransactions)
        let loadedUpcoming = try await newUpcoming
        guard generation == budgetGeneration else { return }
        func current(_ part: BudgetPart) -> Bool { tickets[part] == loadRequests[part] }
        if let loadedBudget, current(.month), requestedMonth == month { budget = loadedBudget }
        // Reports depend on transactions and balances, and on budgeted amounts for spending.
        // Moving between months changes neither.
        if parts != [.month] || budgetChanged { dataRevision += 1 }
        budgetChanged = false
        let overviewResult = loadedOverview.flatMap { current(.overview) ? $0 : nil }
        let registerResult = loadedTransactions.flatMap { current(.register) ? $0 : nil }
        guard overviewResult != nil || registerResult != nil else { return }
        if let overviewResult {
            self.loadedOverview = overviewResult
            Money.configure(overviewResult.format)
            BudgetDate.configure(overviewResult.format)
        }
        if let registerResult { self.loadedTransactions = registerResult }
        if registerResult != nil, let loadedUpcoming { upcoming = loadedUpcoming }
        showPendingEdits()
    }

    /// Shows the loaded register and balances with edits the engine has not yet reloaded.
    private func showPendingEdits() {
        var register = loadedTransactions
        var shown = loadedOverview
        var accounts = shown?.accounts ?? []
        for edit in pendingEdits { edit.change.apply(to: &register, accounts: &accounts) }
        shown?.accounts = accounts
        overview = shown
        transactions = register
    }

    private func clearBudget() {
        loadedOverview = nil
        loadedTransactions = []
        pendingEdits = []
        overview = nil
        budget = nil
        transactions = []
        upcoming = []
        Money.configure(nil)
        BudgetDate.configure(nil)
    }
}

// MARK: - Foreground and background sync

extension AppModel {
    func enteredBackground() {
        isAppActive = false
        needsForegroundSync = true
    }

    func activate() async {
        isAppActive = true
        if !hasStarted || startNeedsRetry {
            guard !isBusy else { return }
            // Starting syncs the budget it opens. Clearing this also keeps a failed
            // start from retrying itself when its operation finishes.
            needsForegroundSync = false
            await start()
            return
        }
        guard needsForegroundSync, !isBusy else { return }
        needsForegroundSync = false
        guard canSyncBudget, !syncedRecently else { return }
        isBusy = true
        isOpeningBudget = true
        defer { finishOperation() }
        await awaitOpeningSync()
    }

    /// A sync succeeded a few minutes ago, and nothing has failed or started since.
    private var syncedRecently: Bool {
        guard let lastSyncedAt, syncErrorMessage == nil, syncTask == nil else { return false }
        return Date().timeIntervalSince(lastSyncedAt) < Self.recentSyncInterval
    }

    /// Waits for the opening sync, unless the user continues with the saved budget.
    private func awaitOpeningSync() async {
        guard let task = beginBudgetSync() else { return }
        openingSyncWaits += 1
        let wait = openingSyncWaits
        await withCheckedContinuation { continuation in
            openingSyncWait = continuation
            isAwaitingOpeningSync = true
            Task {
                _ = await task.value
                // A later wait may have replaced this one after Continue offline.
                if wait == openingSyncWaits { finishOpeningSyncWait() }
            }
        }
    }

    /// Shows the saved budget now. The sync continues in the background and
    /// refreshes the view when it finishes, as it does after an edit.
    func continueOffline() { finishOpeningSyncWait() }

    private func finishOpeningSyncWait() {
        isAwaitingOpeningSync = false
        openingSyncWait?.resume()
        openingSyncWait = nil
    }

    private func finishOperation() {
        isBusy = false
        isOpeningBudget = false
        if isAppActive && needsForegroundSync { Task { await activate() } }
    }

    @discardableResult
    private func beginBudgetSync() -> Task<Bool, Never>? {
        guard canSyncBudget, !writesBlocked else { return nil }
        syncRequested = true
        syncStatus = "Syncing with server…"
        if let syncTask { return syncTask }
        isSyncingBudget = true
        syncErrorMessage = nil
        let generation = budgetGeneration
        let task = Task { await drainBudgetSync(generation: generation) }
        syncTask = task
        return task
    }

    private func drainBudgetSync(generation: Int) async -> Bool {
        var succeeded = true
        while syncRequested && generation == budgetGeneration {
            syncRequested = false
            do {
                _ = try await client().call(EngineOperation.sync.rawValue)
                lastSyncedAt = Date()
                syncErrorMessage = nil
            } catch {
                succeeded = false
                syncErrorMessage = "Your changes are saved on this device. \(error.localizedDescription)"
            }
            // Sync can receive changes even when a later step fails. Do not
            // erase a local save error or overwrite an editor's draft.
            do { try await load() }
            catch {
                succeeded = false
                let message = "The latest view could not load. Refresh to try again. \(error.localizedDescription)"
                syncErrorMessage = [syncErrorMessage, message].compactMap { $0 }.joined(separator: "\n")
            }
            // Never spin on an unavailable server. Retry on the next edit,
            // foreground entry, or explicit Sync now.
            if !succeeded { break }
        }
        syncTask = nil
        isSyncingBudget = false
        syncStatus = succeeded ? "Synced with server" : "Sync needs attention"
        return succeeded
    }

    private func resetBudgetSyncState() {
        refreshNotice = nil
        budgetGeneration += 1
        pendingEdits = []
        syncRequested = false
        syncErrorMessage = nil
        lastSyncedAt = nil
        syncStatus = "On this device"
    }
}

// MARK: - Refreshing budget data

extension AppModel {
    func refresh(_ parts: Set<BudgetPart> = BudgetPart.all) async {
        guard !isBusy else { return }
        isBusy = true
        defer { finishOperation() }
        do { try await load(parts); errorMessage = nil }
        catch { errorMessage = error.localizedDescription }
    }

    /// Explicit pulls check the server. Internal refreshes still read only the local database.
    func pullToRefresh() async {
        guard !isBusy else { return }
        refreshNotice = nil
        if canSyncBudget && !writesBlocked {
            let generation = budgetGeneration
            if let task = beginBudgetSync(), await task.value, generation == budgetGeneration {
                refreshNotice = "Budget synced just now"
            }
        } else {
            await refresh()
            if errorMessage == nil { refreshNotice = "Reloaded on this device" }
        }
    }

    func refreshAccounts(accountID: String? = nil) async {
        guard !isBusy else { return }
        let accounts = overview?.accounts.filter { $0.canSyncBank && (accountID == nil || $0.id == accountID) } ?? []
        guard !accounts.isEmpty, !writesBlocked else { await pullToRefresh(); return }
        isBusy = true
        syncingAccountIDs = Set(accounts.map(\.id))
        bankSyncAccountID = accountID
        bankSyncResult = nil
        bankSyncErrorMessage = nil
        errorMessage = nil
        defer { syncingAccountIDs = []; finishOperation() }
        // Like Actual, sync the budget first so imports can match transactions
        // that other devices already imported, instead of duplicating them.
        if let budgetSync = beginBudgetSync(), await !budgetSync.value || writesBlocked {
            bankSyncErrorMessage = "Your budget must sync before a bank refresh, so imports are not duplicated. Check your connection and try again."
            return
        }
        do {
            let arguments: [String: JSONValue] = accountID.map { ["accountId": .string($0)] } ?? [:]
            bankSyncResult = try await client().call("syncAccounts", arguments: arguments, as: BankSyncResult.self)
            // Even a partial refresh can save imports and connection status locally.
            if bankSyncResult?.accounts.isEmpty == false { syncStatus = "Saved on this device" }
        } catch { bankSyncErrorMessage = error.localizedDescription }
        // A failure may follow successful imports. Always reload the saved state.
        do { try await load() }
        catch { errorMessage = "The latest view could not load. Refresh to try again. \(error.localizedDescription)" }
        if bankSyncResult?.accounts.isEmpty == false { beginBudgetSync() }
    }

    /// Bank refresh results and reconciliation belong to the open budget.
    private func resetOpenBudget() {
        clearBudget()
        clearAccountState()
        resetBudgetSyncState()
    }

    private func clearAccountState() {
        bankSyncResult = nil
        bankSyncErrorMessage = nil
        bankSyncAccountID = nil
        reconciliation = nil
    }
}

// MARK: - Operations and optimistic edits

extension AppModel {
    @discardableResult
    func perform(_ operation: EngineOperation, arguments: [String: JSONValue] = [:], result: ((Data) -> Void)? = nil) async -> Bool {
        guard !isBusy else { return false }
        if operation.effect != .switchBudget, let warning = overview?.syncWarning {
            errorMessage = warning.message
            return false
        }
        isBusy = true
        errorMessage = nil
        defer { finishOperation() }
        let switchesBudget = operation.effect == .switchBudget
        let isEdit = operation.effect == .edit
        if operation.effect == .sync {
            guard let task = beginBudgetSync() else {
                errorMessage = "This budget is local only. Open a synced budget to synchronize."
                return false
            }
            return await task.value
        }
        if switchesBudget {
            isOpeningBudget = true
            _ = await syncTask?.value
        }
        do {
            let data = try await client().call(operation.rawValue, arguments: arguments)
            result?(data)
            if switchesBudget {
                clearAccountState()
                resetBudgetSyncState()
            }
            if isEdit { syncStatus = "Saved on this device" }
            let parts = operation.reloadParts
            if parts == [.month] { budgetChanged = true }
            do { try await load(parts) }
            catch {
                if switchesBudget { clearBudget() }
                // The write succeeded. Do not invite a duplicate transaction by reporting it as unsaved.
                let action = switchesBudget ? "Budget opened" : "Saved"
                errorMessage = "\(action), but the latest view could not load. Refresh to try again. \(error.localizedDescription)"
            }
            if switchesBudget { await awaitOpeningSync() }
            else if isEdit { beginBudgetSync() }
            return true
        } catch {
            let operationError = error.localizedDescription
            if switchesBudget {
                // The bridge restores the previous budget before failing. Keep
                // the sheet and its draft alive while reloading that budget.
                // isBusy prevents writes until the engine state is confirmed.
                do { try await load() }
                catch { resetOpenBudget() }
            }
            errorMessage = operationError
            return false
        }
    }

    /// Saves a transaction edit, showing it right away as Actual's mobile app does,
    /// without blocking other edits. If the engine rejects it, the change is undone
    /// and the error shown.
    @discardableResult
    func edit(_ operation: EngineOperation, arguments: [String: JSONValue], showing change: TransactionChange,
              onLocalSave: () -> Void = {}) async -> Bool {
        guard !isBusy else { return false }
        if let warning = overview?.syncWarning {
            errorMessage = warning.message
            return false
        }
        errorMessage = nil
        let generation = budgetGeneration
        editCount += 1
        let id = editCount
        pendingEdits.append((id, change))
        showPendingEdits()
        // A saved transaction shows how it changed its categories' balances in its month.
        var feedbackMonth: String?
        if case .save(let saved) = change { feedbackMonth = String(saved.date.prefix(7)) }
        let balancesBefore = await balances(in: feedbackMonth)
        // Until the reload that includes it, or until it fails.
        defer {
            if generation == budgetGeneration {
                pendingEdits.removeAll { $0.id == id }
                showPendingEdits()
            }
        }
        do { _ = try await client().call(operation.rawValue, arguments: arguments) }
        catch {
            guard generation == budgetGeneration else { return false }
            errorMessage = error.localizedDescription
            pendingEdits.removeAll { $0.id == id }
            showPendingEdits()
            // The shown register may be out of date, which is often why an edit fails.
            try? await load([.overview, .register])
            return false
        }
        guard generation == budgetGeneration else { return true }
        onLocalSave()
        syncStatus = "Saved on this device"
        if let balancesBefore, let balancesAfter = await balances(in: feedbackMonth), generation == budgetGeneration {
            let changes = CategoryBalanceChange.changes(from: balancesBefore, to: balancesAfter)
            if !changes.isEmpty { balanceFeedback = BalanceFeedback(changes: changes) }
        }
        do { try await load(operation.reloadParts) }
        catch {
            // The write succeeded. Do not invite a duplicate transaction by reporting it as unsaved.
            errorMessage = "Saved, but the latest view could not load. Refresh to try again. \(error.localizedDescription)"
        }
        beginBudgetSync()
        return true
    }

    /// The month's category balances, or nil without a month or if they could not load.
    func balances(in month: String?) async -> BudgetMonth? {
        guard let month else { return nil }
        return try? await client().call("budgetMonth", arguments: ["month": .string(month)], as: BudgetMonth.self)
    }

    /// Accept that another device's discarded changes may show different
    /// values here, as Actual does, and resume edits and sync.
    func acknowledgeSyncWarning() async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { finishOperation() }
        do {
            _ = try await client().call("acknowledgeSyncWarning")
            try await load([.overview])
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        beginBudgetSync()
    }
}

// MARK: - Budget and server lifecycle

extension AppModel {
    func openBudget(_ id: String) async {
        guard !isBusy else { return }
        _ = await perform(.open, arguments: ["id": .string(id)])
    }

    /// The server's sign-in methods, or nil after reporting why they could not load.
    func loginOptions(url: String) async -> LoginOptions? {
        guard !isBusy else { return nil }
        isBusy = true
        defer { finishOperation() }
        do {
            let options = try await client().call("loginMethods", arguments: ["url": .string(url)], as: LoginOptions.self)
            errorMessage = nil
            return options
        } catch { errorMessage = error.localizedDescription; return nil }
    }

    @discardableResult
    func connect(url: String, password: String) async -> Bool {
        await connect { engine in
            try await engine.call(
                "connect", arguments: ["url": .string(url), "password": .string(password)], as: BudgetListing.self)
        }
    }

    /// Signs in through the server's OpenID provider. `authenticate` shows the
    /// provider's page and returns the address it finishes on, or nil if cancelled.
    /// Actual asks for the server password only before its first OpenID sign-in.
    @discardableResult
    func connectWithOpenID(
        url: String, password: String, authenticate: (URL) async throws -> URL?
    ) async -> Bool {
        await connect { engine in
            let start = try await engine.call("openIdSignIn", arguments: [
                "url": .string(url), "password": .string(password), "returnUrl": .string(OpenIDCallback.returnURL),
            ], as: OpenIDStart.self)
            guard let provider = URL(string: start.url), ["https", "http"].contains(provider.scheme?.lowercased() ?? "")
            else { throw EngineFailure("Your server returned an invalid sign-in address.") }
            guard let callback = try await authenticate(provider) else { return nil }
            guard let token = OpenIDCallback.token(from: callback)
            else { throw EngineFailure("OpenID sign-in did not finish. Try again.") }
            return try await engine.call(
                "connect", arguments: ["url": .string(url), "token": .string(token)], as: BudgetListing.self)
        }
    }

    /// Signs in and lists the server's budgets. `signIn` returns nil if the person cancels.
    private func connect(_ signIn: (EngineClient) async throws -> BudgetListing?) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { finishOperation() }
        _ = await syncTask?.value
        let previousBudgets = serverBudgets
        serverBudgets = []
        do {
            guard let listing = try await signIn(client()) else {
                serverBudgets = previousBudgets
                errorMessage = nil
                return false
            }
            serverBudgets = listing.budgets
            errorMessage = nil
            syncStatus = "Connected to server"
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func moveMonth(_ offset: Int) async {
        guard !isBusy, let newMonth = Calendar(identifier: .gregorian).date(byAdding: .month, value: offset, to: selectedMonth) else { return }
        let previousMonth = selectedMonth
        selectedMonth = newMonth
        await refresh([.month])
        if budget?.month != month { selectedMonth = previousMonth }
    }

    func closeBudget() async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { finishOperation() }
        _ = await syncTask?.value
        do {
            _ = try await client().call("close")
            // The engine is closed even if the subsequent budget listing fails.
            resetOpenBudget()
            do {
                localBudgets = try await client().call("bootstrap", as: Bootstrap.self).budgets
                errorMessage = nil
            } catch {
                errorMessage = "Budget closed, but saved budgets could not be loaded. Tap Try again to reload them. \(error.localizedDescription)"
            }
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    /// Removes a budget's copy on this device, as Actual's "Delete file locally"
    /// does. A server budget stays on the server and can be downloaded again.
    @discardableResult
    func deleteBudget(_ id: String) async -> Bool {
        guard !isBusy, !isBudgetOpen else { return false }
        isBusy = true
        defer { finishOperation() }
        _ = await syncTask?.value
        do {
            let listing = try await client().call("deleteBudget", arguments: ["id": .string(id)], as: BudgetListing.self)
            // The engine closes a budget that is open without a loaded view.
            resetOpenBudget()
            localBudgets = listing.budgets
            errorMessage = nil
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }
}
