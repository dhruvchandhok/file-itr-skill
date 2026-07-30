# Prior-year ITR Parser Spec (v0)

Turns a **filed ITR-2 JSON** (the "Download JSON" of the immediately preceding year's return) into a
**carry-forward and continuity feed** for the target year's ITR-2, **AY 2026-27 / FY 2025-26** (so the
prior return is AY 2025-26).

This file is **methodology only**. It carries statutory rules, schema paths, and field shapes. It must
never contain a real PAN, name, amount, date, or country. Every example is an abstract placeholder or a
synthetic allowlisted token. Schema paths live in `prior-itr-schema.md`, the only schema source.

Convention, aligned with the sibling parsers: every field that cannot be found is `null`, never `0`.
`0` means "found and it was zero" (a head with a real zero carry-forward). The input is already
structured JSON; there is **no** OCR / column-cut step. The value this parser adds is **interpretation**:
aging each carry-forward layer, tracking the 8-AY expiry, and signalling regime and disclosure
continuity.

This parser **owns** the brought-forward loss ledger the target return consumes. It **feeds**
`rsu-equity-parser.md` (prior FA lots for `fa_initial_value`), the capital-gains and house-property
computations (b/f loss layers), and the regime comparison (old-regime continuity). It **consumes**
nothing; it is a source.

Pipeline order is **mandatory**:

```
0.  Input contract + envelope/AY check (run first)
1.  Filing status + regime extraction
2.  Schedule CFL layer extraction (per originating AY, per head)
3.  Timely-filing carry-forward validity gate
4.  8-AY expiry aging
5.  Schedule BFLA/CYLA already-absorbed reconciliation
6.  Schedule FA prior-baseline (continuity + RSU feed)
7.  Schedule AL prior-baseline
8.  Flag taxonomy
9.  Output JSON schema
10. Deliberately deferred
```

**Statutory core (frozen).**

- **Carry-forward is per originating AY, not per total.** Each loss layer carries its own originating
  AY and `DateOfFiling`; the 8-AY expiry is measured on the layer, never on `TotalLossCFSummary`.
- **Head-locked set-off.** A brought-forward **house-property** loss sets off **only against
  house-property income** in later years; **STCL** against STCG then LTCG; **LTCL** against LTCG only;
  race-horse loss against race-horse income (4-AY window). Heads are never merged.
- **Regime gate.** A brought-forward loss that requires old-regime treatment (house-property loss,
  and any set-off barred under s.115BAC) is usable in the target year **only if the target year is
  filed under the old regime**. The prior year's `OptOutNewTaxRegime` is a continuity signal, not a
  binding on the target year.
- **Timely-filing gate.** Capital and other non-HP losses carry forward **only if the originating
  return was filed within the s.139(1) due date**. A layer from a belated (139(4)) return is flagged
  as an **invalid** capital-loss carry-forward; house-property loss is **not** subject to this bar.
- **Read-as-filed.** The parser reports the filed figures; it does not recompute the prior year or
  correct a filed error. A discrepancy is noted, never silently adjusted.
- **Disclosure continuity runs toward under-disclosure.** A foreign asset in the prior Schedule FA
  that is still held must reappear in the target FA; the parser surfaces the prior set so a dropped
  asset is caught (Black Money Act exposure). The opposite direction, an asset held in a prior year but never disclosed in that year's FA, cannot be seen from the prior return alone; it is caught by the target-year full-account sweep (`foreign-assets-and-ftc.md`), whose remedy for the closed prior AY is ITR-U (s.139(8A)), not a revised return.

---

## 0. Input contract (RUN FIRST)

| Input | Cardinality | Status | Role |
|---|---|---|---|
| **prior ITR JSON** | one | required | The filed return. Envelope `ITR.ITR2`. |
| **target AY** | one | required | The year being prepared (AY 2026-27); the prior return must be AY 2026-27 minus one. |

