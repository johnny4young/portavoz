import AppKit
import ApplicationKit
import IntegrationsKit
import IntelligenceKit
import PortavozCore
import SwiftUI
import TranscriptionKit

/// App settings (⌘,): voice enrollment and the GitHub token. Both secrets
/// live in the Keychain / encrypted files — never in the database.
///
/// The struct body owns shared settings state and composes focused sections;
/// feature-specific state stays in dedicated views where it has an independent
/// lifecycle.
struct SettingsView: View {
    // Internal so focused SettingsView extension files can use the process
    // service graph without duplicating environment reads.
    @Environment(AppServices.self) var services
    @Environment(\.openWindow) private var openWindow

    @AppStorage(AppLanguage.storageKey) private var appLanguageRaw = AppLanguage.system.rawValue

    @AppStorage("customVocabulary") private var customVocabulary = ""
    @State private var newTerm = ""
    /// Domain terms mined from past transcripts (VocabularyMiner). A chip
    /// PRE-FILLS the add field for review — the miner surfaces what the
    /// transcriber HEARD, which can be misheard (field case: "Qord2M" for
    /// the real "Kord2m") — so the user confirms or fixes before adding.
    @State private var suggestedTerms: [String] = []
    /// The suggestion currently under review in the add field; adding it
    /// (edited or not) retires it, and a corrected spelling also rejects
    /// the raw misheard form so it never comes back.
    @State private var pendingSuggestion: String?
    /// Dismissed suggestions ("don't suggest again"), comma-separated like
    /// the vocabulary itself; the miner excludes them.
    @AppStorage("vocabularyRejectedSuggestions") private var rejectedSuggestions = ""
    @FocusState private var termFieldFocused: Bool

    @AppStorage("titleTemplate") private var titleTemplate = TitleTemplate.defaultTemplate
    @State private var showTitleHelp = false

    @State private var recordingStorage: RecordingStorageLocation?
    @State private var migrationStatus: String?
    @State private var migrating = false

    @AppStorage(BYOKSettings.endpointKey) private var byokEndpoint = ""
    @AppStorage(BYOKSettings.modelKey) private var byokModel = ""
    @AppStorage(BYOKSettings.companionEnabledKey) private var companionBYOKEnabled = false
    @State private var byokKey = ""
    @State private var hasStoredBYOKKey = false
    @State private var byokAnswersReady = false
    @State private var byokMessage: String?

    @AppStorage("companionUserName") private var companionUserName = ""
    @AppStorage("mirrorAfterMeeting") private var mirrorAfterMeeting = false

    // Internal (not private) so the intelligence-pane extension in
    // SettingsView+Intelligence.swift can reach them.
    @AppStorage(MeetingLanguagePreferences.transcriptKey) var transcriptionLanguage = "auto"
    @AppStorage(LiveSpeechSelection.meetingKey) var meetingLiveEngine =
        LiveSpeechSelection.parakeet.rawValue
    @AppStorage(MeetingLanguagePreferences.summaryKey) var summaryLanguage = "spoken"
    @State var customStructures: [Recipe] = CustomRecipeStore.custom()
    @State var editingStructure: Recipe?
    @State var showingStructureSheet = false
    @AppStorage("summaryEngine") private var summaryEngine = SummaryEngine.mlx.rawValue
    @AppStorage("ollamaModel") private var ollamaModel = ""
    @AppStorage("whisperCompact") private var whisperCompact = false
    @State private var ollamaModels: [LocalSummaryModel] = []
    @State private var ollamaStatus: String?
    @State private var detectingOllama = false
    @State private var providerRecommendation: LocalSummaryProviderRecommendation?
    @State private var whisperVariants: [AppServices.WhisperVariant] = []

    /// 2a: category navigation instead of one endless scroll. The search
    /// field filters categories by what each pane contains.
    @State private var category: SettingsCategory? = .general
    @State private var settingsQuery = ""
    @State private var selectedSkillReceipt: SkillControlCenterReceipt?
    @State private var skillReceiptFocus = SettingsSkillReceiptFocusState()
    @State private var pendingSkillReceiptDestination: SkillOfferReviewDestination?
    @State private var skillActivityRevision = 0
    @State private var settingsWindowReference = SettingsWindowReference()

