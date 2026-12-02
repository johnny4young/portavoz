import Foundation
import NaturalLanguage
import PortavozCore

/// Deterministic last-mile gates for model output. Provider-owned E-tags prove
/// identity, not relevance; durable evidence must also share distinctive
/// lexical material with the claim it purports to support, or align via
/// cross-lingual meeting equivalents, cognates, numbers, or named entities
/// when summarizing across languages.
enum SummaryEvidenceAdmission {
    private static let stopWords: Set<String> = [
        "about", "agreed", "meeting", "project", "team", "their", "there", "which",
        "acordo", "acordó", "equipo", "proyecto", "reunion", "reunión", "sobre"
    ]
    private static let minimumLanguageConfidence = 0.65
    private static let minimumCognatePrefixLength = 5

    /// ASCII-folded English <-> Spanish meeting vocabulary pairs so cross-lingual
    /// summaries preserve verified citations without admitting unrelated speech.
    private static let bilingualPairs: [(String, String)] = [
        ("budget", "presupuesto"), ("budget", "gastos"), ("spreadsheet", "hoja"),
        ("tomorrow", "manana"), ("today", "hoy"), ("yesterday", "ayer"),
        ("monday", "lunes"), ("tuesday", "martes"), ("wednesday", "miercoles"),
        ("thursday", "jueves"), ("friday", "viernes"), ("week", "semana"),
        ("month", "mes"), ("quarter", "trimestre"), ("noon", "mediodia"),
        ("morning", "manana"), ("afternoon", "tarde"), ("night", "noche"),
        ("deadline", "fecha"), ("schedule", "agenda"), ("calendar", "calendario"),
        ("database", "base"), ("migration", "migracion"), ("migrate", "migrar"),
        ("release", "lanzamiento"), ("launch", "lanzar"), ("deploy", "despliegue"),
        ("rollout", "despliegue"), ("ship", "entregar"), ("deliver", "entregar"),
        ("send", "enviar"), ("share", "compartir"), ("approve", "aprobar"),
        ("confirm", "confirmar"), ("cancel", "cancelar"), ("review", "revision"),
        ("review", "revisar"), ("check", "revisar"), ("update", "actualizacion"),
        ("updated", "actualizada"), ("updated", "actualizado"), ("fix", "arreglar"),
        ("test", "prueba"), ("build", "compilar"), ("merge", "fusionar"),
        ("branch", "rama"), ("code", "codigo"), ("server", "servidor"),
        ("file", "archivo"), ("folder", "carpeta"), ("screen", "pantalla"),
        ("audio", "audio"), ("voice", "voz"), ("speaker", "hablante"),
        ("owner", "responsable"), ("summary", "resumen"), ("notes", "notas"),
        ("action", "accion"), ("task", "tarea"), ("commitment", "compromiso"),
        ("decision", "decision"), ("blocker", "bloqueo"), ("risk", "riesgo"),
        ("scope", "alcance"), ("goal", "objetivo"), ("issue", "problema"),
        ("bug", "error"), ("crash", "fallo"), ("latency", "latencia"),
        ("memory", "memoria"), ("security", "seguridad"), ("privacy", "privacidad"),
        ("pricing", "precio"), ("price", "precio"), ("cost", "costo"),
        ("revenue", "ingresos"), ("invoice", "factura"), ("payment", "pago"),
        ("contract", "contrato"), ("proposal", "propuesta"), ("client", "cliente"),
        ("customer", "cliente"), ("sales", "ventas"), ("support", "soporte"),
        ("design", "diseno"), ("report", "reporte"), ("document", "documento"),
        ("roadmap", "hoja"), ("feedback", "comentarios"), ("hiring", "contratacion"),
        ("candidate", "candidato"), ("interview", "entrevista"), ("call", "llamada"),
        ("email", "correo"), ("message", "mensaje"), ("reminder", "recordatorio"),
        ("sync", "sincronizar"), ("backup", "respaldo"), ("search", "buscar"),
        ("export", "exportar"), ("import", "importar"), ("cloud", "nube"),
        ("prepare", "preparar"), ("finish", "terminar"), ("start", "empezar"),
        ("complete", "completar"), ("feature", "funcionalidad"), ("user", "usuario")
    ]

    private static let bilingualEquivalents: [String: Set<String>] = {
        var map: [String: Set<String>] = [:]
        for (english, spanish) in bilingualPairs {
            map[english, default: []].insert(spanish)
            map[spanish, default: []].insert(english)
        }
        return map
    }()