If the envelope is not `ITR.ITR2` (an ITR-1/3/4 return), raise blocking `NON_ITR2_ENVELOPE` and abort:
this parser handles ITR-2 only. If the prior return's AY is not exactly one year before the target,
raise blocking `WRONG_PRIOR_AY` (a two-year-old return under-states nothing but mis-ages every layer).

---

## 1. Filing status + regime

From `PartA_GEN1.FilingStatus` (`prior-itr-schema.md` section 2):

```
regime = OptOutNewTaxRegime == "Y" ? "old" : "new"    # Y = opted OUT of new => OLD
return_section = map(ReturnFileSec)                     # emit the section string: 11 -> "139(1)" timely, 12 -> "139(4)" belated
residential_status = ResidentialStatus                  # RES | NOR | NRI
```

Emit `regime_continuity`: the prior regime, and a `target_regime_required_for_bf_loss: "old"` marker
whenever any brought-forward layer is HP loss or otherwise old-regime-only, so the target-year regime
choice sees the constraint.

---

## 2. Schedule CFL layer extraction

Read every `LossCF*` layer (`prior-itr-schema.md` section 3) into an aged ledger. One entry per
(originating AY, head):

```
cfl_layer = {
  originating_ay:   string,        # e.g. "2024-25"; derived from the layer's position + DateOfFiling
  date_of_filing:   date,          # the layer's DateOfFiling
  head:             "hp" | "stcl" | "ltcl" | "race_horse",
  amount_inr:       number,        # the head figure (TotalHPPTILossCF etc.)
  filed_section:    string|null    # 139(1)/139(4) of the ORIGINATING return, where derivable
}
```

The target-year brought-forward total per head = `sum(cfl_layer.amount where head)` taken from
`TotalLossCFSummary`, cross-checked against the sum of the individual layers (raise
`CFL_LAYER_SUM_MISMATCH`, warn, if the summary and the layers disagree beyond `tol`).

---

## 3. Timely-filing carry-forward validity gate

For each capital-loss layer (`stcl`/`ltcl`) **and each race-horse layer**: if the originating return's
section is 139(4) (belated), the carry-forward is **invalid**; mark `valid_cf: false` and raise
`INVALID_CAPITAL_LOSS_CF` for a capital layer or `INVALID_RACE_HORSE_LOSS_CF` for a race-horse layer
(both blocking): s.80 read with s.139(3) forfeits carry-forward of s.74(1)/74(3) capital losses and the
s.74A(3) race-horse loss when the return is belated. House-property loss layers are **exempt**
(`valid_cf: true` regardless of section): s.71B is absent from the s.80 / s.139(3) list, so an HP loss
carries forward even from a belated return. Where the originating section is not derivable from the JSON,
leave `valid_cf: null` and raise `CF_VALIDITY_UNVERIFIED` (warn), never assume valid.

---

## 4. 8-AY expiry aging

For each layer, `expires_after_ay = originating_ay + 8` (race-horse: +4). Relative to the target AY:

- `expiring_this_year`: the target AY is the last usable year -> `LOSS_EXPIRING` (warn), use-it-or-lose.
- `already_expired`: window closed before the target AY -> `LOSS_EXPIRED` (blocking): must not be
  carried into the target return.
- otherwise `live`.

Aging is per layer; a total that mixes live and expiring layers reports each layer's status, never a
single verdict.

---

## 5. Schedule BFLA / CYLA already-absorbed reconciliation

From the prior return's `ScheduleBFLA` / `ScheduleCYLA` (`prior-itr-schema.md` section 4), record what
the prior return already set off, and assert the carried-forward total is consistent:
`TotalOfBFLossesEarlierYrs - AdjTotBFLossInBFLA + CurrentAYloss == TotalLossCFSummary` per head within
`tol`. A break raises `CFL_ROLLFORWARD_MISMATCH` (warn); the parser reports the filed
`TotalLossCFSummary` as authoritative and does not recompute.

---

## 6. Schedule FA prior-baseline