    var body: some View {
        // A two-pane layout, NOT a NavigationSplitView: the sidebar is
        // permanent (design system 2a), so the collapsible split view only
        // added a misplaced toggle button and crashed on collapse/expand. The
        // window resizes between the minimum and the screen; the
        // NavigationStack is just for the centered titlebar title.
        NavigationStack {
            settingsBody
        }
    }

    private var settingsBody: some View {
        HStack(spacing: 0) {
            SettingsSidebar(category: $category, query: $settingsQuery)
                .frame(width: 224)
            Divider()
            Form {
                switch category ?? .general {
                case .general:
                    languageSection
                    MenuBarSection()
                    SettingsAgendaSection()
                    titleSection
                    postMeetingMirrorSection
                case .audio:
                    AudioSection()
                    transcriptionLanguageSection
                    whisperSection
                    vocabularySection
                case .intelligence:
                    summaryEngineSection
                    ModelMemorySettingsSection(services: services)
                    summaryLanguageSection
                    companionSection
                    SettingsVoiceSection()
                    RememberedVoicesSection()
                    semanticSearchSection
                    customStructuresSection
                case .skills:
                    SkillsSettingsSection(
                        activityRevision: skillActivityRevision,
                        receiptFocusRequestID: skillReceiptFocus.requestID,
                        inspectReceipt: { receipt in
                            skillReceiptFocus.beginInspection(of: receipt.proposalID)
                            selectedSkillReceipt = receipt
                        })
                    AutomationSection()
                    byokSection
                    GitHubSection()
                    CommandLineToolSection()
                case .data:
                    LedgerSection(model: services.localDataLedger)
                    SpotlightPrivacySection()
                    LegacyDictationDataSection(model: services.legacyDictation)
                    MeetingSyncSettingsSection()
                    BackgroundWorkCenterSection(
                        model: services.backgroundWork,
                        performAction: performBackgroundWorkAction)
                    SettingsTransferSection()
                    SupportDiagnosticsSection()
                    BackupSection()
                    recordingsSection
                    ModelsOnThisMacSection(services: services)
                    ModelCreditsSection()
                    TypefaceCreditsSection()
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(PVDesign.paper)
            .frame(maxWidth: .infinity)
        }
        // Resizable: the sidebar keeps its width and the pane takes the rest,
        // so long Spanish help lines and the merged panes never force a scroll.
        .frame(minWidth: 760, idealWidth: 900, maxWidth: .infinity)
        .frame(minHeight: 620, idealHeight: 700, maxHeight: .infinity)
        .background(SettingsWindowCapture(reference: settingsWindowReference))
        .navigationTitle((category ?? .general).title)
        .sheet(isPresented: $showingStructureSheet) {
            CustomStructureSheet(existing: editingStructure) { recipe in
                CustomRecipeStore.upsert(recipe)
                customStructures = CustomRecipeStore.custom()
            }
        }
        .sheet(
            item: $selectedSkillReceipt,
            onDismiss: openPendingSkillReceiptDestination
        ) { receipt in
            SkillReceiptInspectionSheet(
                receipt: receipt,
                receiptDidChange: {
                    skillActivityRevision += 1
                },
                openReceiptDestination: { destination in
                    pendingSkillReceiptDestination = destination
                })
        }
        .onAppear {
            applyPendingCategory()
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-use-temp-store") {
                hasStoredBYOKKey = false
            } else {
                Task {
                    hasStoredBYOKKey =
                        (try? await services.secrets.contains(.byokAPIKey)) ?? false
                    // Mined chips arrive async and shift the Form's layout —
                    // skipped under XCUITest so coordinate clicks remain stable.
                    suggestedTerms = await services.mineVocabularySuggestions()
                }
            }
            Task {
                whisperVariants = await services.whisperVariants()
                recordingStorage = await services.recordingStorageLocation()
                await refreshLocalSummaryProviders(
                    showOllamaStatus: summaryEngine == SummaryEngine.ollama.rawValue)
            }
        }
        .onChange(of: services.whisperPreparationState) { _, state in
            if case .ready = state {
                Task {
                    whisperVariants = await services.whisperVariants()
                }
            }
        }
        .onChange(of: services.pendingSettingsCategory) { _, _ in
            applyPendingCategory()
        }
        // The Apuntador status reads the same validated capability that
        // builds the provider client, and follows every input that changes it.
        .task(id: "\(companionBYOKEnabled)|\(byokEndpoint)|\(byokModel)|\(hasStoredBYOKKey)") {
            byokAnswersReady = await services.companionAnswersAvailable()
        }
    }

    private func applyPendingCategory() {
        guard let requested = services.pendingSettingsCategory else { return }
        category = requested
        services.pendingSettingsCategory = nil
    }

    @MainActor
    private func performBackgroundWorkAction(_ owner: BackgroundWorkOwner) {
        if services.backgroundWork.resolveUITestActionIfNeeded(for: owner) {
            return
        }
        switch owner {
        case .recovery:
            services.pendingRoute = .library
            openWindow(id: "main", value: MainWindowIdentity.primary)
            settingsWindowReference.window?.close()
        case .processing:
            services.kickPostCaptureProcessing()
        case .spotlight:
            let indexer = services.spotlightIndexer
            Task { await indexer.requestReindex() }
        case .semanticIndex:
            if services.resourceCaptureState.current == .inactive {
                services.semanticIndexingSupervisor.kick()
            } else {
                services.backgroundWork.markWaitingForRecording(.semanticIndex)
            }
        case .memoryGraph:
            services.requestMemoryGraphReconciliation()
        }
    }

    @MainActor
    private func openPendingSkillReceiptDestination() {
        if let destination = pendingSkillReceiptDestination {
            pendingSkillReceiptDestination = nil
            skillReceiptFocus.clear()
            SettingsSkillReceiptNavigation.open(
                destination, services: services, settingsWindow: settingsWindowReference.window
            ) { openWindow(id: "main", value: MainWindowIdentity.primary) }
            return
        }

        skillReceiptFocus.restoreAfterDismissal { selectedSkillReceipt == nil && category == .skills }
    }
}

// MARK: - Language, Audio & Recordings

extension SettingsView {
    // MARK: - Language

