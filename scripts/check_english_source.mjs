#!/usr/bin/env node
// Enforce the English-only public source and documentation prose policy on Linux
// during repository hygiene instead of spending a macOS Swift test slot.

import {existsSync, readdirSync, readFileSync} from 'node:fs';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));

const DOCUMENTATION_WORD_REGEX =
  /\b(el|la|los|las|una|para|con|sin|que|del|estado|actual|siguiente|fase|hecho|pendiente|implementado|captura|usuario|archivo|carpeta|modelo|prueba|objetivo|interfaz|calidad|versión|fecha)\b/gi;

const IGNORED_DOC_PREFIXES = Object.freeze(['plans/', 'tickets/']);
const IGNORED_DOC_FILES = new Set(['ROADMAP.md', 'refactor-20260714.md', 'STRATEGY-20260716.md']);

const ROOT_FILES = Object.freeze(['README.md', 'CLAUDE.md', 'Makefile', 'Package.swift', 'project.yml', '.swiftlint.yml']);
const SCANNED_ROOTS = Object.freeze(['scripts', 'Sources', '.github', 'packaging']);
const SCANNED_SUFFIXES = Object.freeze(['.swift', '.sh', '.py', '.mjs', '.yml', '.yaml', '.md', '.rb', '.entitlements']);

const SPANISH_ACCENT_REGEX = /[¿¡áéíóúñÁÉÍÓÚÑ]/;
const SPANISH_PROSE_NEEDLES = Object.freeze([
  ' Ajustes', ' grabación', ' reunión', ' hablante', ' resumen', ' transcripción',
  ' micrófono', ' carpeta', ' presupuesto', ' Listo', ' Elige', ' modelo(s)',
  ' te preguntaron', ' Texto de UI', ' línea', 'Pausar', 'Reproducir',
]);

const DOC_LITERAL_TRIGGER = /[`"“«\]]/;
const DOC_LITERAL_REGEXES = Object.freeze([
  /`[^`]*`/g,
  /"[^"]*"/g,
  /“[^”]*”/g,
  /«[^»]*»/g,
  /\]\([^)]*\)/g,
]);

function walkRelativeFiles(baseDir, prefix = '', out = []) {
  if (!existsSync(baseDir)) return out;
  for (const entry of readdirSync(baseDir, {withFileTypes: true})) {
    const rel = prefix ? `${prefix}/${entry.name}` : entry.name;
    const full = join(baseDir, entry.name);
    if (entry.isDirectory()) {
      walkRelativeFiles(full, rel, out);
    } else if (entry.isFile()) {
      out.push(rel);
    }
  }
  return out;
}

const REGEX_LITERAL = /\/(?:\\.|\[(?:\\.|[^\]\\])*\]|[^/\\\n[])+\/[a-z]*/g;
const STRING_LITERAL = /'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"|`(?:\\.|[^`\\])*`/g;

function withoutLiterals(line) {
  return line.replace(REGEX_LITERAL, '').replace(STRING_LITERAL, '');
}

// Invalid UTF-8 fails like the Swift reader did instead of decoding to U+FFFD.
function readUtf8(path) {
  return new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(path));
}

export function looksSpanish(text) {
  if (SPANISH_ACCENT_REGEX.test(text)) return true;
  return SPANISH_PROSE_NEEDLES.some(needle => text.includes(needle));
}

export function documentationProse(line) {
  if (!DOC_LITERAL_TRIGGER.test(line)) return line;
  let result = line;
  for (const regex of DOC_LITERAL_REGEXES) {
    result = result.replace(regex, '');
  }
  return result;
}

export function looksLikeSpanishDocumentation(prose) {
  if (SPANISH_ACCENT_REGEX.test(prose)) return true;
  const matches = prose.match(DOCUMENTATION_WORD_REGEX);
  return matches !== null && matches.length >= 3;
}

