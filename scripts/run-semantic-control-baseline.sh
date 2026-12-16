#!/usr/bin/env bash
# Collect three alternating clean semantic matrices for the canonical current
# control and the separate three-query-variant diagnostic, then retain only
# their validated content-free aggregate receipts.
set -euo pipefail

TOOL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE_ROOT="${PORTAVOZ_SEMANTIC_SOURCE_ROOT:-$TOOL_ROOT}"
if ! ROOT="$(cd "$SOURCE_ROOT" 2>/dev/null && pwd)"; then
    echo "error: PORTAVOZ_SEMANTIC_SOURCE_ROOT must be a readable directory" >&2
    exit 64
fi
RUNNER="$TOOL_ROOT/scripts/run-semantic-scale-baseline.sh"
MANIFEST_TOOL="$TOOL_ROOT/scripts/semantic_scale_manifest.mjs"
TEMP_ROOT_CANDIDATE="${TMPDIR:-/tmp}"
if ! TEMP_ROOT="$(cd "$TEMP_ROOT_CANDIDATE" 2>/dev/null && pwd)" ||
    [[ ! -w "$TEMP_ROOT" ]]; then
    echo "error: TMPDIR must be a writable directory" >&2
    exit 64
fi
CANONICAL_OUTPUT="${1:-$TEMP_ROOT/portavoz-semantic-current-control.json}"
DIAGNOSTIC_OUTPUT="${2:-$TEMP_ROOT/portavoz-semantic-three-variant.json}"

node --input-type=module -e '
import {resolve} from "node:path";

if (resolve(process.argv[1]) === resolve(process.argv[2])) {
  console.error("error: semantic control outputs must be different paths");
  process.exit(64);
}
' "$CANONICAL_OUTPUT" "$DIAGNOSTIC_OUTPUT"

if ! PARTS="$(mktemp -d "$TEMP_ROOT/portavoz-semantic-control.XXXXXX")"; then
    echo "error: unable to allocate semantic control workspace" >&2
    exit 73
fi
trap 'rm -rf "$PARTS"' EXIT

cd "$ROOT"
node "$MANIFEST_TOOL" source \
    --root "$ROOT" \
    --output "$PARTS/source-before.json"
node --input-type=module -e '
import {readFileSync} from "node:fs";

const source = JSON.parse(readFileSync(process.argv[1], "utf8"));
if (!source.worktreeClean) {
  console.error("error: repeated semantic control requires a clean worktree");
  process.exit(64);
}
' "$PARTS/source-before.json"

for observation in 1 2 3; do
    PORTAVOZ_SEMANTIC_SCALE_SIZES=1000,10000,50000,100000 \
        PORTAVOZ_SEMANTIC_SCALE_RUNS=20 \
        PORTAVOZ_SEMANTIC_SCALE_VARIANTS=1 \
        PORTAVOZ_SEMANTIC_SOURCE_ROOT="$ROOT" \
        "$RUNNER" "$PARTS/canonical-$observation.json"
    PORTAVOZ_SEMANTIC_SCALE_SIZES=1000,10000,50000,100000 \
        PORTAVOZ_SEMANTIC_SCALE_RUNS=20 \
        PORTAVOZ_SEMANTIC_SCALE_VARIANTS=3 \
        PORTAVOZ_SEMANTIC_SOURCE_ROOT="$ROOT" \
        "$RUNNER" "$PARTS/three-variant-$observation.json"
done

node "$MANIFEST_TOOL" baseline \
    "$PARTS"/canonical-{1,2,3}.json \
    --output "$PARTS/canonical-aggregate.json"
node "$MANIFEST_TOOL" baseline \
    "$PARTS"/three-variant-{1,2,3}.json \
    --output "$PARTS/three-variant-aggregate.json"

node "$MANIFEST_TOOL" source \
    --root "$ROOT" \
    --output "$PARTS/source-after.json"
if ! cmp -s "$PARTS/source-before.json" "$PARTS/source-after.json"; then
    echo "error: worktree changed during repeated semantic control collection" >&2
    exit 64
fi

# Validate both receipts before publishing either one. The helper's atomic
# owner-only writer keeps a failed or interrupted publication from truncating
# an existing receipt.
node --input-type=module -e '
import {pathToFileURL} from "node:url";

const [toolPath, src0, dst0, src1, dst1] = process.argv.slice(1);
const module = await import(pathToFileURL(toolPath).href);
const pairs = [[src0, dst0], [src1, dst1]];
const validated = pairs.map(([source, destination], index) => {
  const document = module.readJson(source, "control receipt " + index);
  module.validateControlBaseline(document, "control receipt " + index);
  return [destination, document];
});
for (const [destination, document] of validated) {
  module.writeJson(destination, document);
}
' \
    "$MANIFEST_TOOL" \
    "$PARTS/canonical-aggregate.json" "$CANONICAL_OUTPUT" \
    "$PARTS/three-variant-aggregate.json" "$DIAGNOSTIC_OUTPUT"

echo "Semantic current-control receipt verified: $CANONICAL_OUTPUT"
echo "Semantic three-variant diagnostic verified: $DIAGNOSTIC_OUTPUT"