    private var languageSection: some View {
        Section("Language") {
            Toggle("Use system language", isOn: systemLanguageBinding)
                .accessibilityIdentifier("settings-language-system-toggle")
            Picker("Language", selection: manualLanguageBinding) {
                Text("English").tag(AppLanguage.english)
                Text("Español").tag(AppLanguage.spanish)
            }
            .pickerStyle(.segmented)
            .disabled(AppLanguage.fromStorage(appLanguageRaw) == .system)
            .accessibilityIdentifier("settings-language-picker")
            Text(
                "This changes the Portavoz interface only. Transcript and summary languages are configured separately."
            )
                .font(.caption)
                .foregroundStyle(.ink3)
        }
    }

    private var systemLanguageBinding: Binding<Bool> {
        Binding(
            get: { AppLanguage.fromStorage(appLanguageRaw) == .system },
            set: { useSystem in
                appLanguageRaw = useSystem ? AppLanguage.system.rawValue : AppLanguage.english.rawValue
            })
    }

    private var manualLanguageBinding: Binding<AppLanguage> {
        Binding(
            get: {
                let language = AppLanguage.fromStorage(appLanguageRaw)
                return language == .spanish ? .spanish : .english
            },
            set: { appLanguageRaw = $0.rawValue })
    }

    // MARK: - Recordings