    static func validatedSegmentIDs(
        for statement: String,
        candidateIDs: [UUID],
        segmentsByID: [UUID: TranscriptSegment],
        targetLanguage: String? = nil
    ) -> [UUID] {
        var languageCache: [UUID: String?] = [:]
        let statementLang = highConfidenceLanguageCode(for: statement)
        return candidateIDs.filter { id in
            guard let segment = segmentsByID[id] else { return false }
            let evidenceLang: String?
            if let cached = languageCache[id] {
                evidenceLang = cached
            } else {
                let detected = highConfidenceLanguageCode(for: segment.text)
                languageCache[id] = detected
                evidenceLang = detected
            }
            return isGrounded(
                statement,
                in: segment.text,
                statementLanguage: statementLang,
                evidenceLanguage: evidenceLang,
                targetLanguage: targetLanguage)
        }
    }

    static func isGrounded(
        _ statement: String,
        in evidence: String,
        targetLanguage: String? = nil
    ) -> Bool {
        isGrounded(
            statement,
            in: evidence,
            statementLanguage: highConfidenceLanguageCode(for: statement),
            evidenceLanguage: highConfidenceLanguageCode(for: evidence),
            targetLanguage: targetLanguage)
    }

    private static func isGrounded(
        _ statement: String,
        in evidence: String,
        statementLanguage: String?,
        evidenceLanguage: String?,
        targetLanguage: String?
    ) -> Bool {
        let statementDistinctive = distinctiveTokens(in: statement)
        let evidenceDistinctive = distinctiveTokens(in: evidence)
        if !statementDistinctive.isEmpty,
           !statementDistinctive.isDisjoint(with: evidenceDistinctive) {
            return true
        }
        // Short named-entity grounding (e.g. "Call Ana" -> "Ana will call back")
        // handles concise commitments without >=5-char words.
        if !sharedProperNouns(statement: statement, evidence: evidence).isEmpty {
            return true
        }
        return isCrossLingualGrounded(
            statement: statement,
            evidence: evidence,
            statementLanguage: statementLanguage,
            evidenceLanguage: evidenceLanguage,
            targetLanguage: targetLanguage)
    }

    /// Admits a verified E-tag across distinct languages (e.g. EN <-> ES) only
    /// when the statement and segment share bilingual vocabulary equivalents or
    /// cognate stems, preventing hallucinated cross-lingual citations.
    private static func isCrossLingualGrounded(
        statement: String,
        evidence: String,
        statementLanguage: String?,
        evidenceLanguage: String?,
        targetLanguage: String?
    ) -> Bool {
        guard TranscriptContentPolicy.hasLexicalContent(statement),
              TranscriptContentPolicy.hasLexicalContent(evidence)
        else { return false }

        // Require actual detected languages to differ on a non-confusable pair
        // (prevents Spanish misclassified as Portuguese/Catalan from bypassing
        // monolingual grounding).
        let effectiveStatementLang = statementLanguage ?? normalizedLanguageCode(targetLanguage)
        guard let stmtLang = effectiveStatementLang,
              let evidLang = evidenceLanguage,
              areDistinctLanguages(stmtLang, evidLang)
        else { return false }

        let stmtTokens = Set(normalizedTokens(in: statement).filter { $0.count >= 3 && !stopWords.contains($0) })
        let evidTokens = Set(normalizedTokens(in: evidence).filter { $0.count >= 3 && !stopWords.contains($0) })
        guard !stmtTokens.isEmpty, !evidTokens.isEmpty else { return false }

        for token in stmtTokens {
            if let equivalents = bilingualEquivalents[token],
               !equivalents.isDisjoint(with: evidTokens) {
                return true
            }
            if token.count >= minimumCognatePrefixLength {
                let stem = token.prefix(minimumCognatePrefixLength)
                if evidTokens.contains(where: { $0.count >= minimumCognatePrefixLength && $0.hasPrefix(stem) }) {
                    return true
                }
            }
        }
        return false
    }

