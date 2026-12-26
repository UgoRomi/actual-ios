/// Parts of the open budget. Each loads separately, so a change reloads only what it affects.
enum BudgetPart: CaseIterable, Sendable {
    case overview, month, register
    static let all = Set(allCases)
}

/// Commands sent through AppModel.perform and AppModel.edit. Raw values are bridge method names.
/// Reads, bank refresh and session management have their own request paths.
enum EngineOperation: String, CaseIterable, Sendable {
    case open, download, demo, sync
    case categorizeTransaction, saveTransaction, saveSplit, deleteTransaction, duplicateTransaction, setCleared, unlockTransaction
    case createReconciliationTransaction, finishReconciliation
    case budget, saveTargets, applyTargets, budgetAction, commitImport, saveReportWidget
    case createCategoryGroup, updateCategoryGroup, deleteCategoryGroup, moveCategoryGroup
    case createCategory, updateCategory, deleteCategory, moveCategory, saveNotes
    case createAccount, updateAccount, closeAccount, reopenAccount
    case renamePayee, deletePayees, mergePayees, setPayeeLearning, setPayeeFavorite, savePreference
    case saveRule, deleteRule, deleteRules, applyRule
    case discoverTags, createTag, updateTag, deleteTag
    case linkScheduleTransactions, saveSchedule, deleteSchedule, skipSchedule, postSchedule, completeSchedule

    enum Effect: Equatable, Sendable {
        case switchBudget, sync, edit
    }

    var effect: Effect {
        switch self {
        case .open, .download, .demo: .switchBudget
        case .sync: .sync
        default: .edit
        }
    }

    /// Successful writes reload the whole budget unless their impact is limited.
    var reloadParts: Set<BudgetPart> {
        switch self {
        case .budget, .saveTargets, .applyTargets, .budgetAction: [.month]
        case .setCleared, .unlockTransaction, .finishReconciliation: [.overview, .register]
        // Reports reload with the new revision even when no budget data changed.
        case .saveReportWidget: []
        default: BudgetPart.all
        }
    }
}