function isAllowedSpanishScriptFixture(relative, line) {
  const trimmed = line.trim();
  if (relative === 'scripts/ask_quality.mjs') {
    return line.includes(': `') || line.includes('.replaceAll(')
      || line.includes('const owners = [') || trimmed.startsWith('return `');
  }
  if (relative === 'scripts/retrieval_chunk_resource_fixture.mjs') {
    return trimmed.startsWith('`');
  }
  if (relative === 'scripts/meeting_memory_graph_quality.mjs') {
    return line.includes('questionSpanish:') || line.includes(': `')
      || trimmed.startsWith('`') || trimmed.startsWith("'")
      || trimmed.startsWith('"') || trimmed.startsWith('return `');
  }
  if (relative === 'scripts/generate-live-question-training.mjs') {
    return trimmed.startsWith('"');
  }
  if (relative === 'scripts/check_english_source.mjs') {
    // Its needles and word lists are literals; its comments and code stay English.
    return !looksSpanish(withoutLiterals(line));
  }
  return false;
}

function isAllowedSpanishAskMemoryFixture(relative, line) {
  return relative === 'Sources/portavoz-app/AppServices+AskCommitmentBlockerUITestFixture.swift'
    && line.includes('La revisión de seguridad debe aprobarse antes del rollout');
}

function isAllowedSpanishAppFixture(relative, line) {
  if (relative === 'Sources/portavoz-app/AppServices+AudioImportUITestFixture.swift') {
    return line.trim() === 'let text = "No envíes 2. Don’t send 2."';
  }
  if (relative === 'Sources/portavoz-app/AppServices+Showcase.swift') return true;
  if (relative === 'Sources/portavoz-app/AppServices+ScaleBenchmark.swift') return true;
  if (relative === 'Sources/portavoz-app/AppServices+LiveAssistUITestFixture.swift') {
    return line.includes('Revisar la evidencia con el equipo y registrar los riesgos pendientes');
  }
  if (relative === 'Sources/portavoz-app/AppServices+UITestFixtures.swift') {
    return [
      'Revisemos el presupuesto',
      'El equipo revisó',
      'Se revisará',
      'Cerremos con los próximos',
      '¿Cuándo es el rollout',
      'te encargas del presupuesto',
      'resumen de standup sigue visible',
      'presupuesto de transcripción ya fue revisado',
    ].some(needle => line.includes(needle));
  }
  if (relative === 'Sources/portavoz-app/AppServices+Ask.swift') {
    return line.includes('El presupuesto se revisó');
  }
  if (relative === 'Sources/portavoz-app/AppServices+InterviewAssist.swift') {
    return [
      'Avisaría a la responsable de base de datos',
      'Camila avisaría a la responsable de base de datos',
      'minutos y congelaría escrituras',
    ].some(needle => line.includes(needle));
  }
  if (relative === 'Sources/portavoz-app/AppServices+StartRecording.swift') {
    return [
      'Camila: Avisaría',
      'en cinco minutos y congelaría',
      'de reconstruir réplicas',
      'Camila: No desactivaría alertas',
      '¿Qué haría Camila primero',
      '¿Puedes explicar por qué el despliegue pasó al viernes?',
    ].some(needle => line.includes(needle));
  }
  if (relative === 'Sources/portavoz-app/ProductionSyncQualificationCorpus.swift') {
    return line.includes('Aprobamos el plan público de calificación.');
  }
  if (relative === 'Sources/portavoz-app/BenchMode.swift') {
    return ['Revisemos el presupuesto', 'dólares', 'migración'].some(needle => line.includes(needle));
  }
  return false;
}

function isAllowedSpanishBenchmarkFixture(relative, line) {
  if (relative === 'Sources/portavoz-cli/CLIBenchFTS.swift') {
    return ['presupuesto', 'qué acordamos', 'integración', 'diarización', 'reunión'].some(needle => line.includes(needle));
  }
  if (relative === 'Sources/portavoz-cli/CLIBenchScale.swift') return true;
  if (relative === 'Sources/portavoz-cli/CLIBenchRetrievalChunkEvidence.swift') {
    return line.includes('Preparación semántica pública');
  }
  if (relative === 'Sources/portavoz-cli/CLIAsk.swift' && line.includes('qué')) return true;
  return false;
}