    private static func areDistinctLanguages(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return false }
        let iberianRomance: Set<String> = ["es", "pt", "ca", "gl"]
        if iberianRomance.contains(lhs) && iberianRomance.contains(rhs) {
            return false
        }
        let norwegian: Set<String> = ["nb", "nn", "no"]
        if norwegian.contains(lhs) && norwegian.contains(rhs) {
            return false
        }
        return true
    }

    private static func sharedProperNouns(statement: String, evidence: String) -> Set<String> {
        let statementNames = properNounTokens(in: statement)
        guard !statementNames.isEmpty else { return [] }
        let evidenceAll = Set(normalizedTokens(in: evidence))
        return statementNames.intersection(evidenceAll)
    }

    private static func properNounTokens(in text: String) -> Set<String> {
        let rawTokens = text.split { !$0.isLetter && !$0.isNumber }
        var result: Set<String> = []
        for (index, token) in rawTokens.enumerated() where index > 0 && token.count >= 3 {
            guard let first = token.first, first.isUppercase else { continue }
            let folded = String(token).folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: Locale(identifier: "en_US_POSIX"))
            if !stopWords.contains(folded) {
                result.insert(folded)
            }
        }
        return result
    }

    private static func highConfidenceLanguageCode(for text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 2)
        guard let top = hypotheses.max(by: { $0.value < $1.value }),
              top.key != .undetermined,
              top.value >= minimumLanguageConfidence
        else { return nil }
        return normalizedLanguageCode(top.key.rawValue)
    }

    private static func normalizedLanguageCode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed != "auto" else { return nil }
        return trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)
    }

    private static func distinctiveTokens(in text: String) -> Set<String> {
        Set(normalizedTokens(in: text).filter { token in
            let numeric = token.allSatisfy(\.isNumber)
            return numeric || (token.count >= 5 && !stopWords.contains(token))
        })
    }

    static func normalizedComparableText(_ text: String) -> String {
        normalizedTokens(in: text).joined(separator: " ")
    }

    /// A generated decision often carries an attribution prefix while the
    /// same generated task carries that identity in its separate owner field
    /// (`S2: "Use X"` versus `"Use X" — S2`). Compare their claim bodies,
    /// not their rendering shapes.
    static func normalizedStatementText(_ text: String) -> String {
        let withoutCoauthorMarker = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(
                of: #"^\s*▸\s*"#,
                with: "",
                options: .regularExpression)
        let withoutAttribution = withoutCoauthorMarker.replacingOccurrences(
            of: #"^\s*(?:[A-Za-z]\d+|Me|Them|Yo|Ellos|[\p{L}\p{M}'’.-]{2,40})\s*:\s*"#,
            with: "",
            options: [.regularExpression, .caseInsensitive])
        return normalizedComparableText(withoutAttribution)
    }

    private static func normalizedTokens(in text: String) -> [String] {
        let folded = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX"))
        return folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

/// A model can describe the same fact as both a decision and a task. Exact
/// copies are not actionable work and are rejected before markdown, task rows,
/// or evidence receive durable identities.
enum SummaryActionAdmission {
    private static let genericFillerPhrases: Set<String> = [
        "none",
        "n a",
        "na",
        "tbd",
        "no action items",
        "no action item",
        "no action items identified",
        "no action items were discussed",
        "no action items were identified",
        "no action items mentioned",
        "no pending actions",
        "nothing to report",
        "no commitments",
        "continue discussion",
        "continue the discussion",
        "follow up later",
        "stay aligned",
        "keep aligned",
        "ninguno",
        "ninguna",
        "sin pendientes",
        "no hay pendientes",
        "no se identificaron pendientes",
        "no hubo pendientes",
        "sin acciones",
        "sin tareas",
        "seguir revisando",
        "continuar la discusion",
        "dar seguimiento"
    ]

    static func admittedItems(
        _ items: [StructuredSummary.Item],
        sections: [StructuredSummary.Section],
        recipe: Recipe
    ) -> [StructuredSummary.Item] {
        let decisionCopies = normalizedDecisionBullets(sections: sections, recipe: recipe)
        var seen: Set<String> = []
        return items.filter { item in
            let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = SummaryEvidenceAdmission.normalizedComparableText(trimmed)
            guard TranscriptContentPolicy.hasLexicalContent(trimmed), !normalized.isEmpty else {
                return false
            }
            guard !genericFillerPhrases.contains(normalized) else { return false }
            guard seen.insert(normalized).inserted else { return false }
            let statement = SummaryEvidenceAdmission.normalizedStatementText(trimmed)
            return !decisionCopies.contains(normalized)
                && !decisionCopies.contains(statement)
        }
    }

    /// Owner and deadline values that name nobody and no date. Shared so an
    /// owner hint and a deadline are rejected by the same rule.
    static let placeholderValues: Set<String> = [
        "team", "everyone", "all", "someone", "tbd", "tba", "n/a", "na", "none", "unknown",
        "unassigned", "not specified", "no deadline",
        "equipo", "todos", "alguien", "nadie", "sin asignar", "ninguno", "ninguna",
        "sin fecha", "por definir", "no especificado", "pendiente"
    ]

    static func isPlaceholder(_ value: String) -> Bool {
        placeholderValues.contains(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// A lone word ("Deploy", "Facturar") is real work only once a grounded
    /// owner or a real deadline anchors it; decided after grounding.
    static func isSingleWord(_ text: String) -> Bool {
        SummaryEvidenceAdmission.normalizedComparableText(text).split(separator: " ").count < 2
    }

    private static func normalizedDecisionBullets(
        sections: [StructuredSummary.Section],
        recipe: Recipe
    ) -> Set<String> {
        guard sections.count == recipe.sections.count else { return [] }
        return Set(sections.enumerated().flatMap { index, section -> [String] in
            guard recipe.decisionSectionIndexes.contains(index) else { return [] }
            return section.bullets.flatMap { bullet in
                [
                    SummaryEvidenceAdmission.normalizedComparableText(bullet),
                    SummaryEvidenceAdmission.normalizedStatementText(bullet)
                ]
            }
        }.filter { !$0.isEmpty })
    }
}
