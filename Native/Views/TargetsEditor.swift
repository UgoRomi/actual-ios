import SwiftUI

/// Opens a category's targets from its budget editor.
struct TargetsRoute: Hashable {}

/// A category's targets, like Actual's budget automations editor.
/// Source edits the same targets in Actual's notes syntax, such as `#template 50`.
struct TargetsEditor: View {
    enum Mode: Hashable { case form, source }

    let category: BudgetCategory
    let month: String
    @Binding var path: NavigationPath
    @Environment(AppModel.self) private var model
    @State private var loaded: CategoryTargets?
    @State private var loadError: String?
    @State private var original: [TargetTemplate] = []
    @State private var templates: [TargetTemplate] = []
    @State private var preview: TargetPreview?
    /// The targets `preview` describes. Saving waits until it matches the edits.
    @State private var previewed: [TargetTemplate]?
    @State private var previewError: String?
    @State private var confirmDiscard = false
    @State private var mode = Mode.form
    @State private var sourceText = ""
    /// The source as it opened, and the targets it stands for until edited.
    @State private var sourceStart = ""
    @State private var sourceBase: [TargetTemplate] = []
    /// What Actual read from `parsedText`.
    @State private var parsed: ParsedTargets?
    @State private var parsedText: String?
    @State private var switching = false
    @State private var showSourceIssues = false
    @State private var describing = false
    /// Apple Intelligence can turn a description into targets on this device.
    @State private var canDescribe = false

    private var hasChanges: Bool {
        templates.map(\.fields) != original.map(\.fields) || (mode == .source && sourceText != sourceStart)
    }
    /// Saving targets imported from notes moves them to the editor, as in Actual.
    private var migrates: Bool { loaded?.source == .notes && !templates.isEmpty }
    private var currentPreview: TargetPreview? { previewed == templates ? preview : nil }
    /// Lines Actual cannot read in the source, once it has read the latest text.
    private var sourceIssues: [ParsedTargets.Issue]? { parsedText == sourceText ? parsed?.errors : nil }
    private var canSave: Bool {
        guard let loaded, hasChanges || migrates, previewError == nil, let currentPreview else { return false }
        switch mode {
        case .form: guard loaded.unsupported.isEmpty else { return false }
        case .source: guard sourceIssues?.isEmpty == true else { return false }
        }
        return currentPreview.canSave && !model.isBusy
    }

    var body: some View {
        ThemedForm {
            if let loadError {
                Section { ErrorNotice(message: loadError) { Task { await load() } } }
            } else if let loaded {
                content(loaded)
            } else {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .navigationTitle("Targets")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(hasChanges)
        .toolbar {
            if hasChanges {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { confirmDiscard = true }.disabled(model.isBusy)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }.bold().disabled(!canSave)
            }
        }
        .confirmationDialog("Discard your changes to these targets?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { path.removeLast() }
        }
        .alert("Fix the source first", isPresented: $showSourceIssues) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The form can show the targets once Actual can read every line.")
        }
        .navigationDestination(for: UUID.self) { id in
            if let loaded {
                TargetDetail(
                    template: binding(id), all: templates, targets: loaded, currency: model.currency,
                    contribution: contribution(id), problem: problem(id),
                    delete: { path.removeLast(); templates.removeAll { $0.id == id } },
                    addCap: { add(.limit) })
            }
        }
        .sheet(isPresented: $describing) {
            if let loaded {
                DescribeTargetsSheet(context: GoalDescription.Context(
                    month: month, currency: model.currency, schedules: loaded.schedules,
                    incomeCategories: loaded.incomeCategories)
                ) { described in templates.append(contentsOf: described) }
            }
        }
        .task {
            canDescribe = GoalDescription.isAvailable
            if loaded == nil { await load() }
        }
        .task(id: templates) { await refreshPreview() }
        .task(id: mode == .source ? sourceText : nil) { await parseSource() }
    }

    @ViewBuilder private func content(_ loaded: CategoryTargets) -> some View {
        Section {
            Picker("Editor", selection: Binding(get: { mode }, set: { new in Task { await switchMode(to: new) } })) {
                Text("Form").tag(Mode.form)
                Text("Source").tag(Mode.source)
            }
            .pickerStyle(.segmented)
            .disabled(switching)
            if mode == .form, canDescribe {
                Button("Describe Targets", systemImage: "sparkles") { describing = true }
            }
        }
        Section {
            LabeledContent("Projected for \(TargetTemplate.monthLabel(month))") {
                if mode == .source, sourceIssues?.isEmpty == false { Text("—").foregroundStyle(.secondary) }
                else if let currentPreview, mode == .form || sourceIssues != nil {
                    MoneyText(value: currentPreview.budgeted, currency: model.currency)
                } else { ProgressView() }
            }
            if let previewError { Text(previewError).foregroundStyle(ActualTheme.negative) }
        } footer: {
            if loaded.source == .notes, !loaded.noteLines.isEmpty {
                Text("Imported from the category’s notes. Review and save to manage these targets here; Actual then ignores the #template lines in its notes.")
            }
        }
        if mode == .form, loaded.source == .notes, !loaded.noteLines.isEmpty {
            Section {
                DisclosureGroup("Notes lines") {
                    ForEach(loaded.noteLines, id: \.self) { Text($0).font(.caption.monospaced()) }
                }
            }
        }
        if let conflicts = currentPreview?.conflicts, !conflicts.isEmpty {
            Section {
                ForEach(conflicts, id: \.self) { conflict in
                    Label(conflict, systemImage: "exclamationmark.circle").foregroundStyle(ActualTheme.negative)
                }
            }
        }
        switch mode {
        case .form: form(loaded)
        case .source: source(loaded)
        }
        if let error = model.errorMessage { Section { ErrorNotice(message: error) } }
    }