function isAllowedSpanishDomainData(relative, line) {
  if (relative === 'Sources/ApplicationKit/BilingualSearchQueryExpander.swift') {
    return line.includes('pair(');
  }
  if (relative === 'Sources/IntelligenceKit/SummaryOutputAdmission.swift') {
    return line.includes('acordo') && line.includes('reunión');
  }
  if (relative === 'Sources/portavoz-app/SettingsView.swift' && line.includes('Español')) return true;
  if (relative === 'Sources/portavoz-app/SettingsView+Intelligence.swift' && line.includes('Español')) return true;
  if (
    [
      'Sources/portavoz-app/MeetingDetailView.swift',
      'Sources/portavoz-app/MeetingDetailNotesSection.swift',
      'Sources/portavoz-app/MeetingGeneratedDocumentSection.swift',
    ].includes(relative) && line.includes('Español')
  ) {
    return true;
  }
  if (relative === 'Sources/ApplicationKit/MeetingRecap.swift') {
    return ['reunión', 'transcripción', 'título'].some(needle => line.includes(needle));
  }
  if (relative === 'Sources/ApplicationKit/GitHubIssueSkill.swift') {
    return line.includes('Tarea de reunión de') || line.includes('revisión explícita');
  }
  if (relative === 'Sources/IntegrationsKit/MeetingExporter.swift') {
    const allowedLines = new Set([
      '/// the document\'s summary heading ("## Summary" / "## Resumen").',
      'return count == 1 ? "1 hablante" : "\\(count) hablantes"',
      'case .spanish: language == .spanish ? "español" : "Spanish"',
      'case .english: language == .spanish ? "inglés" : "English"',
      'return "traducción al \\(languageName(code)), hecha en este Mac"',
      'transcriptHeading: "Transcripción",',
      'provenanceHeading: "Procedencia de las correcciones de transcripción",',
      '"El texto corregido es una capa local. La transcripción aceptada y el audio original no cambian.",',
      'acceptedTranscriptRevision: "Revisión de la transcripción aceptada",',
      'correctionRevision: "Revisión de correcciones",',
      'correctedRowSources: "Fuentes de las líneas corregidas",',
      'vttProvenanceTitle: "NOTE Portavoz procedencia de las correcciones de transcripción",',
    ]);
    return allowedLines.has(line.trim());
  }
  if (relative === 'Sources/IntelligenceKit/Companion.swift') {
    return ['qué', 'cómo', '¿', 'quién', 'cuál', 'cuánto', 'ana maría', 'podrías'].some(needle => line.includes(needle));
  }
  if (relative === 'Sources/ApplicationKit/MirrorStats.swift') {
    return ['habitual', 'balance de habla', 'pregunta'].some(needle => line.includes(needle));
  }
  if (relative === 'Sources/IntelligenceKit/PromptFactory.swift') {
    return [
      'Spanish (español)',
      'repaso del presupuesto de transcripción',
      'resumen sobre el presupuesto de transcripción',
    ].some(needle => line.includes(needle));
  }
  if (relative === 'Sources/IntelligenceKit/SummaryFingerprint.swift' && line.includes('José')) return true;
  if (relative === 'Sources/TranscriptionKit/VocabularyPrompt.swift' && line.includes('En esta reunión hablamos de ')) return true;
  return false;
}

export function isAllowedSpanishFixture(relative, line) {
  return isAllowedSpanishScriptFixture(relative, line)
    || isAllowedSpanishAskMemoryFixture(relative, line)
    || isAllowedSpanishAppFixture(relative, line)
    || isAllowedSpanishBenchmarkFixture(relative, line)
    || isAllowedSpanishDomainData(relative, line);
}