    private var recordingsSection: some View {
        Section("Recordings") {
            LabeledContent("Save recordings in") {
                if let recordingStorage {
                    Text(recordingStorage.currentRoot.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.ink3)
                        .help(recordingStorage.currentRoot.path)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            HStack {
                Button("Change…") { chooseRecordingsFolder() }
                    .disabled(migrating || recordingStorage == nil)
                    .accessibilityIdentifier("settings-recordings-change")
                if recordingStorage?.isCustom == true {
                    Button("Use default folder") {
                        moveRecordings(to: nil)
                    }
                    .disabled(migrating)
                    .accessibilityIdentifier("settings-recordings-use-default")
                }
                if migrating {
                    ProgressView().controlSize(.small)
                }
            }
            Text(
                // One-line UI help text.
                // swiftlint:disable:next line_length
                "Meeting audio lives in Audio/ inside this folder. When you change it, existing recordings move to the new location; the database and transcripts stay where they are."
            )
            .font(.caption)
            .foregroundStyle(.ink3)
            if let migrationStatus {
                Text(migrationStatus).font(.caption).foregroundStyle(.ink3)
            }
        }
    }

    private func chooseRecordingsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = recordingStorage?.currentRoot
        panel.prompt = L10n.text("Choose")
        panel.message = L10n.text("Choose the folder where Portavoz will store your recordings")
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        moveRecordings(to: chosen)
    }

    private func moveRecordings(to destination: URL?) {
        guard !migrating else { return }
        migrating = true
        migrationStatus = L10n.text("Preparing…")
        Task {
            do {
                let update = try await services.updateRecordingStorage(to: destination) { progress in
                    migrationStatus = L10n.format(
                        "Moving recording %d of %d…",
                        progress.completed,
                        progress.total)
                }
                recordingStorage = update.location
                migrationStatus =
                    update.recordingCount > 0
                    ? L10n.format(
                        "Done: moved %d recording(s).",
                        update.recordingCount)
                    : L10n.text("Done: folder updated.")
                migrating = false
            } catch ManageRecordingStorageError.recordingsStranded(let count, let path) {
                // "Nothing was lost" is exactly what this case is not, so it
                // gets its own message: the rollback itself failed and some
                // recordings really are in the other folder. Rendered through
                // the catalog here — the error's own description is an
                // unlocalized fallback for non-app consumers.
                migrationStatus =
                    // swiftlint:disable:next line_length
                    L10n.format("%d recording(s) were moved to %@ and could not be put back. They are safe there: move them into the Audio folder of your recordings location, or point Portavoz at that folder.", count, path)
                migrating = false
            } catch {
                migrationStatus =
                    // One-line UI error.
                    // swiftlint:disable:next line_length
                    L10n.format("Migration failed: %@. Nothing was lost — recordings that were not moved are still read from the previous folder; you can retry.", error.localizedDescription)
                migrating = false
            }
        }
    }
}

// MARK: - Titles & Vocabulary

extension SettingsView {
    // MARK: - Titles

    /// The template tokens with a live example each, so the help and the
    /// insertable chips stay in sync from one source.
    private var titleTokens: [(token: String, example: String, hint: String)] {
        [
            ("{date}", "2026-07-07", L10n.text("ISO date (sorts the library automatically)")),
            ("{time}", "10.47", L10n.text("Start time")),
            ("{seq}", "01", L10n.text("Daily sequence (01, 02…)")),
            ("{weekday}", "martes", L10n.text("Weekday"))
        ]
    }