    @ViewBuilder private func form(_ loaded: CategoryTargets) -> some View {
        Section {
            ForEach(templates.filter { !$0.isOption }) { row($0, loaded) }
                .onDelete { offsets in
                    let automations = templates.filter { !$0.isOption }
                    let ids = Set(offsets.map { automations[$0].id })
                    templates.removeAll { ids.contains($0.id) }
                }
            // Like Actual's editor: start with a fixed amount, then choose its type.
            Button("Add Automation", systemImage: "plus") { add(.fixed) }
        } header: {
            Text("Automations")
        } footer: {
            Text("Automations budget this category when you apply targets. Lower priorities are budgeted first.")
        }
        Section("Options") {
            ForEach(templates.filter(\.isOption)) { row($0, loaded) }
            if !templates.contains(where: { $0.kind == .limit }) {
                Button("Add Balance Cap", systemImage: "plus") { add(.limit) }
            }
            if !templates.contains(where: { $0.kind == .goal }) {
                Button("Add Long-Term Goal", systemImage: "plus") { add(.goal) }
            }
        }
    }

    /// Actual's notes syntax, read as you type. Saving stores the targets as the form does.
    @ViewBuilder private func source(_ loaded: CategoryTargets) -> some View {
        Section {
            TextEditor(text: $sourceText)
                .font(.callout.monospaced())
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .frame(minHeight: 160)
        } header: {
            Text("Source")
        } footer: {
            Text("One target per line, as in Actual’s notes, such as `#template 50` or `#goal 500`. Text directly above a line becomes its note. [Syntax reference](https://actualbudget.org/docs/experimental/goal-templates)")
        }
        if let issues = sourceIssues, !issues.isEmpty {
            Section {
                ForEach(issues, id: \.self) { issue in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            if issue.line > 0 { Text("Line \(issue.line)").font(.subheadline.weight(.semibold)) }
                            if !issue.text.isEmpty { Text(issue.text).font(.caption.monospaced()) }
                            Text(issue.message).font(.caption)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.circle")
                    }
                    .foregroundStyle(ActualTheme.negative)
                }
            }
        } else if sourceIssues != nil, !templates.isEmpty {
            Section("Targets") {
                ForEach(templates) { summary($0, loaded) }
            }
        }
    }

    private func row(_ template: TargetTemplate, _ loaded: CategoryTargets) -> some View {
        NavigationLink(value: template.id) { summary(template, loaded) }
    }

    private func summary(_ template: TargetTemplate, _ loaded: CategoryTargets) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Label(template.kind?.title ?? "Target", systemImage: template.kind?.systemImage ?? "target")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                if let amount = contribution(template.id) {
                    Text(amount > 0 ? "+" + Money.formatted(amount, currency: model.currency) : "—")
                        .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Text(template.summary(currency: model.currency, income: loaded.incomeCategories))
                .font(.subheadline).foregroundStyle(.secondary)
            if let problem = problem(template.id) {
                Label(problem, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(ActualTheme.negative)
            }
        }
    }

    /// The template's share of this month's projection. Caps and goals contribute none.
    private func contribution(_ id: UUID) -> Int? {
        guard let preview = currentPreview, let index = templates.firstIndex(where: { $0.id == id }),
              index < preview.perTemplate.count,
              !templates[index].isOption else { return nil }
        return preview.perTemplate[index]
    }

    private func problem(_ id: UUID) -> String? {
        guard let preview = currentPreview, let index = templates.firstIndex(where: { $0.id == id }),
              index < preview.problems.count else { return nil }
        return preview.problems[index]
    }

    /// Stays valid after the template is deleted while its editor closes.
    private func binding(_ id: UUID) -> Binding<TargetTemplate> {
        let fallback = templates.first { $0.id == id } ?? TargetTemplate(kind: .fixed)
        return Binding(
            get: { templates.first { $0.id == id } ?? fallback },
            set: { value in
                if let index = templates.firstIndex(where: { $0.id == id }) { templates[index] = value }
            })
    }

    private func add(_ kind: TargetTemplate.Kind) {
        let template = TargetTemplate(kind: kind)
        templates.append(template)
        path.append(template.id)
    }

    private func load() async {
        loadError = nil
        do {
            let targets = try await model.categoryTargets(categoryID: category.id, month: month)
            original = targets.templates
            templates = targets.templates
            preview = targets.preview
            previewed = targets.templates
            loaded = targets
            // Lines Actual cannot read can be fixed only in the source.
            if !targets.unsupported.isEmpty { openSource(targets.sourceText) }
        } catch { loadError = error.localizedDescription }
    }

    private func switchMode(to new: Mode) async {
        guard new != mode, !switching, let loaded else { return }
        switch new {
        case .source:
            // Unchanged targets show as stored, keeping notes lines as written.
            if templates.map(\.fields) == original.map(\.fields) {
                openSource(loaded.sourceText)
                return
            }
            switching = true
            defer { switching = false }
            do { openSource(try await model.targetSource(templates: templates)) }
            catch { previewError = error.localizedDescription }
        case .form:
            guard sourceIssues?.isEmpty == true else { showSourceIssues = true; return }
            mode = .form
        }
    }

    private func openSource(_ text: String) {
        sourceText = text
        sourceStart = text
        sourceBase = templates
        parsed = nil
        parsedText = nil
        mode = .source
    }

    private func parseSource() async {
        guard mode == .source, parsedText != sourceText else { return }
        let text = sourceText
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        do {
            let result = try await model.parseTargets(categoryID: category.id, month: month, text: text)
            guard !Task.isCancelled else { return }
            if result.errors.isEmpty {
                if text == sourceStart {
                    // The untouched source stands for the targets it opened with, whose preview may already be current.
                    if templates.map(\.fields) != sourceBase.map(\.fields) { templates = sourceBase }
                } else if result.templates.map(\.fields) != templates.map(\.fields) || result.preview != currentPreview {
                    preview = result.preview
                    previewed = result.templates
                    templates = result.templates
                }
            }
            parsed = result
            parsedText = text
            previewError = nil
        } catch {
            guard !Task.isCancelled else { return }
            previewError = error.localizedDescription
        }
    }

    private func refreshPreview() async {
        guard loaded?.unsupported.isEmpty == true || mode == .source, previewed != templates else { return }
        let snapshot = templates
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        do {
            let result = try await model.previewTargets(categoryID: category.id, month: month, templates: snapshot)
            guard !Task.isCancelled else { return }
            preview = result
            previewed = snapshot
            previewError = nil
        } catch {
            guard !Task.isCancelled else { return }
            previewError = error.localizedDescription
        }
    }

    private func save() async {
        if await model.saveTargets(categoryID: category.id, month: month, templates: templates) {
            original = templates
            sourceStart = sourceText
            path.removeLast()
        }
    }
}

