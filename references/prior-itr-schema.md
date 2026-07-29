# Prior-year ITR JSON schema reference (structural only)

Hand-authored description of the **filed ITR-2 JSON** downloaded from the e-filing portal
("Download JSON" on a past filing). Used to extract the **carry-forward and continuity** position that
flows into the next year's return.

**This file contains schema facts only: JSON key paths, block names, and field roles. It contains no
PAN, name, amount, date, or country from any real return.** Fixture generators must synthesise all
values; nothing here is a value.

Provenance: authored from observation of real AY 2022-23 through AY 2025-26 ITR-2 JSONs. The envelope
is `{ "ITR": { "ITR2": { ...body... } } }`. Key on the block names below, not on ordering.

Unlike the AIS / 26AS / Form-16 / RSU inputs, this input is **already structured JSON**, not a
`pdftotext -layout` render. There is no OCR or column-cut step; the parser reads keys directly. The
value it adds is **interpretation**: aging the carry-forward losses, tracking the 8-AY expiry, and
signalling regime and disclosure continuity.

---

## 1. Envelope and form detection

```
ITR.ITR2                       the ITR-2 body (this parser handles ITR-2 only)
```

An ITR-1/3/4 envelope (`ITR.ITR1`, `ITR.ITR3`, ...) is out of scope: raise a blocking flag and abort.
The assessment year is at `PartA_GEN1` / `Form_ITR2` metadata; confirm it is the year immediately
preceding the target AY before trusting any carry-forward.

## 2. Filing status and regime (PartA_GEN1.FilingStatus)

```
ReturnFileSec               section filed under (e.g. 11 = 139(1) on time; 12 = 139(4) belated)
OptOutNewTaxRegime          "Y" = opted OUT of the new regime => OLD regime;
                            "N" = did not opt out => NEW regime (the default from AY 2024-25)
ResidentialStatus           RES (ROR) / NOR (RNOR) / NRI
HeldUnlistedEqShrPrYrFlg    held unlisted equity in the year
ItrFilingDueDate            the due date the filing is measured against
```

- **Regime is load-bearing for carry-forward.** A brought-forward **house-property** loss and any
  loss requiring old-regime treatment is usable in the target year **only if the target year is also
  old regime**. `OptOutNewTaxRegime == "Y"` in the prior year does not bind the next year, but a
  history of old-regime filing is the continuity signal the target-year regime choice must weigh.
- **Timely filing gates carry-forward.** Losses (other than house-property) carry forward **only if
  the return was filed within the s.139(1) due date**. `ReturnFileSec` indicating a belated 139(4)
  return means capital / business losses in that year did **not** validly carry forward; house-property
  loss carry-forward is not subject to that bar. The parser records the filing section per source year
  so an invalidly-carried loss is flagged, never silently trusted.

## 3. Schedule CFL (the carry-forward ledger)

The core input. Blocks:

```
LossCFFromPrev2ndYearFromAY.CarryFwdLossDetail   losses arising 2 years before this return
LossCFFromPrevYrToAY.CarryFwdLossDetail          losses arising the year before this return
  (and further per-year LossCFFromPrev<N>YearFromAY blocks for older layers)
TotalOfBFLossesEarlierYrs.LossSummaryDetail      sum of all brought-forward layers entering this return
AdjTotBFLossInBFLA.LossSummaryDetail             how much was set off this year (Schedule BFLA)
CurrentAYloss.LossSummaryDetail                  fresh loss arising in this return's own year
TotalLossCFSummary.LossSummaryDetail             the total carried FORWARD out of this return
```

Each `CarryFwdLossDetail` / `LossSummaryDetail` carries a `DateOfFiling` and per-head figures:

```
TotalHPPTILossCF        house-property loss (carries 8 AYs, HP-head-only once brought forward)
TotalSTCGPTILossCF      short-term capital loss (carries 8 AYs; STCL sets off STCG then LTCG)
TotalLTCGPTILossCF      long-term capital loss (carries 8 AYs; LTCL sets off LTCG only)
OthSrcLossRaceHorseCF   race-horse loss (carries 4 AYs)
```

- **`TotalLossCFSummary` is what enters the target year**, layered by originating AY. The parser must
  keep each layer's **originating AY and DateOfFiling**, because the 8-AY expiry is measured per layer,
  not on the total.
- **Per-head set-off rules are fixed:** HP-loss (brought forward) sets off only against HP income;
  STCL against STCG then LTCG; LTCL against LTCG only. The parser does not merge heads.
- **Expiry:** a house-property or capital loss carried forward is usable for **8 assessment years**
  after the AY in which it arose. A layer whose window closes in or before the target AY is expiring
  and must be flagged (use-it-or-lose-it).

## 4. Schedule BFLA / CYLA (how much was already absorbed)

```
ScheduleCYLA.<head>        current-year intra-head / inter-head set-off in the prior return
ScheduleBFLA.<head>        brought-forward set-off applied in the prior return
  heads: Salary, HP, STCG15Per/20Per/30Per/AppRate/DTAARate, LTCG10Per/12_5Per/20Per, OthSrc...
ScheduleBFLA.TotalBFLossSetOff / IncomeOfCurrYrAftCYLABFLA
```

These show what the prior return already consumed, so the parser reports the **remaining** carry-forward
consistent with `TotalLossCFSummary`, never double-counts an already-absorbed layer.

## 5. Schedule FA (prior-year foreign-asset baseline)

Foreign assets held in the prior calendar year. Tables:

```
ScheduleFA.DetailsForeignEquityDebtInterest   Table A3 equity/debt (when used)
ScheduleFA.DetailsOthAssets                    Table A3 "other capital assets" (RSUs often land here)
ScheduleFA.DtlsFrgnCustodialAcc               Table A2 custodial account
```

`DetailsOthAssets[]` per-row keys:

```
CountryName, CountryCodeExcludingIndia, ZipCode, NatureOfAsset, Ownership,
DateOfAcq, TotalInvestment, IncDrvAsset, NatureOfInc, IncTaxAmt, IncTaxSch, IncTaxSchNo
```

- **`TotalInvestment` and `DateOfAcq` are the prior-year acquisition baseline** the RSU parser
  (`rsu-equity-parser.md` section 6.2, `fa_initial_value_<lot>`) needs for a prior-year open lot: this
  is the evidenced source for a lot with no current-year release confirm. The parser emits each prior
  FA row as a continuity record keyed for lot matching.
- **Disclosure continuity:** a foreign asset present in the prior FA and still held must reappear in
  the target-year FA. The parser surfaces the prior set so a dropped asset is caught, never silently
  absent (Black Money Act exposure runs in the direction of under-disclosure).

## 6. Schedule AL (prior asset/liability baseline)

Present when total income exceeded ₹50L. Blocks: `ImmovableDetails`, `MovableAsset`,
`LiabilityInRelatAssets`. Carried as a prior-year baseline for the target-year Schedule AL; not a
computed figure.

## 7. What this parser is not

- Not a tax recomputation of the prior year: it reads the filed figures, it does not re-derive them.
- Not authoritative for the prior year's correctness: an error in the filed return is carried as-filed
  with a note, not corrected here.
- Silent about anything not in the filed JSON.