    private var titleSection: some View {
        Section("Recording titles") {
            HStack {
                TextField("Template", text: $titleTemplate)
                    .font(.body.monospaced())
                Button {
                    showTitleHelp.toggle()
                } label: {
                    Image(systemName: "questionmark.circle")
                }
                .buttonStyle(.borderless)
                .help("Show available tokens and examples")
                .accessibilityLabel(L10n.text("Show available tokens and examples"))
                .accessibilityIdentifier("settings-title-help")
                .popover(isPresented: $showTitleHelp, arrowEdge: .bottom) {
                    titleHelpPopover
                }
            }
            // Insertable chips: click to append the token to the template.
            // Discoverability beats a buried caption — you see and use the
            // tokens without reading anything.
            HStack(spacing: 6) {
                ForEach(titleTokens, id: \.token) { item in
                    Button {
                        titleTemplate += item.token
                    } label: {
                        Text(item.token).font(.caption.monospaced())
                    }
                    .buttonStyle(.pvSecondary)
                    .controlSize(.small)
                    .help("\(item.hint) — e.g. \(item.example)")
                    .accessibilityIdentifier("settings-title-token-\(item.token.dropFirst().dropLast())")
                }
                Spacer()
                Button("Reset") { titleTemplate = TitleTemplate.defaultTemplate }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .disabled(titleTemplate == TitleTemplate.defaultTemplate)
                    .accessibilityIdentifier("settings-title-reset")
            }
            LabeledContent(
                "Preview",
                value: TitleTemplate.render(titleTemplate, date: .now, sequence: 3))
        }
    }

    private var titleHelpPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Template tokens").font(.headline)
            ForEach(titleTokens, id: \.token) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.token)
                        .font(.callout.monospaced())
                        .frame(width: 90, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.hint)
                        Text("e.g. \(item.example)")
                            .font(.caption)
                            .foregroundStyle(.ink3)
                    }
                }
            }
            Divider()
            Text(
                // One-line UI help text.
                // swiftlint:disable:next line_length
                "The rest of the text is preserved as written. Putting the ISO date first makes the library sort meetings automatically."
            )
            .font(.caption)
            .foregroundStyle(.ink3)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 320)
    }

    // MARK: - Vocabulary

    /// Stored as the same comma-separated string the pipeline parses; the
    /// UI just gives it list ergonomics (Enter to add, − to remove).
    private var vocabularyTerms: [String] {
        var seen = Set<String>()
        return VocabularyPrompt.parse(customVocabulary).filter {
            seen.insert($0.lowercased()).inserted
        }
    }

    private var vocabularySection: some View {
        Section("Vocabulary") {
            ForEach(vocabularyTerms, id: \.self) { term in
                HStack {
                    Text(term)
                    Spacer()
                    Button {
                        customVocabulary = vocabularyTerms.filter { $0 != term }
                            .joined(separator: ", ")
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(.ink3)
                    }
                    .buttonStyle(.plain)
                    .help("Remove \"\(term)\"")
                    .accessibilityLabel(L10n.format("Remove \"%@\"", term))
                    .accessibilityIdentifier("settings-vocabulary-remove-\(term)")
                }
            }
            HStack {
                TextField("Add term (QVTL, Ilarion…)", text: $newTerm)
                    .onSubmit(addTerm)
                    .focused($termFieldFocused)
                    .accessibilityIdentifier("settings-vocabulary-field")
                Button("Add", action: addTerm)
                    .disabled(newTerm.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("settings-vocabulary-add")
            }
            if !suggestedTerms.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Suggested from your meetings — click to review before adding")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.ink3)
                    HStack(spacing: 6) {
                        ForEach(suggestedTerms, id: \.self) { term in
                            suggestionChip(term)
                        }
                    }
                }
            }
            LearnedVocabularyRows()
            Text(
                // One-line UI help text.
                // swiftlint:disable:next line_length
                "Acronyms, products, and proper names from your meetings. They guide quality transcription and summaries so “QVTL” does not become something else."
            )
            .font(.caption)
            .foregroundStyle(.ink3)
        }
    }

    private func suggestionChip(_ term: String) -> some View {
        HStack(spacing: 2) {
            Button {
                review(term)
            } label: {
                Label(term, systemImage: "square.and.pencil")
                    .font(.caption)
            }
            .buttonStyle(.pvSecondary)
            .controlSize(.small)
            .help("Put \"\(term)\" in the field to review — fix the spelling if it was misheard, then Add")
            Button {
                reject(term)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.ink3)
            }
            .buttonStyle(.plain)
            .help("Don't suggest \"\(term)\" again")
            .accessibilityLabel(L10n.format("Don't suggest \"%@\" again", term))
            .accessibilityIdentifier("settings-vocabulary-reject-\(term)")
        }
    }

    /// Pre-fills the add field with the mined term so the user can fix the
    /// spelling before confirming — the miner only knows what was HEARD.
    private func review(_ term: String) {
        newTerm = term
        pendingSuggestion = term
        termFieldFocused = true
    }

    /// "Don't suggest again": persists so the next mining pass skips it.
    private func reject(_ term: String) {
        rejectedSuggestions = (VocabularyPrompt.parse(rejectedSuggestions) + [term])
            .joined(separator: ", ")
        suggestedTerms.removeAll { $0 == term }
        if pendingSuggestion == term { pendingSuggestion = nil }
    }

    private func addTerm() {
        let term = newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        var terms = vocabularyTerms
        if !terms.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) {
            terms.append(term)
        }
        customVocabulary = terms.joined(separator: ", ")
        newTerm = ""

        if let pending = pendingSuggestion {
            // The suggestion under review was handled. If the user CORRECTED
            // the spelling (field case: mined "Qord2M" → real "Kord2m"), also
            // reject the raw misheard form so mining never re-suggests it.
            if pending.caseInsensitiveCompare(term) != .orderedSame {
                rejectedSuggestions = (VocabularyPrompt.parse(rejectedSuggestions) + [pending])
                    .joined(separator: ", ")
            }
            suggestedTerms.removeAll { $0 == pending }
            pendingSuggestion = nil
        }
    }
}