/// Targets described in plain words. Apple's on-device model fills in the targets,
/// shown with the syntax Actual would write, to review before they join the editor.
private struct DescribeTargetsSheet: View {
    let context: GoalDescription.Context
    let add: ([TargetTemplate]) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var generating = false
    @State private var result: [TargetTemplate]?
    @State private var source = ""
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    TextField("For example: 150 for the insurance every January", text: $text, axis: .vertical)
                        .lineLimit(3...6)
                        .focused($focused)
                } header: {
                    Text("Describe the target")
                } footer: {
                    Text("Say how much, how often or by when, and what it is for. Apple Intelligence reads it on this device; nothing is sent anywhere.")
                }
                Section {
                    Button("Create Targets", systemImage: "sparkles") { Task { await generate() } }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || generating)
                    if generating { ProgressView().frame(maxWidth: .infinity) }
                }
                if let error { Section { ErrorNotice(message: error) } }
                if let result {
                    Section {
                        ForEach(result) { template in
                            VStack(alignment: .leading, spacing: 4) {
                                Label(template.kind?.title ?? "Target", systemImage: template.kind?.systemImage ?? "target")
                                    .font(.subheadline.weight(.semibold))
                                Text(template.summary(currency: context.currency, income: context.incomeCategories))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("Targets")
                    } footer: {
                        Text("Add them to the editor to adjust, preview, and save.")
                    }
                    if !source.isEmpty {
                        Section("Source") { Text(source).font(.caption.monospaced()) }
                    }
                }
            }
            .navigationTitle("Describe Targets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { if let result { add(result); dismiss() } }
                        .bold().disabled(result == nil || generating)
                }
            }
            .onAppear { focused = true }
        }
    }

    private func generate() async {
        guard !generating else { return }
        generating = true
        defer { generating = false }
        error = nil
        do {
            let templates = try await GoalDescription.describe(text, context: context)
            result = templates
            source = (try? await model.targetSource(templates: templates)) ?? ""
        } catch {
            self.error = error.localizedDescription
            result = nil
        }
    }
}
