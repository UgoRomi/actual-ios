# Actual Native iPhone UX audit

26 December 2026 · App 1.1 at `566561b` · Actual 26.12.0

This audit records the original flows and screenshots. See [the implementation notes](validation.md#ux-audit-follow-up) for changes made afterward.

**Clarify filtered balances first, then protect transaction drafts and speed up categorization.** The most consequential failure is a save that appears to work and then rolls back. The clearest everyday time saving is removing repeated editor visits when cleaning up imports.

Priority reflects likely frequency, consequence and effort to recover. These are expert judgments. No usage analytics or user interviews were available. Tap counts describe the current controls and proposed paths, excluding typing, scrolling and opening the starting screen.

## 1. Explain why a fully allocated month can still be overspent

**High impact · small effort · observed in the demo**

<img src="screenshots/ux-audit/budget-overspent.png" width="270" alt="Overspent filter with three negative rows under a positive group balance">

Tap **Overspent**. The screen says “Fully budgeted” with a checkmark, warns of 587,72 in overspending, then shows a positive 8.634,56 balance above three negative rows. Clothing, Gift and Medical add up to −587,72. The group header includes every category, even those filtered out. Each number is correct, but the interface asks the reader to infer three different scopes.

When overspending exists and To Budget is zero, use **All funds assigned** and keep the warning. While filtered, label the header **Whole group** or hide its amounts and show a clearly labeled subtotal for visible rows. Preserve Actual’s full totals in All. Use the same scope in VoiceOver. For one overspent category, let Cover open the prefilled move sheet directly. Keep the chooser for multiple categories and respect tracking budgets.

**Check** by asking someone how much needs covering, whether money remains unassigned and what the positive figure includes. Repeat with Underfunded and hidden categories.

[Summary wording](../Native/Models/Budget.swift#L31) · [Group header](../Native/Views/BudgetView.swift#L395) · [Cover route](../Native/Views/BudgetActionsView.swift#L341)

## 2. Keep a recoverable draft when a transaction fails to save

**High impact · medium effort · source review**

Save a new expense or a multi-line split. The sheet closes immediately. If the engine rejects the local write, the register removes the provisional entry and shows an error above the list. “Try again” refreshes the data. It cannot resubmit what the user typed. Someone editing an older transaction may also be scrolled well past the message.

Keep the fast dismissal. Retain the submitted draft in memory for that budget until the local write succeeds. On rejection show **Transaction wasn’t saved · Review draft** near the visible edge of the register. Reopen with amount, payee, account, date, notes and split lines intact. For a changed or deleted record, explain the conflict before retrying. Offer discard confirmation for an edited sheet dismissed by gesture.

**Check** by forcing a local rejection on a split, correcting it and saving once. Verify one transaction exists. Separately simulate a successful write followed by a failed reload or upload. Offer refresh or sync only in those cases. A second save could duplicate the expense.

[Editor dismissal](../Native/Views/TransactionEditor.swift#L445) · [Rollback and successful write](../Native/AppModel.swift#L416) · [Register retry](../Native/Views/TransactionsView.swift#L54)

## 3. Make uncategorized transactions a working list

**High impact for bank and file import users · medium effort · source review**

Budget → Categorize already finds missing categories across months. In Transactions, badges identify individual rows, but the filter bar only handles clearing status. From the cleanup list, each simple expense takes four taps — row, Category, choice, Save. Ten expenses require at least 40 taps even when the choices are visible.

Add **Uncategorized** beside Uncleared, scoped to the current account and search. Reuse the budget list’s eligibility rules. From either list, let a category button open the picker directly. Choosing a category saves and advances the list, with Undo available. Keep tapping the row for full editing. Preserve split editing and reconciliation safeguards.

**Check** with ten ordinary expenses, a split missing one category, a reconciled item and an on-budget transfer. Target 20 taps for the ten ordinary expenses. Keep the next row in view, restore failed edits and announce the remaining count to VoiceOver.

[Budget banner](../Native/Views/BudgetActionsView.swift#L350) · [Cleanup list](../Native/Views/CategoryTransactionsView.swift#L38) · [Register filters](../Native/Views/TransactionsView.swift#L234)

## 4. Show when edits are blocked and what refresh actually did

**High consequence during recovery · medium effort · source review**

The detailed recovery warning sits below the list, even after the register’s automatic pagination. The engine can block edits while the interface still offers Save. In Settings, “Last synced” shows a time without the date. A pull on Budget or all Transactions reloads local data. A pull in a linked account can sync the budget and import bank data. These outcomes are difficult to distinguish when checking for a missing payment.

- Put a persistent warning above content only when action is required. Show **Update required** or **Review sync issue**, with the existing explanation and appropriate action. Disable writes during a hard block. Keep ordinary offline edits available.
- On a server budget, make a general pull request budget sync and refresh the view. Keep bank imports explicitly scoped to linked accounts. Show a result such as “Budget synced just now” or “Bank refreshed 2 hours ago.” Include the date for older results.
- Keep the existing sync-before-import ordering and make retry repeat the failed operation.

**Check** with a local demo, an offline server budget, a blocked budget and a linked account. Before entering an amount, users should know whether saving is possible. After pulling, they should know which source was checked.

[Footer](../Native/Views/RootView.swift#L178) · [Register pagination and refresh](../Native/Views/TransactionsView.swift#L100) · [Refresh logic](../Native/AppModel.swift#L304) · [Engine guard](../Engine/entry.ts#L419) · [Settings](../Native/Views/SettingsView.swift#L17)

## 5. Separate checking a category from changing its allocation

**Frequent lookup · small to medium effort · observed in the demo and verified in source**

<img src="screenshots/ux-audit/budget-calculator.png" width="245" alt="Food budget editor with calculator covering the lower actions">

Tapping Food immediately opens the calculator. This works well for allocation. To investigate spending, the user must find Transactions below targets, budgeting shortcuts and rollover options. The demo shows only as far as Add Targets with the keypad up. The form also displays the original spent and available values even though other controls read the refreshed category.

Make **Spent** a clearly labeled link to transactions near the top. Keep immediate numeric entry for allocation. Read both summary amounts from the refreshed category when returning from edits. Preserve any amount the user was typing.

**Check** that Food → Spent reaches the register without scrolling, back shows revised balances, and typing a calculation still works immediately.

[Category editor](../Native/Views/BudgetEditor.swift#L21) · [Current transactions link](../Native/Views/BudgetEditor.swift#L107)

## 6. Reduce repeated account selection for new expenses

**Frequent for multi-account users · small effort · observed default and source review**

<img src="screenshots/ux-audit/04-transactions.png" width="230" alt="Transactions list with Uncleared filter and plus button"> <img src="screenshots/ux-audit/05-transaction-editor.png" width="230" alt="New payment with Bank of America preselected and amount focused">

From Transactions → +, Bank of America is already selected in the demo because it is the first open account. Someone usually paying from a different account must change it each time or risk recording an expense against the wrong balance.

Offer **Default payment account** per budget, preserving the existing behavior until chosen. An account-specific register should always win. Keep amount focus, the visible account name, payee suggestions and category balances. If the chosen account closes, ask for a replacement.

**Check** two consecutive payments, an entry from another account’s register, then a budget switch. No account choice should cross budgets.

[Entry points](../Native/Views/TransactionsView.swift#L120) · [Selection logic](../Native/Views/TransactionEditor.swift#L350)

## Smaller opportunities

| Flow | Friction and proposed change |
| --- | --- |
| [Connect to a server](../Native/Views/SettingsView.swift#L145) | The sync ID and encryption password appear before sign-in. Lead with the server address, then sign-in and budget selection. Keep manual ID entry under “Can’t find your budget?” and retain the fallback for servers that cannot list budgets. |
| [Handle a scheduled bill](../Native/Views/SchedulesView.swift#L32) | Tap opens Edit and swipe exposes Delete. Post and Skip require a long press here. Add a visible actions menu with the same date choices as [Upcoming in Transactions](../Native/Views/TransactionsView.swift#L145). |
| [Edit a report](../Native/Views/ReportsView.swift#L114) | Editing depends on discovering a long press. Show an overflow button on editable cards and keep the rest of the card available for drill-down. |

## Evidence and limits

Ran [the demo navigation UI test](../Tests/UITests/ActualNativeUITests.swift) on a fresh iPhone 17 simulator with iOS 26.5. One test passed. Reviewed nine screenshots covering welcome, budget, filtering, calculation, accounts, register, new payment and both search pickers. The test saved an allocation and verified an open transaction draft survived backgrounding. It did not submit that transaction or induce a save failure.

Reviewed the native views, model and engine guard against the pinned Actual checkout, including mobile budget group totals, transaction editing and server sync. No personal budget or live server was used. Recovery, bank sync, onboarding beyond welcome, schedules and reports were assessed from source. iPad, assistive technology and large text still need hands-on validation.

For the next usability session, give participants the same demo and ask them to explain the filtered budget, fix a rejected split and categorize ten purchases. Record incorrect interpretations, retyped fields, duplicate entries and taps. Use these results to check the ranking before expanding the redesign.