// MARK: - Summary engine

extension SettingsView {
    // MARK: - Summary engine (D25/M12)

    private var summaryEngineSection: some View {
        Section("Summary engine") {
            if let providerRecommendation {
                VStack(alignment: .leading, spacing: 4) {
                    Label(
                        providerRecommendation.localizedHeadline,
                        systemImage: PVSymbol.generate)
                        .font(.callout.weight(.medium))
                    ForEach(
                        providerRecommendation.localizedReasons(
                            builtInProfile: services.recommendedMLXProfile),
                        id: \.self
                    ) { reason in
                        Text("• \(reason)").font(.caption).foregroundStyle(.ink3)
                    }
                    if providerRecommendation.selection != nil {
                        Button("Apply recommendation") {
                            applyRecommendation(providerRecommendation)
                        }
                            .controlSize(.small)
                            .buttonStyle(.pvPrimary)
                            .accessibilityIdentifier("settings-apply-summary-recommendation")
                            .padding(.top, 2)
                    }
                }
            }
            Picker("Generate summaries with", selection: $summaryEngine) {
                Text("Apple (on-device)").tag("appleOnDevice")
                Text("Ollama (local)").tag("ollama")
                Text("Built-in (MLX)").tag("mlx")
            }
            .pickerStyle(.radioGroup)
            .accessibilityIdentifier("settings-summary-engine-picker")
            .onChange(of: summaryEngine) { _, engine in
                if engine == SummaryEngine.ollama.rawValue {
                    Task { await refreshLocalSummaryProviders() }
                }
            }
            SummaryEngineCapabilityNotice(
                engine: summaryEngine,
                capability: services.foundationModelsCapability)
            if summaryEngine == "ollama" {
                HStack {
                    Button {
                        Task { await refreshLocalSummaryProviders() }
                    } label: {
                        if detectingOllama {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Detect models", systemImage: PVSymbol.retry)
                        }
                    }
                    .controlSize(.small)
                    .disabled(detectingOllama)
                    if let ollamaStatus {
                        Text(ollamaStatus).font(.caption).foregroundStyle(.ink3)
                    }
                }
                if !ollamaModels.isEmpty {
                    Picker("Model", selection: $ollamaModel) {
                        Text("Choose a model").tag("")
                        ForEach(ollamaModels) { model in
                            Text(
                                model.parameterSize.isEmpty
                                    ? model.name : "\(model.name) · \(model.parameterSize)"
                            ).tag(model.name)
                        }
                    }
                }
            }
            if summaryEngine == "mlx" {
                MLXModelRow(library: services.mlxModels)
            }
            Text(
                // One-line UI help text.
                // swiftlint:disable:next line_length
                "Apple requires Apple Intelligence. Ollama and the built-in model run locally after setup. Live summaries keep a transcript-based checkpoint; your selected local engine can refine it when ready."
            )
            .font(.caption)
            .foregroundStyle(.ink3)
            .accessibilityIdentifier("settings-summary-provider-help")
        }
    }

