import SwiftUI

/// Actual's schedules: upcoming bills and income, with the schedules table's actions.
struct SchedulesView: View {
    @Environment(AppModel.self) private var model
    @State private var schedules: [Schedule] = []
    @State private var loadError: String?
    @State private var search = ""
    @State private var showsCompleted = false
    @State private var editing: ScheduleEditRoute?
    @State private var deleting: Schedule?

    private var shown: [Schedule] {
        Schedule.filtered(schedules, search: search, overview: model.overview, currency: model.currency,
                          includeCompleted: showsCompleted, searchStatus: true)
    }

    var body: some View {
        NavigationStack {
            ThemedList {
                if let error = model.errorMessage ?? loadError {
                    Section { ErrorNotice(message: error) { Task { await load() } } }
                }
                if shown.isEmpty {
                    ContentUnavailableView(search.isEmpty ? "No schedules" : "No matching schedules",
                                           systemImage: "calendar.badge.clock",
                                           description: Text(search.isEmpty
                                                             ? "Add a schedule for bills and income that repeat."
                                                             : "Try a different name, payee, or amount."))
                }
                ForEach(shown) { schedule in
                    HStack {
                        Button { editing = ScheduleEditRoute(schedule: schedule) } label: { row(schedule) }
                            .buttonStyle(.plain)
                        Menu("Schedule actions", systemImage: "ellipsis.circle") { actions(schedule) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                        .disabled(model.isBusy || model.writesBlocked)
                        .contextMenu { if !model.writesBlocked { actions(schedule) } }
                        .swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = schedule }
                        }
                }
                if schedules.contains(where: \.completed) {
                    Section {
                        Toggle("Show completed schedules", isOn: $showsCompleted)
                    }
                }
                Section { SyncFooter() }.listRowBackground(Color.clear)
            }
            .navigationTitle("Schedules")
            .searchable(text: $search, prompt: "Name, payee, account, or amount")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add schedule", systemImage: "plus") { editing = ScheduleEditRoute(schedule: nil) }
                        .disabled(model.isBusy || model.writesBlocked)
                }
                ToolbarItem(placement: .topBarTrailing) { upcomingMenu }
                ToolbarItem(placement: .topBarTrailing) { SettingsButton() }
            }
            .refreshable { await model.pullToRefresh(); await load() }
            .task(id: model.dataRevision) { await load() }
            .sheet(item: $editing) { route in ScheduleEditor(schedule: route.schedule) }
            .confirmationDialog("Delete this schedule?", isPresented: $deleting.isPresent, titleVisibility: .visible,
                                presenting: deleting) { schedule in
                Button("Delete Schedule", role: .destructive) { run(.delete, schedule) }
            } message: { _ in Text("Transactions it already added stay in your accounts.") }
        }
    }

    /// Actual's upcoming length: how far ahead registers list scheduled transactions.
    private var upcomingMenu: some View {
        Menu("Upcoming", systemImage: "calendar.day.timeline.right") {
            Picker("Show upcoming transactions for", selection: Binding(
                get: { model.overview?.format?.upcomingLength ?? "7" },
                set: { value in
                    Task { await model.perform(.savePreference, arguments: ["id": .string("upcomingScheduledTransactionLength"),
                                                                 "value": .string(value)]) }
                })) {
                Text("1 day").tag("1")
                Text("1 week").tag("7")
                Text("2 weeks").tag("14")
                Text("1 month").tag("oneMonth")
                Text("End of the current month").tag("currentMonth")
            }
        }
        .disabled(model.isBusy || model.writesBlocked)
    }

    private func load() async {
        do {
            schedules = try await model.schedules()
            loadError = nil
        } catch { loadError = error.localizedDescription }
    }

    /// Actual's schedules table menu.
    @ViewBuilder private func actions(_ schedule: Schedule) -> some View {
        if schedule.status == .completed {
            Button("Restart", systemImage: "arrow.clockwise") { run(.complete(false), schedule) }
        } else {
            Button("Post Transaction", systemImage: "plus.circle") { run(.post(today: false), schedule) }
            Button("Post Transaction Today", systemImage: "calendar.badge.plus") {
                run(.post(today: true), schedule)
            }
            Button("Skip Next Date", systemImage: "forward") { run(.skip, schedule) }
            Button("Complete", systemImage: "checkmark.circle") { run(.complete(true), schedule) }
        }
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = schedule }
    }

    private func run(_ action: ScheduleAction, _ schedule: Schedule) {
        Task { await model.scheduleAction(action, id: schedule.id) }
    }

    private func row(_ schedule: Schedule) -> some View { ScheduleRow(schedule: schedule) }
}