Emit each prior FA row (`DetailsOthAssets[]` / `DetailsForeignEquityDebtInterest[]` / custodial) as a
continuity record:

```
fa_prior_lot = {
  country:            string,
  nature_of_asset:    string,
  ownership:          string,
  date_of_acquisition:date,
  initial_value_inr:  number,      # the prior-year acquisition baseline (Schedule FA "Total Investment")
  income_derived_inr: number|null,
  still_held:         null          # unknown from the prior return alone; the target year resolves it
}
```

- `initial_value_inr` + `date_of_acquisition` are the evidenced **prior-year acquisition baseline** a
  foreign-equity consumer needs for a prior-year **open** lot (a lot held into the target year with no
  current-year acquisition document). The field is deliberately named `initial_value_inr` to match the
  consuming vocabulary: `rsu-equity-parser.md` (currently open PR, not yet on `main`) sources its
  per-lot `fa_initial_value_<lot>` from exactly this "prior ITR's Schedule FA A3" pre-converted
  `initial_value_inr`, and `foreign-assets-and-ftc.md` calls the same quantity "initial value /
  acquisition cost". Emit it so the consumer sources it rather than back-deriving from peak/closing.
  (The source JSON key is `TotalInvestment`; this parser renames it to the consumer's `initial_value_inr`.)
- Surface the full prior FA set as `fa_continuity[]` so the target-year FA can be checked for a dropped
  asset; `still_held` is `null` here (only the target year knows), never assumed.

---

## 7. Schedule AL prior-baseline

Carry `ScheduleAL` (`ImmovableDetails` / `MovableAsset` / `LiabilityInRelatAssets`) as a prior-year
baseline object for the target-year Schedule AL. Not a computed figure; a reference the human updates.
The target-year Schedule AL construction (cost basis, new-acquisition-at-cost add, liability reduced by
principal repaid) lives in `schedule-al.md`; this parser supplies only the opening baseline.

---

## 8. Flag taxonomy

| Flag | Severity | Meaning |
|---|---|---|
| `NON_ITR2_ENVELOPE` | blocking | Prior return is not ITR-2; out of scope. |
| `WRONG_PRIOR_AY` | blocking | Prior return is not the year immediately before the target AY. |
| `INVALID_CAPITAL_LOSS_CF` | blocking | A capital-loss (stcl/ltcl) layer arose in a belated (139(4)) return; cannot carry forward. |
| `INVALID_RACE_HORSE_LOSS_CF` | blocking | A race-horse layer arose in a belated (139(4)) return; s.74A(3) forfeited under s.80/139(3). |
| `LOSS_EXPIRED` | blocking | A layer's 8-AY (or 4-AY) window closed before the target AY. |
| `LOSS_EXPIRING` | warn | Target AY is the last usable year for a layer. |
| `CF_VALIDITY_UNVERIFIED` | warn | Originating-return section not derivable; carry-forward validity unknown. |
| `CFL_LAYER_SUM_MISMATCH` | warn | Per-layer sum disagrees with `TotalLossCFSummary`. |
| `CFL_ROLLFORWARD_MISMATCH` | warn | BFLA roll-forward identity does not reconcile. |
| `FA_PRIOR_BASELINE_PRESENT` | info | Prior FA rows emitted as continuity + RSU `fa_initial_value` source. |
| `TARGET_REGIME_MUST_BE_OLD_FOR_BF_LOSS` | info | A brought-forward HP/old-regime-only loss is usable only if the target year is old regime. |

`blocking` flags populate `output.blocking[]`; the rest populate `output.flags[]`. Both are arrays of
bare string codes, parallel, never objects. A non-empty `blocking` array means "do not carry this into
the target return without human resolution".

---

## 9. Output JSON schema

```json
{
  "meta": { "prior_ay": "2025-26", "target_ay": "2026-27", "generated_from": "prior-itr2-json",
            "feeds": ["rsu-equity-parser", "capital-gains", "house-property", "regime-comparison"],
            "tolerance": 1.0 },
  "blocking": [],
  "flags": [],
  "filing_status": { "regime": null, "return_section": null, "residential_status": null },
  "regime_continuity": { "prior_regime": null, "target_regime_required_for_bf_loss": null },
  "carry_forward": {
    "layers": [],
    "_layer_shape": "cfl_layer (section 2): {originating_ay, date_of_filing, head, amount_inr, filed_section, valid_cf, status, expires_after_ay}",
    "by_head": { "hp": null, "stcl": null, "ltcl": null, "race_horse": null },
    "total_cf_summary": { "hp": null, "stcl": null, "ltcl": null, "race_horse": null }
  },
  "already_absorbed": { "reconciles": null, "detail": {} },
  "_already_absorbed_detail_note": "detail is a per-head map whose sub-key shape is intentionally unpinned in v0; the rollforward identity in section 5 is the contract, not a fixed key set",
  "fa_continuity": [],
  "_fa_continuity_shape": "fa_prior_lot (section 6): {country, nature_of_asset, ownership, date_of_acquisition, initial_value_inr, income_derived_inr, still_held}",
  "al_baseline": { "immovable": [], "movable": [], "liabilities": [] }
}
```

### 9.1 Example jq checks (run against ACTUAL parser output)

```bash
# (1) Carry-forward is layered per originating AY, not a single lump
jq -e '(.carry_forward.layers | type) == "array"' out.json

# (2) HP brought-forward total equals the sum of the HP layers
jq -e '([.carry_forward.layers[] | select(.head=="hp") | .amount_inr] | add // 0) as $s
       | ((.carry_forward.by_head.hp // 0) - $s | if . < 0 then -. else . end) <= 1.0' out.json

# (3) A belated-year capital loss is blocked, never carried
jq -e 'if [.carry_forward.layers[] | select(.head=="stcl" or .head=="ltcl") | select(.valid_cf==false)] | length > 0
       then (.blocking | index("INVALID_CAPITAL_LOSS_CF")) != null else true end' out.json

# (4) A brought-forward HP loss flags the old-regime requirement
jq -e 'if (.carry_forward.by_head.hp // 0) > 0
       then .regime_continuity.target_regime_required_for_bf_loss == "old" else true end' out.json

# (5) Regime reading: OptOutNewTaxRegime Y => old
jq -e '.filing_status.regime == "old" or .filing_status.regime == "new"' out.json

# (6) An expired layer is blocking, not silently carried
jq -e 'if [.carry_forward.layers[] | select(.status=="already_expired")] | length > 0
       then (.blocking | index("LOSS_EXPIRED")) != null else true end' out.json
```

---

## 10. Deliberately deferred

1. **Deep field-level extraction** of every schedule; v0 fixes the carry-forward, FA, AL, and regime
   shapes, the exhaustive per-schedule field map arrives later.
2. **Older-than-prior-year layers.** v0 ages the layers present in the immediately-prior return's CFL
   (which already carries the full stack); reconstructing a chain across multiple prior JSONs is
   deferred.
3. **The target-year set-off itself.** v0 emits the aged b/f ledger; running the target year's CYLA/BFLA
   set-off and exemption order against current-year income is the human's step (or a consolidator).
4. **ITR-1/3/4 envelopes** and **revised-return supersession** (a revised prior return replaces the
   original).

---

## Notes / provenance

- Rules pinned to **AY 2026-27 / FY 2025-26** (prior return AY 2025-26). Carry-forward windows: HP and
  capital losses 8 AYs, race-horse 4 AYs. Re-verify against current instructions before filing.
- This parser reads a filed return as-filed and ages it; it does not recompute or correct the prior
  year. A human imports the carried figures and files.
- Sibling references: `prior-itr-schema.md` (the only schema source), `rsu-equity-parser.md` (consumes
  the FA baseline), `capital-gains.md` and `regime-comparison.md` (statutory prose),
  `reconciliation-and-filing.md` (the tie-out step).
