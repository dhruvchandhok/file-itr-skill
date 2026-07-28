# filing-indian-itr

A reusable Claude Code **skill** for preparing a non-trivial Indian income-tax return (AY 2026-27 / FY 2025-26): multiple Form-16s, capital gains (Indian and foreign shares, RSUs/ESPPs), foreign assets (Schedule FA), foreign dividends and foreign tax credit (Form 67), and old-vs-new regime selection.

It is a **skill, not a workflow**: the value is reusable *instructions* that Claude follows turn by turn with a human in the loop, once per person per year. It guides preparation and reconciliation; the human logs into the e-filing portal and files. It is not tax advice and does not replace a CA, which is strongly advised for any return with foreign assets.

## Use it

Point Claude Code at this repo (or install into a skills directory) and start with:
> Help me file my ITR for this year — I have N Form-16s, sold shares, and have foreign assets.

Claude reads `SKILL.md` and works through the 8-step flow, pulling detail from `references/` as needed.

## Layout

```
SKILL.md                              # Overview + the 8-step flow + common mistakes
references/
  itr-form-selection.md               # Residential status → correct ITR form
  document-checklist.md               # What to gather before entry
  regime-comparison.md                # Old vs new slabs, deductions, how to compare
  capital-gains.md                    # STCG/LTCG, foreign shares/RSUs, carry-forward
  foreign-assets-and-ftc.md           # Schedule FA, FSI/TR, Form 67 FTC
  reconciliation-and-filing.md        # Multi-Form-16 consolidation, AIS/26AS tie-out, filing
```

## Fixture checks

`fixtures/*/*/checks.txt` holds one jq boolean per line. Run them with `./tools/run-checks.sh <fixture-dir> <actual.json>` against output computed from the fixture inputs, or `./tools/run-checks.sh --all` to sweep every fixture and reproduce the assertion count. Run with no `actual.json` and the target is the fixture's own `expected.yaml`, which is a self-consistency smoke test only and is not evidence that the spec is correct.

## Data privacy

Real documents and figures go in a local `inputs/` directory that is **gitignored and must never be committed**. See `.gitignore`. A repo pushed with real personal data cannot be reliably un-published.

## Maintenance

Slabs, rates, and rules change every Budget. The numbers here are pinned to **AY 2026-27** and sourced from the Income Tax Department's official "Returns/Forms applicable" page. Re-verify against that page each year before filing.
