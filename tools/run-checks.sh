#!/usr/bin/env bash
# Runner for the fixture assertion files. Each non-comment, non-blank line of a checks*.txt is
# ONE jq boolean, evaluated with jq -e. A jq error is a FAILURE, never a pass.
#
# Usage:
#   ./tools/run-checks.sh <fixture-dir> <actual.json>   evaluate the dir's checks against real output
#   ./tools/run-checks.sh <fixture-dir>                 self-consistency smoke test vs expected.yaml
#   ./tools/run-checks.sh --all                         sweep every fixture dir, per-dir + grand total
#
# The no-actual.json mode reads the fixture's own expected.yaml as the target. That proves the
# checks parse and agree with the fixture's ground truth. It is NOT evidence the spec is correct.
# Real validation needs output computed from the fixture inputs by following the spec.
#
# YAML to JSON uses yq if present, else a python3 + PyYAML fallback (timestamps kept as strings).
# expected.yaml files keyed by a top-level `variants:` map are split into one target per variant,
# because one such file carries several independent outputs that the same checks run against.

set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

TMPROOT=$(mktemp -d "/tmp/run-checks.XXXXXX") || exit 2
trap 'rm -rf "$TMPROOT"' EXIT

banner() {
  echo "############################################################################"
  echo "#  SELF-CONSISTENCY SMOKE TEST ONLY. Target is the fixture's own"
  echo "#  expected.yaml, which is its ground truth, so this can only show that the"
  echo "#  checks parse and agree with what the fixture already asserts."
  echo "#  THIS IS NOT EVIDENCE THAT THE SPEC IS CORRECT."
  echo "#  Real validation requires actual computed output:"
  echo "#      ./tools/run-checks.sh <fixture-dir> actual.json"
  echo "############################################################################"
}

# yaml_to_json <in.yaml> <out.json>
yaml_to_json() {
  if command -v yq >/dev/null 2>&1; then
    yq -o=json '.' "$1" > "$2" 2>"$TMPROOT/yqerr"
  else
    python3 - "$1" "$2" <<'PY' 2>"$TMPROOT/yqerr"
import json, sys, yaml

class L(yaml.SafeLoader):
    pass
# Keep dates as plain strings so json.dump never sees a date object.
L.yaml_implicit_resolvers = {
    k: [(t, r) for (t, r) in v if t != 'tag:yaml.org,2002:timestamp']
    for k, v in L.yaml_implicit_resolvers.items()
}
with open(sys.argv[1]) as fh:
    doc = yaml.load(fh, Loader=L)
with open(sys.argv[2], 'w') as fh:
    json.dump(doc, fh, default=str)
PY
  fi
}

# Emit "<label>\t<json-path>" lines for the targets of a fixture dir.
build_targets() {
  local dir="$1" actual="$2" slot="$3"
  : > "$slot"
  if [ -n "$actual" ]; then
    echo -e "actual\t$actual" >> "$slot"
    return 0
  fi
  local exp="$dir/expected.yaml"
  if [ ! -f "$exp" ]; then
    echo "  SKIP: no expected.yaml and no actual.json in $dir"
    return 1
  fi
  local full="$TMPROOT/$(echo "$dir" | tr '/' '_').json"
  if ! yaml_to_json "$exp" "$full"; then
    echo "  ERROR: could not convert $exp to JSON"
    sed 's/^/    /' "$TMPROOT/yqerr" 2>/dev/null
    return 1
  fi
  # A variants-keyed expectation carries several outputs; run the checks against each.
  local vkeys
  vkeys=$(jq -r 'if (type == "object" and (.variants | type) == "object") then (.variants | keys_unsorted[]) else empty end' "$full" 2>/dev/null)
  if [ -z "$vkeys" ]; then
    echo -e "expected.yaml\t$full" >> "$slot"
  else
    while IFS= read -r k; do
      [ -z "$k" ] && continue
      local vf="$full.$k"
      jq --arg k "$k" '.variants[$k]' "$full" > "$vf" || return 1
      echo -e "expected.yaml[$k]\t$vf" >> "$slot"
    done <<< "$vkeys"
  fi
  return 0
}

