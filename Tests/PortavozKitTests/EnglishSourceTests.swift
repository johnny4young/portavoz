import Foundation
import XCTest

final class EnglishSourceTests: XCTestCase {
    // Compiled once: the documentation scan applies it to every prose line.
    private static let documentationWordRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(el|la|los|las|una|para|con|sin|que|del|estado|actual|siguiente|fase|hecho|pendiente|implementado|captura|usuario|archivo|carpeta|modelo|prueba|objetivo|interfaz|calidad|versión|fecha)\b"#)

    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    func testPublicSourceProseIsEnglishOutsideSpanishResourcesAndFixtures() throws {
        let relativeFiles = try Self.filesToScan()
        var failures: [String] = []
        for relative in relativeFiles {
            let url = Self.repoRoot.appendingPathComponent(relative)
            let content = try String(contentsOf: url, encoding: .utf8)
            // Whole-file fast path avoids splitting and scanning clean English files line by line.
            guard Self.looksSpanish(content) else { continue }
            let lines = content.components(separatedBy: .newlines)
            for (index, line) in lines.enumerated() where Self.looksSpanish(line) {
                if Self.isAllowedSpanishFixture(relative, line: line) { continue }
                failures.append("\(relative):\(index + 1): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertTrue(failures.isEmpty, "Spanish prose outside approved resources/fixtures:\n" + failures.joined(separator: "\n"))
    }

    private static let ignoredDocumentationPrefixes = [
        "plans/",
        "tickets/",
    ]

    private static let ignoredDocumentationFiles: Set<String> = [
        "ROADMAP.md",
        "refactor-20260714.md",
        "STRATEGY-20260716.md",
    ]

    func testDocumentationProseIsEnglish() throws {
        let root = Self.repoRoot.appendingPathComponent("docs")
        guard let enumerator = FileManager.default.enumerator(atPath: root.path) else {
            return XCTFail("Unable to enumerate docs/")
        }
        let files = enumerator.compactMap { $0 as? String }
            .filter { item in
                item.hasSuffix(".md")
                    && !Self.ignoredDocumentationFiles.contains(item)
                    && !Self.ignoredDocumentationPrefixes.contains(where: { item.hasPrefix($0) })
            }
            .sorted()
        var failures: [String] = []
        for item in files {
            let url = root.appendingPathComponent(item)
            let lines = try String(contentsOf: url, encoding: .utf8)
                .components(separatedBy: .newlines)
            var insideFence = false
            for (index, line) in lines.enumerated() {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    insideFence.toggle()
                    continue
                }
                guard !insideFence else { continue }
                let prose = Self.documentationProse(in: line)
                if Self.looksLikeSpanishDocumentation(prose) {
                    failures.append("docs/\(item):\(index + 1): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        XCTAssertTrue(
            failures.isEmpty,
            "Spanish explanatory prose under docs/. Quote intentional localized literals:\n"
                + failures.joined(separator: "\n"))
    }

    private static func filesToScan() throws -> [String] {
        var files = ["README.md", "CLAUDE.md", "Makefile", "Package.swift", "project.yml", ".swiftlint.yml"]
        let scannedSuffixes = [".swift", ".sh", ".py", ".mjs", ".yml", ".yaml", ".md", ".rb", ".entitlements"]
        for root in ["scripts", "Sources", ".github", "packaging"] {
            let rootURL = repoRoot.appendingPathComponent(root)
            guard let enumerator = FileManager.default.enumerator(atPath: rootURL.path) else { continue }
            for case let item as String in enumerator {
                guard scannedSuffixes.contains(where: item.hasSuffix) else { continue }
                // Node suites hold fixtures, like the unscanned Tests/ tree.
                guard !item.hasSuffix(".test.mjs") else { continue }
                let relative = root + "/" + item
                guard !relative.contains("Resources/Localization/") else { continue }
                files.append(relative)
            }
        }
        return files
    }

    private static let spanishAccentCharacters = CharacterSet(charactersIn: "¿¡áéíóúñÁÉÍÓÚÑ")
    private static let spanishProseNeedles = [
        " Ajustes", " grabación", " reunión", " hablante", " resumen", " transcripción",
        " micrófono", " carpeta", " presupuesto", " Listo", " Elige", " modelo(s)",
        " te preguntaron", " Texto de UI", " línea", "Pausar", "Reproducir"
    ]
    private static let documentationLiteralTriggers = CharacterSet(charactersIn: "`\"“«]")
    private static let documentationLiteralRegexes: [NSRegularExpression] = [
        #"`[^`]*`"#,
        #"\"[^\"]*\""#,
        #"“[^”]*”"#,
        #"«[^»]*»"#,
        #"\]\([^)]*\)"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    private static func looksSpanish(_ line: String) -> Bool {
        if line.rangeOfCharacter(from: spanishAccentCharacters) != nil {
            return true
        }
        return spanishProseNeedles.contains { line.contains($0) }
    }

    /// Removes code and quoted literals before applying the docs-language
    /// policy. Localized UI labels and bilingual fixtures are allowed only
    /// when they are clearly represented as literals rather than prose.
    private static func documentationProse(in line: String) -> String {
        guard line.rangeOfCharacter(from: documentationLiteralTriggers) != nil else {
            return line
        }
        var result = line
        for regex in documentationLiteralRegexes {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        return result
    }

    private static func looksLikeSpanishDocumentation(_ line: String) -> Bool {
        if line.rangeOfCharacter(from: spanishAccentCharacters) != nil {
            return true
        }
        let range = NSRange(line.startIndex..., in: line)
        return documentationWordRegex.numberOfMatches(in: line, range: range) >= 3
    }

    private static func isAllowedSpanishFixture(_ relative: String, line: String) -> Bool {
        isAllowedSpanishScriptFixture(relative, line: line)
            || isAllowedSpanishAskMemoryFixture(relative, line: line)
            || isAllowedSpanishAppFixture(relative, line: line)
            || isAllowedSpanishBenchmarkFixture(relative, line: line)
            || isAllowedSpanishDomainData(relative, line: line)
    }

    private static func isAllowedSpanishScriptFixture(
        _ relative: String,
        line: String
    ) -> Bool {
        if relative == "scripts/ask_quality.mjs" {
            // The canonical public Ask benchmark generator carries literal
            // Spanish fixture data. Comments and explanatory prose stay English.
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return line.contains(": `") || line.contains(".replaceAll(")
                || line.contains("const owners = [")
                || trimmed.hasPrefix("return `")
        }
        if relative == "scripts/retrieval_chunk_resource_fixture.mjs" {
            // The canonical resource fixture generator carries literal
            // Spanish fixture data. Comments and explanatory prose stay English.
            return line.trimmingCharacters(in: .whitespaces).hasPrefix("`")
        }
        if relative == "scripts/meeting_memory_graph_quality.mjs" {
            // The canonical Meeting Memory Graph generator carries literal
            // Spanish question/evidence fixture data. Explanatory prose stays English.
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return line.contains("questionSpanish:")
                || line.contains(": `")
                || trimmed.hasPrefix("`")
                || trimmed.hasPrefix("'")
                || trimmed.hasPrefix("\"")
                || trimmed.hasPrefix("return `")
        }
        if relative == "scripts/generate-live-question-training.mjs" {
            // The checked-in classifier corpus generator carries only quoted
            // bilingual training examples; comments and policy stay English.
            return line.trimmingCharacters(in: .whitespaces).hasPrefix("\"")
        }
        return false
    }

    private static func isAllowedSpanishAskMemoryFixture(
        _ relative: String,
        line: String
    ) -> Bool {
        // The exact blocker XCUITest deliberately verifies one Spanish
        // decision in both UI locales; all explanatory prose stays English.
        relative
            == "Sources/portavoz-app/AppServices+AskCommitmentBlockerUITestFixture.swift"
            && line.contains(
                "La revisión de seguridad debe aprobarse antes del rollout")
    }

    private static func isAllowedSpanishAppFixture(
        _ relative: String,
        line: String
    ) -> Bool {
        if relative == "Sources/portavoz-app/AppServices+AudioImportUITestFixture.swift" {
            return line.trimmingCharacters(in: .whitespaces) == "let text = \"No envíes 2. Don’t send 2.\""
        }
        if relative == "Sources/portavoz-app/AppServices+Showcase.swift" {
            // The -seed-showcase library is deliberately Spanish fictional
            // prose: the bilingual transcript is what the screenshot shows.
            return true
        }
        if relative == "Sources/portavoz-app/AppServices+ScaleBenchmark.swift" {
            // Disposable mixed-language content used only by the measured
            // large-detail fixture and its UI screenshot.
            return true
        }
        if relative == "Sources/portavoz-app/AppServices+LiveAssistUITestFixture.swift" {
            // Only the exact synthetic objective is bilingual, not its surrounding prose.
            return line.contains("Revisar la evidencia con el equipo y registrar los riesgos pendientes")
        }
        if relative == "Sources/portavoz-app/AppServices+UITestFixtures.swift" {
            // The deterministic Meeting Detail fixture deliberately carries
            // Spanish transcript, summary, and Companion evidence.
            return line.contains("Revisemos el presupuesto")
                || line.contains("El equipo revisó")
                || line.contains("Se revisará")
                || line.contains("Cerremos con los próximos")
                || line.contains("¿Cuándo es el rollout")
                || line.contains("te encargas del presupuesto")
                // Recipe-history UI fixture: a newer Standup snapshot must
                // remain visible instead of reverting to the General one.
                || line.contains("resumen de standup sigue visible")
                || line.contains("presupuesto de transcripción ya fue revisado")
        }
        if relative == "Sources/portavoz-app/AppServices+Ask.swift" {
            // The disposable Ask adapter returns deterministic Spanish seed
            // data so both locales verify answer content without a model.
            return line.contains("El presupuesto se revisó")
        }
        if relative == "Sources/portavoz-app/AppServices+InterviewAssist.swift" {
            // The disposable interview adapter mirrors the canonical public
            // Spanish source and answer without invoking a host model.
            return line.contains("Avisaría a la responsable de base de datos")
                || line.contains("Camila avisaría a la responsable de base de datos")
                || line.contains("minutos y congelaría escrituras")
        }
        if relative == "Sources/portavoz-app/AppServices+StartRecording.swift" {
            // The temp-store interview capture fixture mirrors the canonical
            // public Spanish transcript. Production explanatory prose remains English.
            return line.contains("Camila: Avisaría")
                || line.contains("en cinco minutos y congelaría")
                || line.contains("de reconstruir réplicas")
                || line.contains("Camila: No desactivaría alertas")
                || line.contains("¿Qué haría Camila primero")
                || line.contains("¿Puedes explicar por qué el despliegue pasó al viernes?")
        }
        if relative
            == "Sources/portavoz-app/ProductionSyncQualificationCorpus.swift" {
            // The exact production-sync evidence corpus deliberately carries
            // one public Spanish transcript segment; explanatory prose stays
            // English and every other Spanish source line remains rejected.
            return line.contains("Aprobamos el plan público de calificación.")
        }
        if relative == "Sources/portavoz-app/BenchMode.swift" {
            // Synthetic Spanish meeting fed to the --mlx-smoke in-app check.
            return line.contains("Revisemos el presupuesto")
                || line.contains("dólares")
                || line.contains("migración")
        }
        return false
    }

    private static func isAllowedSpanishBenchmarkFixture(
        _ relative: String,
        line: String
    ) -> Bool {
        if relative == "Sources/portavoz-cli/CLIBenchFTS.swift" {
            // Synthetic Spanish corpus + queries for the T4 FTS benchmark.
            return line.contains("presupuesto") || line.contains("qué acordamos")
                || line.contains("integración") || line.contains("diarización")
                || line.contains("reunión")
        }
        if relative == "Sources/portavoz-cli/CLIBenchScale.swift" {
            // Synthetic bilingual corpus and queries for the Band 4 scale
            // matrix; this is data, not public explanatory prose.
            return true
        }
        if relative == "Sources/portavoz-cli/CLIBenchRetrievalChunkEvidence.swift" {
            // Fixed public EN/ES warmup data verifies both language-specific
            // semantic paths before resource sampling.
            return line.contains("Preparación semántica pública")
        }
        if relative == "Sources/portavoz-cli/CLIAsk.swift", line.contains("qué") {
            return true
        }
        return false
    }

    private static func isAllowedSpanishDomainData(
        _ relative: String,
        line: String
    ) -> Bool {
        if relative == "Sources/ApplicationKit/BilingualSearchQueryExpander.swift" {
            // The explicit EN/ES search lexicon is runtime data, not public
            // source prose. Its comments and API documentation remain English.
            return line.contains("pair(")
        }
        if relative == "Sources/IntelligenceKit/SummaryOutputAdmission.swift" {
            // This exact line is a bilingual stop-word lexicon used as data by
            // evidence admission; all explanatory source prose remains English.
            return line.contains("acordo") && line.contains("reunión")
        }
        if relative == "Sources/portavoz-app/SettingsView.swift", line.contains("Español") {
            return true
        }
        if relative == "Sources/portavoz-app/SettingsView+Intelligence.swift",
            line.contains("Español") {
            // Native language name shown in the transcription-language pin.
            return true
        }
        if [
            "Sources/portavoz-app/MeetingDetailView.swift",
            "Sources/portavoz-app/MeetingDetailNotesSection.swift",
            "Sources/portavoz-app/MeetingGeneratedDocumentSection.swift",
        ].contains(relative), line.contains("Español") {
            // Native language name shown in Meeting Detail generation menus.
            return true
        }
        if relative == "Sources/ApplicationKit/MeetingRecap.swift" {
            // The recap speaks the MEETING's language (D136), so its section
            // labels are a bilingual content table rather than UI prose.
            // Explanatory source prose in this file stays English.
            return line.contains("reunión") || line.contains("transcripción")
                || line.contains("título")
        }
        if relative == "Sources/ApplicationKit/GitHubIssueSkill.swift" {
            // The reviewed issue scaffold follows the meeting-summary
            // language, so these exact Spanish labels are shared content,
            // not app UI or explanatory source prose.
            return line.contains("Tarea de reunión de")
                || line.contains("revisión explícita")
        }
        if relative == "Sources/IntelligenceKit/Companion.swift" {
            return line.contains("qué") || line.contains("cómo") || line.contains("¿")
                || line.contains("quién") || line.contains("cuál") || line.contains("cuánto")
                || line.contains("ana maría") || line.contains("podrías")
        }
        if relative == "Sources/ApplicationKit/MirrorStats.swift" {
            // The post-meeting mirror synthesis is bilingual and lives in a
            // pure module (no L10n): both languages are inlined by design.
            return line.contains("habitual") || line.contains("balance de habla")
                || line.contains("pregunta")
        }
        if relative == "Sources/IntelligenceKit/PromptFactory.swift" {
            // Provider-neutral prompt data includes bilingual few-shot examples
            // so chapter and meeting titles preserve the source language.
            return line.contains("Spanish (español)")
                || line.contains("repaso del presupuesto de transcripción")
                || line.contains("resumen sobre el presupuesto de transcripción")
        }
        if relative == "Sources/IntelligenceKit/SummaryFingerprint.swift", line.contains("José") {
            return true
        }
        if relative == "Sources/TranscriptionKit/VocabularyPrompt.swift",
            line.contains("En esta reunión hablamos de ") {
            return true
        }
        return false
    }
}