export function filesToScan(root = ROOT) {
  const files = ROOT_FILES.filter(rel => existsSync(join(root, rel)));
  for (const dirName of SCANNED_ROOTS) {
    const dir = join(root, dirName);
    for (const item of walkRelativeFiles(dir).sort()) {
      if (!SCANNED_SUFFIXES.some(suffix => item.endsWith(suffix))) continue;
      if (item.endsWith('.test.mjs')) continue;
      const relative = `${dirName}/${item}`;
      if (relative.includes('Resources/Localization/')) continue;
      files.push(relative);
    }
  }
  return files;
}

export function findSourceProseFailures(root = ROOT) {
  const failures = [];
  for (const relative of filesToScan(root)) {
    const content = readUtf8(join(root, relative));
    if (!looksSpanish(content)) continue;
    const lines = content.split(/\r\n|\r|\n/);
    for (let i = 0; i < lines.length; i += 1) {
      const line = lines[i];
      if (!looksSpanish(line)) continue;
      if (isAllowedSpanishFixture(relative, line)) continue;
      failures.push(`${relative}:${i + 1}: ${line.trim()}`);
    }
  }
  return failures;
}

export function findDocumentationProseFailures(root = ROOT) {
  const docsDir = join(root, 'docs');
  if (!existsSync(docsDir)) return [];
  const items = walkRelativeFiles(docsDir)
    .filter(item =>
      item.endsWith('.md')
      && !IGNORED_DOC_FILES.has(item)
      && !IGNORED_DOC_PREFIXES.some(prefix => item.startsWith(prefix)))
    .sort();

  const failures = [];
  for (const item of items) {
    const lines = readUtf8(join(docsDir, item)).split(/\r\n|\r|\n/);
    let insideFence = false;
    for (let i = 0; i < lines.length; i += 1) {
      const line = lines[i];
      if (line.trim().startsWith('```')) {
        insideFence = !insideFence;
        continue;
      }
      if (insideFence) continue;
      const prose = documentationProse(line);
      if (looksLikeSpanishDocumentation(prose)) {
        failures.push(`docs/${item}:${i + 1}: ${line.trim()}`);
      }
    }
  }
  return failures;
}

// A missing or empty input fails instead of passing with nothing scanned.
export function missingInputs(root = ROOT) {
  const missing = ROOT_FILES.filter(rel => !existsSync(join(root, rel)));
  const scanned = filesToScan(root);
  for (const dirName of SCANNED_ROOTS) {
    if (!scanned.some(rel => rel.startsWith(`${dirName}/`))) missing.push(`${dirName}/ (no scanned files)`);
  }
  const docs = walkRelativeFiles(join(root, 'docs')).filter(item => item.endsWith('.md'));
  if (docs.length === 0) missing.push('docs/ (no Markdown files)');
  return missing;
}

export function main(argv = process.argv.slice(2), {root = ROOT, stderr = process.stderr} = {}) {
  if (argv.length > 0) {
    stderr.write('Usage: check_english_source.mjs\n');
    return 64;
  }
  const missing = missingInputs(root);
  if (missing.length > 0) {
    stderr.write(`English source check failed closed; missing inputs:\n${missing.join('\n')}\n`);
    return 1;
  }
  let sourceFailures;
  let docFailures;
  try {
    sourceFailures = findSourceProseFailures(root);
    docFailures = findDocumentationProseFailures(root);
  } catch (error) {
    stderr.write(`English source check failed closed: ${error?.message ?? error}\n`);
    return 1;
  }
  if (sourceFailures.length > 0) {
    stderr.write(`Spanish prose outside approved resources/fixtures:\n${sourceFailures.join('\n')}\n`);
  }
  if (docFailures.length > 0) {
    stderr.write(`Spanish explanatory prose under docs/. Quote intentional localized literals:\n${docFailures.join('\n')}\n`);
  }
  return sourceFailures.length === 0 && docFailures.length === 0 ? 0 : 1;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