struct ScheduleEditRoute: Identifiable {
    let id = UUID()
    let schedule: Schedule?
}

/// A schedule as Actual's schedules table lists it: name, payee and account, status and next date, amount.
struct ScheduleRow: View {
    let schedule: Schedule
    @Environment(AppModel.self) private var model

    var body: some View {
        let payeeName = schedule.payeeName(in: model.overview)
        let title = Text(schedule.name ?? payeeName ?? "Unnamed schedule").font(.body.weight(.medium))
        let detail = Text([payeeName.flatMap { $0 == schedule.name ? nil : $0 }, schedule.accountName(in: model.overview)]
            .compactMap { $0 }.joined(separator: " · "))
        let status = HStack(spacing: 6) {
            ScheduleStatusBadge(status: schedule.status)
            if let next = schedule.nextDate {
                Text(BudgetDate.display(next)).font(.caption).foregroundStyle(.secondary)
            }
            if case .recurring = schedule.date {
                Image(systemName: "repeat").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Repeats")
            }
        }
        let amount = Text(schedule.amountText(currency: model.currency)).monospacedDigit().font(.body.weight(.semibold))
            .foregroundStyle(schedule.amount.scheduled > 0 ? ActualTheme.positive : Color.primary)
        RegisterColumns(compactPadding: 4) { title } detail: { detail } notes: { status } amount: { amount } compactDetails: {
            detail.font(.caption).foregroundStyle(.secondary)
            status
        }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }
}

/// Actual's Link Schedule dialog: choose the active schedule a transaction belongs to,
/// or create one from the transaction.
struct ScheduleLinkSheet: View {
    let transaction: Transaction
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var schedules: [Schedule]?
    @State private var loadError: String?
    @State private var search = ""
    @State private var creating = false

    /// Like Actual, only schedules that are not completed.
    private var shown: [Schedule] {
        Schedule.filtered(schedules ?? [], search: search, overview: model.overview, currency: model.currency,
                          includeCompleted: false, searchStatus: false)
    }

    var body: some View {
        NavigationStack {
            ThemedList {
                if let error = model.errorMessage ?? loadError {
                    Section { ErrorNotice(message: error) { Task { await load() } } }
                }
                Section {
                    Button("Create New Schedule", systemImage: "plus") { creating = true }
                } footer: { Text("Starts from this transaction’s payee, account, amount, and date.") }
                Section("Schedules") {
                    if schedules == nil && loadError == nil {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if shown.isEmpty {
                        Text(search.isEmpty ? "No active schedules" : "No matching schedules").foregroundStyle(.secondary)
                    }
                    ForEach(shown) { schedule in
                        Button { link(schedule) } label: { ScheduleRow(schedule: schedule) }.buttonStyle(.plain)
                    }
                }
            }
            .disabled(model.isBusy || model.writesBlocked)
            .navigationTitle("Link Schedule").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Name, payee, account, or amount")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { await load() }
            // Saving the new schedule links the transaction, so both sheets close.
            .sheet(isPresented: $creating) { ScheduleEditor(schedule: nil, transaction: transaction) { dismiss() } }
        }
    }

    private func load() async {
        do { schedules = try await model.schedules(); loadError = nil }
        catch { loadError = error.localizedDescription }
    }

    private func link(_ schedule: Schedule) {
        Task {
            let linked = await model.perform(.linkScheduleTransactions, arguments: [
                "id": .string(schedule.id), "transactionIds": .array([.string(transaction.id)]),
            ])
            if linked { dismiss() }
        }
    }
}

/// A schedule's status, colored as Actual's status badges.
struct ScheduleStatusBadge: View {
    let status: Schedule.Status

    var body: some View {
        let color: Color = switch status {
        case .missed: ActualTheme.negative
        case .due: ActualTheme.warning
        case .upcoming: ActualTheme.accent
        case .paid: ActualTheme.positive
        case .completed, .scheduled: .secondary
        }
        Text(status.label).font(.caption2.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(color).background(color.opacity(0.12), in: Capsule())
    }
}