# run_dir <dir> <actual-or-empty> <verbose 0|1>
# Sets globals D_PASS D_FAIL D_LINES.
run_dir() {
  local dir="$1" actual="$2" verbose="$3"
  D_PASS=0; D_FAIL=0; D_LINES=0

  local files=()
  [ -f "$dir/checks.txt" ] && files+=("$dir/checks.txt")
  while IFS= read -r extra; do
    [ -n "$extra" ] && files+=("$extra")
  done < <(find "$dir" -maxdepth 1 -name 'checks-*.txt' | sort)
  if [ ${#files[@]} -eq 0 ]; then
    [ "$verbose" -eq 1 ] && echo "  no checks*.txt in $dir"
    return 0
  fi

  local slot="$TMPROOT/targets"
  build_targets "$dir" "$actual" "$slot" || { D_FAIL=1; return 1; }

  local cf lineno line label tjson rc err decl sub
  while IFS= read -r target; do
    label=${target%%$'\t'*}
    tjson=${target#*$'\t'}
    for cf in "${files[@]}"; do
      # A checks file may name its own subtree with a `# target: <jq-path>` header.
      # Without it, checks run against the whole document, which mis-pairs a fixture
      # whose expected.yaml holds several outputs under keys other than `variants:`.
      decl=$(sed -n '1,8p' "$cf" | sed -n 's/^#[[:space:]]*target:[[:space:]]*//p' | head -1)
      if [ -n "$decl" ] && [ -z "$actual" ]; then
        sub="$tjson.$(echo "$decl" | tr -cd 'A-Za-z0-9_')"
        if ! jq -e "$decl" "$tjson" > "$sub" 2>/dev/null; then
          [ "$verbose" -eq 1 ] && echo "--- $cf  SKIP: declared target $decl absent from $label"
          continue
        fi
        tjson_use="$sub"; label_use="$label$decl"
      else
        tjson_use="$tjson"; label_use="$label"
      fi
      [ "$verbose" -eq 1 ] && echo "--- $cf  vs  $label_use"
      lineno=0
      while IFS= read -r line || [ -n "$line" ]; do
        lineno=$((lineno + 1))
        case "$line" in ''|'#'*) continue;; esac
        [ -z "${line//[[:space:]]/}" ] && continue
        err="$TMPROOT/jqerr"
        jq -e "$line" "$tjson_use" >/dev/null 2>"$err"
        rc=$?
        D_LINES=$((D_LINES + 1))
        if [ "$rc" -eq 0 ]; then
          D_PASS=$((D_PASS + 1))
          [ "$verbose" -eq 1 ] && printf 'PASS  %s:%d\n' "$cf" "$lineno"
        elif [ "$rc" -eq 1 ]; then
          D_FAIL=$((D_FAIL + 1))
          [ "$verbose" -eq 1 ] && printf 'FAIL  %s:%d  (false/null)  %s\n' "$cf" "$lineno" "$line"
        else
          # A jq error is a failure. Never let an abort read as a pass.
          D_FAIL=$((D_FAIL + 1))
          [ "$verbose" -eq 1 ] && printf 'FAIL  %s:%d  (jq error rc=%d) %s\n       %s\n' \
            "$cf" "$lineno" "$rc" "$line" "$(head -1 "$err")"
        fi
      done < "$cf"
    done
  done < "$slot"
  return 0
}

# --------------------------------------------------------------------------- main
if [ $# -lt 1 ]; then
  grep '^#' "$0" | sed -n '2,12p' | sed 's/^# \{0,1\}//'
  exit 2
fi

if [ "$1" = "--all" ]; then
  banner
  echo
  G_PASS=0; G_FAIL=0; G_LINES=0; G_DIRS=0
  while IFS= read -r dir; do
    run_dir "$dir" "" 0
    G_PASS=$((G_PASS + D_PASS)); G_FAIL=$((G_FAIL + D_FAIL)); G_LINES=$((G_LINES + D_LINES))
    G_DIRS=$((G_DIRS + 1))
    printf '%-52s assertions %4d  pass %4d  fail %4d\n' "$dir" "$D_LINES" "$D_PASS" "$D_FAIL"
  done < <(find fixtures -name 'checks*.txt' -exec dirname {} \; | sort -u)
  echo
  printf 'GRAND TOTAL  dirs %d  assertions %d  pass %d  fail %d\n' "$G_DIRS" "$G_LINES" "$G_PASS" "$G_FAIL"
  [ "$G_FAIL" -eq 0 ] || exit 1
  exit 0
fi

DIR="${1%/}"
ACTUAL="${2:-}"
[ -d "$DIR" ] || { echo "not a directory: $DIR"; exit 2; }
if [ -n "$ACTUAL" ]; then
  [ -f "$ACTUAL" ] || { echo "no such file: $ACTUAL"; exit 2; }
  echo "target: $ACTUAL (computed output)"
else
  banner
fi
echo

run_dir "$DIR" "$ACTUAL" 1
echo
printf 'TOTAL  %s  assertions %d  pass %d  fail %d\n' "$DIR" "$D_LINES" "$D_PASS" "$D_FAIL"
[ "$D_FAIL" -eq 0 ] || exit 1
exit 0