    private var whisperSection: some View {
        Section("Improvement model (Whisper large-v3)") {
            if whisperVariants.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Verifying model integrity…")
                        .font(.caption)
                        .foregroundStyle(.ink3)
                }
                .accessibilityIdentifier("settings-whisper-verifying")
            }
            ForEach(whisperVariants) { variant in
                WhisperModelRow(
                    variant: variant,
                    active: variant.compact == whisperCompact,
                    belowCatalogRAM: services.modelMemoryPreferences.capacity.isBelowCatalogRAM(variant.minimumRAMGB),
                    preparationState: services.whisperPreparationState,
                    select: { whisperCompact = variant.compact },
                    download: { services.prepareWhisperVariant(variant.id) },
                    delete: {
                        Task {
                            await services.deleteWhisperVariant(variant.id)
                            whisperVariants = await services.whisperVariants()
                        }
                    })
            }
            Text(
                // One-line UI help text.
                "Download Whisper before your first improvement. Turbo is the default; Compact saves about 1 GB."
            )
            .font(.caption)
            .foregroundStyle(.ink3)
        }
    }

    private var postMeetingMirrorSection: some View {
        Section("Talk-time mirror") {
            Toggle("Your talk time after each meeting", isOn: $mirrorAfterMeeting)
                .accessibilityIdentifier("settings-mirror-after-meeting")
            Text("After meetings of five minutes or more, next to your average.")
                .font(.caption)
                .foregroundStyle(.ink3)
        }
    }

    private func refreshLocalSummaryProviders(
        showOllamaStatus: Bool = true
    ) async {
        detectingOllama = true
        if showOllamaStatus { ollamaStatus = nil }
        defer { detectingOllama = false }
        let discovery = await services.discoverLocalSummaryProviders()
        providerRecommendation = discovery.recommendation
        ollamaModels = discovery.profile.ollama.models
        if showOllamaStatus {
            ollamaStatus = discovery.localizedOllamaStatus
        }
    }

    private func applyRecommendation(_ recommendation: LocalSummaryProviderRecommendation) {
        guard let selection = recommendation.selection else { return }
        summaryEngine = selection.engine.rawValue
        if selection.engine == .mlx {
            services.mlxModels.applyRecommendation()
        }
        if let model = selection.ollamaModel {
            ollamaModel = model
        }
        if recommendation.preferCompactWhisper { whisperCompact = true }
    }
}

// MARK: - Companion, BYOK & GitHub

extension SettingsView {
    // MARK: - Companion (D26)

    private var companionSection: some View {
        CompanionSettingsSection(
            capability: services.foundationModelsCapability,
            detectorAvailable: services.companionAvailable,
            providerAnswersAvailable: byokAnswersReady,
            companionEnabled: companionEnabledBinding,
            companionUserName: $companionUserName)
    }

    private var companionEnabledBinding: Binding<Bool> {
        Binding(
            get: { services.recording.companionEnabled },
            set: { services.recording.companionEnabled = $0 })
    }

    private var byokSection: some View {
        BYOKSettingsSection(
            endpoint: $byokEndpoint,
            model: $byokModel,
            key: $byokKey,
            isEnabled: $companionBYOKEnabled,
            hasStoredKey: $hasStoredBYOKKey,
            message: $byokMessage,
            secrets: services.secrets,
            companionAvailable: services.companionAvailable,
            onListModels: { endpoint, draftKey in
                try await services.listBYOKModels(
                    endpoint: endpoint,
                    apiKeyOverride: draftKey)
            })
    }

    // MARK: - GitHub

}
