import SwiftUI

struct BudgetView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedCategory: BudgetCategory?
    @State private var confirmOverwrite = false
    @State private var pendingMonthAction: BudgetAction?
    @State private var showsSummary = false
    @State private var route: BudgetRoute?
    @State private var managedGroup: CategoryGroup?
    @State private var managedCategory: String?
    @State private var addingGroup = false
    @State private var editingMonthNotes = false
    /// Like Actual's "Show hidden categories", remembered on this device.
    @AppStorage("budget.showHiddenCategories") private var showsHidden = false
    @State private var filter = BudgetFilter.all
    @State private var layout = BudgetLayout.stacked
    /// Fits most amounts; longer ones shrink to fit.
    @ScaledMetric(relativeTo: .subheadline) private var amountWidth: CGFloat = 80
    /// Room around a balance for its colored background.
    private static let balanceInset: CGFloat = 6

    var body: some View {
        NavigationStack {
            Group {
                if layout == .split { splitLayout } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            overviewContent
                            if let budget = model.budget {
                                categoriesContent(budget)
                                SyncFooter()
                            }
                        }.padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: 760).frame(maxWidth: .infinity)
                    }
                    .refreshable { await model.pullToRefresh() }
                }
            }
            .onGeometryChange(for: BudgetLayout.self) { BudgetLayout(width: $0.size.width) } action: { layout = $0 }
            .background(ActualTheme.background)
            .navigationTitle("Budget")
            // Keeps the large title on the same row as the toolbar buttons.
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                if let id = model.overview?.cloudFileId {
                    ToolbarItem(placement: .topBarTrailing) { AskActualButton(budget: id).id(id) }
                }
                ToolbarItem(placement: .topBarTrailing) { monthMenu }
                ToolbarItem(placement: .topBarTrailing) { SettingsButton() }
            }
            .sheet(item: $selectedCategory) { category in BudgetEditor(category: category, month: model.month) }
            .sheet(isPresented: $showsSummary) { EnvelopeSummarySheet(month: model.month, monthDate: model.selectedMonth) }
            .sheet(item: $route) { route in BudgetRouteSheet(route: route, month: model.month) }
            .sheet(item: $managedGroup) { group in GroupManageSheet(groupID: group.id) }
            .sheet(isPresented: $managedCategory.isPresent) {
                if let managedCategory { CategoryManageSheet(categoryID: managedCategory) }
            }
            .sheet(isPresented: $addingGroup) {
                NameSheet(title: "New Category Group", action: "Add") { name in
                    await model.perform(.createCategoryGroup, arguments: ["name": .string(name)])
                }
            }
            .sheet(isPresented: $editingMonthNotes) {
                NotesSheet(id: "budget-\(model.month)",
                           title: model.selectedMonth.formatted(.dateTime.month(.wide).year()),
                           initial: model.budget?.notes ?? "")
            }
            .confirmationDialog(pendingMonthAction.map(Self.confirmationTitle) ?? "", isPresented: $pendingMonthAction.isPresent, titleVisibility: .visible, presenting: pendingMonthAction) { action in
                Button(Self.actionTitle(action), role: .destructive) {
                    Task { await model.budgetAction(action, month: model.month) }
                }
            } message: { _ in
                Text("This replaces what every category has budgeted for \(model.selectedMonth.formatted(.dateTime.month(.wide).year())).")
            }
            .confirmationDialog("Overwrite this month’s budget with targets?", isPresented: $confirmOverwrite, titleVisibility: .visible) {
                Button("Overwrite with Targets", role: .destructive) { Task { await model.applyTargets(month: model.month, overwrite: true) } }
            } message: {
                Text("Every category with targets gets the amount they ask for, replacing what is budgeted now.")
            }
            .alert("Targets", isPresented: Binding(get: { model.targetsMessage != nil }, set: { if !$0 { model.targetsMessage = nil } })) {
                Button("OK") {}
            } message: {
                Text(model.targetsMessage ?? "")
            }
        }
    }

    /// The month, where it stands, and what needs attention.
    @ViewBuilder private var overviewContent: some View {
        monthControl
        if let error = model.errorMessage { ErrorNotice(message: error) { Task { await model.refresh() } } }
        if let budget = model.budget {
            if budget.budgetType == .envelope {
                Button { showsSummary = true } label: { summary(budget) }
                    .buttonStyle(.plain).disabled(model.isBusy)
                    .accessibilityHint("Show how To Budget adds up, and move money")
                    .accessibilityIdentifier("budget.summary")
            } else { summary(budget).accessibilityIdentifier("budget.summary") }
            BudgetBanners(budget: budget) { route = $0 }
            if !budget.groups.isEmpty { filterBar(budget) }
        }
    }

    @ViewBuilder private func categoriesContent(_ budget: BudgetMonth) -> some View {
        if budget.groups.isEmpty {
            ContentUnavailableView {
                Label("No categories yet", systemImage: "tray")
            } description: {
                Text("Add a category group to start planning your money.")
            } actions: {
                Button("Add Category Group") { addingGroup = true }.buttonStyle(.glass).disabled(model.writesBlocked)
            }
        } else {
            categoryList(budget.expenseGroups(filter, showingHidden: showsHidden))
            // Income, as Actual's mobile budget lists it after expenses.
            if filter == .all { incomeList(budget) }
        }
    }

    /// On a wide screen, the month stays in view beside every category, which also show what they spent,
    /// as in Actual's desktop budget.
    private var splitLayout: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    overviewContent
                    SyncFooter()
                }.padding(.leading, 20).padding(.trailing, 8).padding(.vertical, 12)
            }
            .frame(width: 340)
            .scrollBounceBehavior(.basedOnSize)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let budget = model.budget { categoriesContent(budget) }
                }.padding(.leading, 12).padding(.trailing, 20).padding(.vertical, 12)
            }
            .refreshable { await model.pullToRefresh() }
        }
    }

    /// Actual's budget month menu: set every category's budget, then targets.
    private var monthMenu: some View {
        Menu("Month actions", systemImage: "ellipsis.circle") {
            Section {
                ForEach([BudgetAction.copyLastMonth, .setZero, .setAverage(months: 3), .setAverage(months: 6),
                         .setAverage(months: 12)], id: \.name) { action in
                    Button(Self.actionTitle(action), systemImage: Self.actionImage(action)) { pendingMonthAction = action }
                }
            }
            Section("Targets") { targetsItems }
            Section {
                Button("Month Notes", systemImage: "note.text") { editingMonthNotes = true }
                Button("Add Category Group", systemImage: "folder.badge.plus") { addingGroup = true }
                Toggle(isOn: $showsHidden) { Label("Show Hidden Categories", systemImage: "eye") }
            }
        }
        .disabled(model.isBusy || model.writesBlocked || model.budget == nil)
    }

    static func actionTitle(_ action: BudgetAction) -> String {
        switch action {
        case .copyLastMonth: "Copy Last Month’s Budget"
        case .setZero: "Set Budgets to Zero"
        case .setAverage(12): "Set Budgets to Yearly Average"
        case .setAverage(let months): "Set Budgets to \(months)-Month Average"
        default: action.name
        }
    }

    private static func actionImage(_ action: BudgetAction) -> String {
        switch action {
        case .copyLastMonth: "doc.on.doc"
        case .setZero: "0.circle"
        default: "chart.line.flattrend.xyaxis"
        }
    }

    private static func confirmationTitle(_ action: BudgetAction) -> String {
        switch action {
        case .copyLastMonth: "Copy last month’s budget?"
        case .setZero: "Set every budget to zero?"
        default: "\(actionTitle(action))?"
        }
    }

    /// Actual's budget month menu actions for targets.
    @ViewBuilder private var targetsItems: some View {
            Button {
                Task { await model.applyTargets(month: model.month) }
            } label: {
                Label("Apply Targets", systemImage: "wand.and.stars")
                Text("Budget categories that have nothing budgeted yet")
            }
            Button(role: .destructive) { confirmOverwrite = true } label: {
                Label("Overwrite with Targets", systemImage: "arrow.clockwise")
                Text("Replace what every category with targets has budgeted")
            }
    }

    private var monthControl: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.selectedMonth, format: .dateTime.month(.wide).year()).font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(model.overview?.budgetName ?? "Actual")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button("Previous month", systemImage: "chevron.left") { Task { await model.moveMonth(-1) } }
                Button("Next month", systemImage: "chevron.right") { Task { await model.moveMonth(1) } }
            }.labelStyle(.iconOnly).buttonStyle(.glass).disabled(model.isBusy)
        }
    }

    private func summary(_ budget: BudgetMonth) -> some View {
        let headline = budget.headline
        // A tinted card when the month needs attention, so it reads at a glance; the theme's card once it balances.
        let (fill, text): (AnyShapeStyle, Color) = switch headline.state {
        case .surplus: (ActualTheme.positiveCard, .white)
        case .balanced: (ActualTheme.card, ActualTheme.onCard)
        case .deficit: (ActualTheme.negativeCard, .white)
        }
        let title = Label(headline.title, systemImage: headline.systemImage)
            .font(.subheadline.weight(.medium)).foregroundStyle(text.opacity(0.85))
            .contentTransition(.symbolEffect(.replace))
        let amount = Text(headline.amountText(currency: model.currency))
            .font(.system(.title, design: .rounded, weight: .bold)).monospacedDigit()
            .foregroundStyle(text).contentTransition(.numericText(value: Double(headline.amount)))
        return VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) { title; Spacer(minLength: 0); amount }
                VStack(alignment: .leading, spacing: 2) { title; amount.fixedSize(horizontal: false, vertical: true) }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    summaryValue("Budgeted", budget.totalBudgeted, text)
                    Spacer(minLength: 0)
                    summaryValue("Spent", budget.totalSpent, text)
                }
                VStack(alignment: .leading, spacing: 4) {
                    summaryValue("Budgeted", budget.totalBudgeted, text)
                    summaryValue("Spent", budget.totalSpent, text)
                }
            }
            if let hint = headline.hint {
                Label(hint, systemImage: "chevron.right")
                    .labelStyle(TrailingIconLabelStyle())
                    .font(.footnote.weight(.semibold)).foregroundStyle(text.opacity(0.85))
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(fill, in: RoundedRectangle(cornerRadius: 22))
        .animation(.snappy, value: headline.state)
        .animation(.snappy, value: headline.amount)
        // Felt when budgeting changes the state, not when moving between months.
        .sensoryFeedback(trigger: [budget.month: headline.state]) { old, new in
            guard old.keys == new.keys else { return nil }
            return switch new[budget.month] {
            case .balanced: .success
            case .deficit: .warning
            default: nil
            }
        }
    }

    private func summaryValue(_ label: String, _ value: Int, _ text: Color) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(text.opacity(0.75))
            Text(Money.formatted(value, currency: model.currency)).fontWeight(.semibold).monospacedDigit().foregroundStyle(text)
        }.font(.subheadline).accessibilityElement(children: .combine)
    }

    /// Quick filters, with how many categories each shows. Underfunded appears once targets set
    /// goals other than long-term ones.
    private func filterBar(_ budget: BudgetMonth) -> some View {
        let hasGoals = budget.categories.contains { !$0.isIncome && !$0.longGoal && $0.goal != nil }
        return ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(BudgetFilter.allCases.filter { $0 != .underfunded || hasGoals || filter == $0 }) { option in
                    filterChip(option, count: budget.count(option, showingHidden: showsHidden))
                }
            }
        }
        .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        // Scrolls to the screen edges while lining up with the content.
        .contentMargins(.horizontal, 16, for: .scrollContent).padding(.horizontal, -16)
    }

    private func filterChip(_ option: BudgetFilter, count: Int) -> some View {
        FilterChip(title: option.title, count: option == .all ? nil : count,
                   tint: option == .overspent ? ActualTheme.negative : ActualTheme.warning,
                   isSelected: filter == option,
                   countLabel: option == .all ? nil : Text("^[\(count) category](inflect: true)")) {
            withAnimation(.snappy) { filter = option }
        }
    }

    @ViewBuilder
    private func categoryList(_ groups: [CategoryGroup]) -> some View {
        if groups.isEmpty, filter != .all {
            ContentUnavailableView {
                Label(filter == .overspent ? "No overspent categories" : "No underfunded categories", systemImage: "checkmark.circle")
            } description: {
                Text(filter == .overspent ? "Every category has money left this month." : "Every category has what its targets ask for this month.")
            } actions: {
                Button("Show All Categories") { withAnimation(.snappy) { filter = .all } }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if !dynamicTypeSize.isAccessibilitySize {
                    columns { Spacer(minLength: 0) } budgeted: { Text("Budgeted") } spent: { Text("Spent") } balance: {
                        Text("Balance").padding(.horizontal, Self.balanceInset)
                    }
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16)
                    .accessibilityHidden(true)
                }
                ForEach(groups) { group in
                    categorySection(group) { categoryButton($0) }
                }
            }
        }
    }

    private func categorySection<Row: View>(_ group: CategoryGroup,
                                            @ViewBuilder row: @escaping (BudgetCategory) -> Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            groupHeader(group)
            VStack(spacing: 0) {
                ForEach(group.categories) { category in
                    if category.id != group.categories.first?.id { Divider().padding(.leading, 16) }
                    row(category)
                }
            }.background(ActualTheme.surface, in: RoundedRectangle(cornerRadius: 20))
        }.padding(.bottom, 12)
    }

    /// Income groups, received this month, and in tracking budgets what was budgeted.
    @ViewBuilder
    private func incomeList(_ budget: BudgetMonth) -> some View {
        ForEach(budget.groups(showingHidden: showsHidden).filter(\.isIncome)) { group in
            categorySection(group) { category in
                categoryControl(category) {
                    // Envelope budgets do not budget income.
                    if budget.budgetType == .tracking { selectedCategory = category }
                    else { managedCategory = category.id }
                } label: { incomeRow(category) }
            }
        }
    }

    private func incomeRow(_ category: BudgetCategory) -> some View {
        columns {
            Text(category.name).lineLimit(2)
        } budgeted: {
            if model.budget?.budgetType == .tracking {
                amount(category.budgeted).font(.subheadline).foregroundStyle(.secondary)
            }
        } spent: {
            // Received shows as the balance.
            EmptyView()
        } balance: {
            amount(category.spent).font(.subheadline.weight(.semibold)).foregroundStyle(ActualTheme.positive)
                .padding(.horizontal, Self.balanceInset)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(category.name), received \(Money.formatted(category.spent, currency: model.currency))")
    }

    /// Where there is room, rows also show what was spent, as Actual's desktop budget does.
    private var showsSpent: Bool { layout != .stacked && !dynamicTypeSize.isAccessibilitySize }
    private var columnWidth: CGFloat { showsSpent ? amountWidth * 1.3 : amountWidth }

    /// A name, then budgeted, spent where there is room, and balance amounts,
    /// in columns that line up across group headers and rows.
    private func columns<Name: View, Budgeted: View, Spent: View, Balance: View>(
        @ViewBuilder name: () -> Name, @ViewBuilder budgeted: () -> Budgeted,
        @ViewBuilder spent: () -> Spent, @ViewBuilder balance: () -> Balance
    ) -> some View {
        HStack(spacing: 8) {
            name().frame(maxWidth: .infinity, alignment: .leading)
            budgeted().frame(width: columnWidth, alignment: .trailing)
            if showsSpent { spent().frame(width: columnWidth, alignment: .trailing) }
            balance().frame(width: columnWidth + 2 * Self.balanceInset, alignment: .trailing)
        }
    }

    private func amount(_ value: Int) -> some View {
        Text(Money.formatted(value, currency: model.currency))
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
    }

    /// Actual's totals for the whole group, whatever the filter shows.
    /// As in Actual's mobile budget, tapping the group opens its menu.
    private func groupHeader(_ group: CategoryGroup) -> some View {
        let budgeted = Money.formatted(group.budgeted, currency: model.currency)
        let balance = Money.formatted(group.balance, currency: model.currency)
        let name = HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                Text(group.name).lineLimit(2)
                if filter != .all { Text("Whole group").font(.caption).foregroundStyle(.secondary) }
            }
            if group.hidden { Image(systemName: "eye.slash").font(.caption).foregroundStyle(.secondary) }
            Image(systemName: "chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
        }
        return Button { managedGroup = group } label: { Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    name.font(.headline)
                    Text("Budgeted \(budgeted) · Balance \(balance)").font(.subheadline).foregroundStyle(.secondary)
                }
            } else {
                columns { name.font(.headline) } budgeted: { amount(group.budgeted) } spent: {
                    // Income rows show what was received as their balance.
                    if !group.isIncome { amount(group.spent) }
                } balance: {
                    amount(group.balance).padding(.horizontal, Self.balanceInset)
                }
                .font(.subheadline.weight(.semibold))
            }
        }.contentShape(Rectangle()) }
        .buttonStyle(.plain).disabled(model.isBusy)
        .contextMenu {
            Button("Edit Group", systemImage: "pencil") { managedGroup = group }
            // As in Actual, the income group cannot be hidden.
            if !group.isIncome {
                Button(group.hidden ? "Show" : "Hide", systemImage: group.hidden ? "eye" : "eye.slash") {
                    Task { await model.perform(.updateCategoryGroup, arguments: ["id": .string(group.id), "hidden": .bool(!group.hidden)]) }
                }
            }
        }
        .disabled(model.writesBlocked)
        .padding(.horizontal, 16)
        .opacity(group.hidden ? 0.6 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.name)\(group.hidden ? ", hidden" : "")\(filter == .all ? "" : ", whole group"), Budgeted \(budgeted), Balance \(balance)")
        .accessibilityHint("Group options")
        .accessibilityIdentifier("group-header")
        .accessibilityAddTraits([.isHeader, .isButton])
    }

    private func categoryButton(_ category: BudgetCategory) -> some View {
        let status = TargetStatus(category)
        let label: [String?] = [
            category.name, category.hidden ? "hidden" : nil, category.hasTargets ? "Has targets" : nil,
            "Budgeted \(Money.formatted(category.budgeted, currency: model.currency))",
            "Balance \(Money.formatted(category.balance, currency: model.currency))",
            status.label(currency: model.currency),
        ]
        return categoryControl(category) { selectedCategory = category } label: {
            categoryRow(category, status: status)
        }
        .accessibilityLabel(label.compactMap(\.self).joined(separator: ", "))
        .accessibilityHint("Edit budgeted amount")
    }

    private func categoryControl<Label: View>(_ category: BudgetCategory, action: @escaping () -> Void,
                                              @ViewBuilder label: () -> Label) -> some View {
        Button(action: action, label: label)
            .buttonStyle(.plain).disabled(model.isBusy)
            .hoverEffect(.highlight)
            .opacity(category.hidden ? 0.5 : 1)
            .contextMenu {
                if !model.writesBlocked {
                    Button("Edit Category", systemImage: "pencil") { managedCategory = category.id }
                    visibilityButton(category)
                }
            }
    }

    /// Actual's Hide and Show category menu item, which a hidden group's categories do not offer.
    /// Hidden categories keep their budgets and transactions.
    @ViewBuilder
    private func visibilityButton(_ category: BudgetCategory) -> some View {
        let group = model.budget?.groups.first { $0.categories.contains { $0.id == category.id } }
        if group?.hidden != true {
            Button(category.hidden ? "Show" : "Hide", systemImage: category.hidden ? "eye" : "eye.slash") {
                Task { await model.perform(.updateCategory, arguments: ["id": .string(category.id), "hidden": .bool(!category.hidden)]) }
            }
        }
    }

    private func categoryRow(_ category: BudgetCategory, status: TargetStatus) -> some View {
        let name = HStack(spacing: 4) {
            Text(category.name).lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            if category.hasTargets { Image(systemName: "target").font(.caption).foregroundStyle(.secondary) }
        }
        let balance = amount(category.balance)
            .font(.subheadline.weight(.semibold)).foregroundStyle(status.balanceColor)
            .padding(.horizontal, Self.balanceInset).padding(.vertical, 3)
            .background(status.balanceColor.opacity(status.highlightsBalance ? 0.14 : 0), in: Capsule())
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    name
                    HStack(alignment: .firstTextBaseline) {
                        Text("Budgeted \(Money.formatted(category.budgeted, currency: model.currency))").foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        balance
                    }.font(.subheadline)
                }
            } else {
                columns { name } budgeted: { amount(category.budgeted).font(.subheadline).foregroundStyle(.secondary) } spent: {
                    amount(category.spent).font(.subheadline).foregroundStyle(.secondary)
                } balance: { balance }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// How much room the budget has: a stacked phone layout, a wider column that also shows spending,
/// or the month beside its categories.
private enum BudgetLayout: Equatable {
    case stacked, wide, split
    init(width: CGFloat) { self = width >= 960 ? .split : width >= 640 ? .wide : .stacked }
}

/// A category's funding against its goal, colored like Actual's balance:
/// overspent in red, then underfunded in orange and funded in green when targets set a goal.
@MainActor
struct TargetStatus {
    let category: BudgetCategory
    init(_ category: BudgetCategory) { self.category = category }

    var isUnderfunded: Bool { (category.goalDifference ?? 0) < 0 }
    var balanceColor: Color {
        if category.balance < 0 { return ActualTheme.negative }
        guard category.goal != nil else { return .primary }
        return isUnderfunded ? ActualTheme.warning : ActualTheme.positive
    }
    /// Whether the balance has a status color, which rows set on a tinted background.
    var highlightsBalance: Bool { category.balance < 0 || category.goal != nil }
    var labelColor: Color { category.balance >= 0 && isUnderfunded ? ActualTheme.warning : .secondary }

    func label(currency: String) -> String {
        if category.balance < 0 { return "Overspent" }
        guard let difference = category.goalDifference else { return "Available" }
        if difference == 0 { return "Fully funded" }
        let amount = Money.formatted(abs(difference), currency: currency)
        return difference > 0 ? "Overfunded (\(amount))" : "Underfunded (\(amount))"
    }
}

/// The icon after the title, as a disclosure.
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title; configuration.icon.imageScale(.small) }
    }
}
