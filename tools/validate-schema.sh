#!/usr/bin/env bash
# Acceptance test for the ITR-2 upload JSON: validate it against the official AY schema.
#
# Usage:
#   ./tools/validate-schema.sh <return.json> <official-schema.json> [max_errors]
#
# The schema is JSON Schema draft-04 (additionalProperties:false everywhere). Zero errors is the
# acceptance bar; a non-zero exit means the file would be rejected. Zero errors is necessary but
# NOT sufficient: the utility's business-rule checks (references/json-output-and-utility.md, B) run
# on top of this.
#
# The official schema is NOT committed here: it is public, version-specific, and large. Download
# ITR-2_<AY>_Main_Vx.x.json from incometax.gov.in -> Downloads -> the AY's Offline Utility / Schema
# link, and pass its path as the second argument. Match the schema version to the AY you are filing.
set -uo pipefail

RETURN_JSON="${1:-}"
SCHEMA_JSON="${2:-}"
MAX_ERRORS="${3:-20}"

if [ -z "$RETURN_JSON" ] || [ -z "$SCHEMA_JSON" ]; then
  sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'
  exit 2
fi
[ -f "$RETURN_JSON" ] || { echo "no such return JSON: $RETURN_JSON"; exit 2; }
[ -f "$SCHEMA_JSON" ] || { echo "no such schema JSON: $SCHEMA_JSON"; exit 2; }

python3 - "$RETURN_JSON" "$SCHEMA_JSON" "$MAX_ERRORS" <<'PY'
import json, sys

return_path, schema_path, max_errors = sys.argv[1], sys.argv[2], int(sys.argv[3])
try:
    from jsonschema import Draft4Validator
except ImportError:
    sys.stderr.write("jsonschema not installed: pip install jsonschema\n")
    sys.exit(2)

with open(return_path) as fh:
    instance = json.load(fh)
with open(schema_path) as fh:
    schema = json.load(fh)

validator = Draft4Validator(schema)
errors = sorted(validator.iter_errors(instance), key=lambda e: list(e.path))
count = len(errors)

if count == 0:
    print("SCHEMA: 0 validation errors (draft-04). Acceptance test PASSED.")
    sys.exit(0)

print("SCHEMA: %d validation error(s). Acceptance test FAILED." % count)
for e in errors[:max_errors]:
    loc = "/".join(str(p) for p in e.path) or "(root)"
    print("  at %s: %s" % (loc, e.message.splitlines()[0]))
if count > max_errors:
    print("  ... and %d more" % (count - max_errors))
sys.exit(1)
PY
exit $?
