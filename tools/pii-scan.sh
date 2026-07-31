#!/usr/bin/env bash
# Mechanical PII gate. Runs over staged files; non-zero exit blocks the commit.
# Deliberately regex-only: an earlier design used a hash denylist built from the real
# documents, which is itself a queryable oracle for low-entropy values like rupee amounts.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
fail=0
note() { echo "PII-FAIL: $1"; fail=1; }

files=$(git diff --cached --name-only --diff-filter=ACM)
[ -z "$files" ] && { echo "PII: nothing staged"; exit 0; }

# Synthetic-only allowlists. Fixtures must draw identifiers from these patterns.
ALLOW_PAN='^(AAAPZ[0-9]{4}Q|BBBPY[0-9]{4}R|CCCPX[0-9]{4}S)$'
ALLOW_TAN='^(MUMX[0-9]{5}Z|DELX[0-9]{5}Y|BLRX[0-9]{5}W)$'

for f in $files; do
  [ -f "$f" ] || continue
  case "$f" in *.sh) continue;; esac

  # PAN: 5 alpha, 4 digit, 1 alpha
  while read -r m; do
    [ -z "$m" ] && continue
    echo "$m" | grep -Eq "$ALLOW_PAN" || note "$f: non-allowlisted PAN-shaped token '$m'"
  done < <(grep -oE '\b[A-Z]{5}[0-9]{4}[A-Z]\b' "$f" | sort -u)

  # TAN: 4 alpha, 5 digit, 1 alpha
  while read -r m; do
    [ -z "$m" ] && continue
    echo "$m" | grep -Eq "$ALLOW_TAN" || note "$f: non-allowlisted TAN-shaped token '$m'"
  done < <(grep -oE '\b[A-Z]{4}[0-9]{5}[A-Z]\b' "$f" | sort -u)

  # Aadhaar: any 12-digit run, spaced or not. Fixtures must use masked XXXX XXXX NNNN.
  grep -Eq '\b[0-9]{4}[ -]?[0-9]{4}[ -]?[0-9]{4}\b' "$f" \
    && note "$f: 12-digit Aadhaar-shaped run (use masked XXXX XXXX NNNN)"

  # Bank / demat / loan account: bare digit runs of 9-18
  grep -Eq '\b[0-9]{9,18}\b' "$f" \
    && note "$f: bare 9-18 digit run (account-number shaped)"

  # IFSC
  grep -Eq '\b[A-Z]{4}0[A-Z0-9]{6}\b' "$f" && note "$f: IFSC-shaped token"

  # US SSN / ITIN (NNN-NN-NNNN). Never allowed in a fixture; W-8BEN carries a real one.
  grep -Eq '\b[0-9]{3}-[0-9]{2}-[0-9]{4}\b' "$f" && note "$f: SSN/ITIN-shaped token"

  # US employer identification number / corporation tax id (NN-NNNNNNN). Fixtures use 00-SYN0000.
  while read -r m; do
    [ -z "$m" ] && continue
    echo "$m" | grep -Eq '^00-SYN0000$' || note "$f: non-allowlisted US EIN-shaped token '$m'"
  done < <(grep -oE '\b[0-9]{2}-[0-9]{7}\b' "$f" | sort -u)

  # CUSIP (9 alnum, letters+digits). Fixtures use SYN000000. Real ones are issuer identifiers.
  grep -Eq '\bCUSIP:? *[0-9A-Z]{9}\b' "$f" && ! grep -Eq 'CUSIP:? *SYN000000' "$f" && note "$f: CUSIP-shaped token"

  # e-Stamp certificate number. Real ones are IN-<state><long run>; fixtures use IN-SY######Z.
  while read -r m; do
    [ -z "$m" ] && continue
    echo "$m" | grep -Eq '^IN-SY[0-9]{6}Z$' || note "$f: non-allowlisted e-Stamp certificate '$m'"
  done < <(grep -oE '\bIN-[A-Z0-9]{8,}\b' "$f" | sort -u)

  # Loan account numbers. Fixtures use LNSYN######; the bare digit-run rule catches real ones.
  grep -Eq '\bLN[0-9]{7,}\b' "$f" && note "$f: digit-run loan account (use LNSYN######)"

  # Contact details
  grep -Eq '\b(\+91[ -]?)?[6-9][0-9]{9}\b' "$f" && note "$f: Indian mobile-shaped number"
  grep -Eqi '[a-z0-9._%+-]+@[a-z0-9.-]+\.(com|in|org|net)' "$f" && note "$f: email address"

  # Fixture inputs and expectations must be self-declaring
  case "$f" in
    fixtures/ais/*/src.txt|fixtures/ais/*/tis.txt|fixtures/ais/*/expected.yaml|\
    fixtures/hp/*/cert.txt|fixtures/hp/*/facts.yaml|fixtures/hp/*/expected.yaml|\
    fixtures/rent/*/agreement.txt|fixtures/rent/*/facts.yaml|fixtures/rent/*/expected.yaml|\
    fixtures/form26as/*/src.txt|fixtures/form26as/*/facts.yaml|fixtures/form26as/*/expected.yaml|\
    fixtures/form26as/*/ais.json|fixtures/form26as/*/form16.json|\
    fixtures/prior-itr/*/src.json|fixtures/prior-itr/*/facts.yaml|fixtures/prior-itr/*/expected.yaml|\
    fixtures/recon/*/facts.yaml|fixtures/recon/*/expected.yaml|fixtures/recon/*/prefill.json|\
    fixtures/al/*/facts.yaml|fixtures/al/*/expected.yaml|\
    fixtures/ftc/*/facts.yaml|fixtures/ftc/*/expected.yaml|fixtures/ftc/*/form1042s-*.txt|\
    fixtures/os/*/facts.yaml|fixtures/os/*/expected.yaml|\
    fixtures/cg/*/facts.yaml|fixtures/cg/*/expected.yaml|\
    fixtures/json-output/*/facts.yaml|fixtures/json-output/*/expected.yaml)
      grep -q 'SYNTHETIC' "$f" || note "$f: missing SYNTHETIC banner"
      ;;
  esac
done

# Nothing may reference the real-document drop zone. This script names it, so it is exempt.
for f in $files; do
  [ -f "$f" ] || continue
  case "$f" in tools/pii-scan.sh) continue;; esac
  grep -q 'Desktop/itr' "$f" && note "$f: references the real-document path"
done

[ "$fail" -eq 0 ] && echo "PII: clean ($(echo "$files" | wc -l | tr -d ' ') files)"
exit "$fail"
