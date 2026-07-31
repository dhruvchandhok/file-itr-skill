# JSON Output and the Offline Utility

This is the layer **after** the computed, reconciled worksheet: turning the numbers into the
ITR-2 upload JSON, validating it, and round-tripping it through the government offline utility so
the portal will accept it. The earlier references end at "what the numbers are"; this one covers
"the artifact that carries them." A number that is correct on the worksheet but sits in the wrong
JSON key, or in a scalar the utility ignores, is silently dropped or recomputed to zero. That is a
new class of defect that neither the computation specs nor JSON-schema validation catches.

**Methodology only. No taxpayer data here.** Every key path below is a schema fact. All amounts in
the cross-referenced fixtures are invented.

---

## A. Output artifact and schema

The upload artifact is a single **ITR-2 return JSON** conforming to the official AY schema
(JSON Schema **draft-04**, `additionalProperties: false` at every level). The envelope is
`{ "ITR": { "ITR2": { ...body... } } }`, same as the prior-year filed return
(`prior-itr-schema.md`).

**Acceptance test: zero validation errors** against the official
`ITR-2_<AY>_Main_Vx.x.json` schema (incometax.gov.in → Downloads → the AY's Offline Utility /
Schema link). Use `tools/validate-schema.sh <return.json> <schema.json>`; the schema file is
public, version-specific, and large, so it is **not** committed. Zero errors is necessary, not
sufficient: the business-rule validators in section B run on top of it.

### Build from the prior-year return as a structural template

Keys are ~stable year over year, so the cleanest starting point is the **prior-year filed ITR-2
JSON** (`prior-itr-schema.md`) used as a **structural template**: keep the shape, replace the
values with this year's computed figures. But the prior-year JSON is **not clean** against the new
schema. `additionalProperties: false` means any legacy key the new schema dropped is a hard
validation error. Prune these, in each case **only after asserting the value is zero/empty**:

- **23-Jul-2024 rate-transition capital-gains buckets.** The BE/AE (before/after the 23-Jul-2024
  rate change) split buckets: `Balance112ABE` / `Balance112AAE`, `ShareTransferredOnOrBefore`,
  the `*_BE` MF-STT rows, and the `TransferBE` / `TransferAE` consideration splits. A **fully
  post-transition year** (FY 2025-26 is entirely after 23-Jul-2024) has **none** of these — every
  gain sits in the single post-change bucket. Drop the BE/AE keys.
- **Zero-valued legacy `SplCodeRateTax` rows in `ScheduleSI`.** The prior return may carry ~70
  special-rate rows, most with value 0. Keep only the rows that actually carry a value; drop the
  zero rows the new schema no longer enumerates.
- **Unused zero rate buckets in `ScheduleCYLA` / `ScheduleBFLA` / `ScheduleCG`.** The 15% / 10% /
  30% STCG and LTCG rate buckets that are zero for this taxpayer. Drop the empty ones.
- **`NatureOfPerquisites` blocks whose `NatureDesc` is `"NA"`** on a zero-perquisite salary row.
  `"NA"` is not a valid enum member; the block must be **removed**, not left with a placeholder.
- **`PersonalInfo.SecondaryAdd` is REQUIRED.** When there is no secondary address, set it to
  `"N"`; do not omit it.
- **`FilingStatus...clauseiv7provisio139iNature`** must be the enum `'1'` or `'2'`, **not**
  `"YES"`. `'1'` = the aggregate TDS + TCS ≥ ₹25,000 filing trigger (seventh proviso to s.139(1)).
  A `"YES"` carried from an older return is a schema error.

**HARD RULE — never drop a non-zero key.** Before deleting any schema-rejected key, assert its
value is `0` / empty. A **non-zero** value in a "legacy" bucket means a real re-bucketing decision
(e.g. a gain that genuinely belongs in a rate bucket the new schema moved): **STOP**, resolve where
that value belongs, and do not silently drop it. Silent deletion of a non-zero figure understates
income.

---

## B. Business-rule validators (the utility's "Category of Defect A")

The offline utility runs its own consistency checks ("Category of Defect A") that JSON-schema
validation does **not** catch. A schema-valid file can still fail these at import/generate time, or
worse, import clean and file with a silently wrong total. Validate each before upload:

### B1. CG accrual quarters sum to the NET BFLA bucket, not the gross gain

`ScheduleCGFor23.AccruOrRecOfCG` holds the quarter-wise accrual of each capital-gain category
across the five date ranges (upto 15-Jun / 16-Jun–15-Sep / 16-Sep–15-Dec / 16-Dec–15-Mar /
16-Mar–31-Mar; these drive the s.234C proviso, `reconciliation-and-filing.md`). Each category's
quarters must **sum to the NET Schedule-BFLA bucket** — the figure **after** intra-head loss
set-off **and after** the 112A ₹1.25L exemption — **not** the gross gain. So the STCG-20% quarters
sum to the net STCG-20% BFLA bucket, and the LTCG-12.5% quarters sum to the **taxable-112A** figure
(gross 112A gain − ₹1.25L). Summing the gross gain over-states the accrual and mis-drives 234C.
Fixture: `fixtures/json-output/case-cg-accrual-sums-to-net-bfla`.

**Zero net bucket implies an all-zero accrual grid.** When a category's net BFLA figure is `0`
(the whole gain absorbed by intra-head set-off, or a 112A gain fully covered by the ₹1.25L
exemption), the `AccruOrRecOfCG` quarters for that category are **all zero**. There is no
quarter-wise accrual and nothing for the 234C proviso to bite. Accruing the **gross** gain
quarter-wise on a category whose taxable figure is `0` fabricates 234C on income that carries no
tax. Fixture: `fixtures/cg/case-accrual-zero-when-net-cg-zero`.

### B2. Every sale row's consideration must sit in the ITEMIZED line

The utility computes each capital gain from the **itemized** consideration field, not from a
summary total. Put every sale row's full value of consideration in the line the utility reads:

- Other assets (foreign shares / RSUs, unlisted-treatment):
  `SaleOnOtherAssets.FullValueConsdOthUnqshr`, with the matching cost in `DeductSec48`.
- STT-paid equity / equity MF:
  `EquityMFonSTT.EquityMFonSTTDtls.FullConsideration`, with the matching `DeductSec48`.

If the consideration is present **only** in a summary total and the itemized field is left 0, the
utility **recomputes consideration to 0** for that row: a row with a real cost becomes a **phantom
full-cost loss**, and a row meant to show a gain is **dropped**. The itemized considerations must
also tie to the summary total. Fixture: `fixtures/json-output/case-sale-consideration-itemized`.

### B3. Drop the empty 115AD / FII equity-MF row for a resident non-FII

The prior-year template may carry an `EquityMFonSTT` row with `MFSectionCode` `5AD1biip` (the
115AD / FII path), all-zero for a resident non-FII. Leaving it in makes the utility **render** the
row and demand a mandatory, but blank, "Section" dropdown selection. Drop the all-zero 115AD row.

### B4. Foreign dividend must land in a field the utility reads (not a bare scalar)

A resident's **foreign dividend** is slab-taxed Income from Other Sources
(`foreign-assets-and-ftc.md`). It must be added into either:

- `ScheduleOS.DividendGross` (added to the existing Indian dividend total), **or**
- `ScheduleOS.IncOthThanOwnRaceHorse.OthersInc.OthersIncDtls[]` as detail rows.

A bare scalar `IncOthThanOwnRaceHorse.AnyOtherIncome` is **IGNORED by the utility**: the income
silently drops out of taxable OS **and** the PartB-TI total income, while Schedule FSI / TR still
claim FTC on it. The return is then internally inconsistent (FTC claimed on income not in the
total), and CPC disallows the FTC. If you put it in `DividendGross`, you must also update the
dividend quarterly accrual (`DividendIncUs115BBDA`, the same five date ranges as B1) so it **sums
to the new dividend total**. Fixture: `fixtures/json-output/case-foreign-dividend-in-os`.

### B5. Schedule FSI / TR canonical key names

The utility is strict on these key spellings; a near-miss silently drops the relief:

- `TaxIdentificationNo` (**not** `TaxpayerIdentifincationNo`).
- `CountryName` — required.
- `DTAAReliefUs90or90A` (lowercase `s`).
- `ReliefClaimedUsSection` — enum `90` / `90A` / `91`.
- `ScheduleTR1.TaxPaidOutsideIndFlg` — `Y` / `N` refund flag.

### B6. Schedule FA: foreign broker-held RSU/ESPP go in A2 **and** A3, not thin Table-D

Foreign broker-held RSUs / ESPPs are disclosed in **both**:

- **A2** `DtlsForeignCustodialAcc[]` (the custodial account): `FinancialInstName`,
  `FinancialInstAddress`, `ZipCode`, `AccountNumber`, `Status`
  (`OWNER` / `BENEFICIAL_OWNER` / `BENIFICIARY`), `AccOpenDate`, `PeakBalanceDuringPeriod`,
  `ClosingBalance`, `GrossAmtPaidCredited`, `NatureOfAmount` (`I` / `D` / `S` / `O` / `N`).
- **A3** `DtlsForeignEquityDebtInterest[]` (the equity/debt holding): `NameOfEntity`,
  `AddressOfEntity`, `ZipCode`, `NatureOfEntity`, `InterestAcquiringDate`, `InitialValOfInvstmnt`,
  `PeakBalanceDuringPeriod`, `ClosingBalance`, `TotGrossAmtPaidCredited`, `TotGrossProceeds`.

Do **not** put them in the thin Table-D `DetailsOthAssets` (which has no peak / closing / account
fields). Table-D omits the peak and closing balances and the account identity, which is
**under-disclosure** and Black Money Act exposure (`foreign-assets-and-ftc.md`). Table-D "other
capital assets" is for assets that genuinely have no custodial account and no entity holding, not
for broker-held equity. Fixture: `fixtures/json-output/case-schedule-fa-a2-a3`.

### B7. ScheduleOS `InterestGross` foots to the sum of ALL its interest sub-lines

`ScheduleOS.IncOthThanOwnRaceHorse.InterestGross` is a sub-total, not an independent figure. It
**must equal the sum of its four constituent lines**: `IntrstFrmSavingBank` +
`IntrstFrmTermDeposit` + `IntrstFrmIncmTaxRefund` + `IntrstFrmOthers`. The line most often dropped
is **`IntrstFrmOthers`** (P2P / bond / business-trust / any-other interest): omitting it leaves
`InterestGross` under-footed, the cross-total no longer ties, and the utility rejects the schedule.
`IntrstFrmIncmTaxRefund` is the s.244A refund-interest line (`reconciliation-and-filing.md`); it is
taxable and belongs inside this sub-total. Fixtures: `fixtures/os/case-interestgross-includes-others`,
`fixtures/os/case-refund-interest-244a-taxable`.

### B8. Business-trust (194LBA) interest goes in `IntrstFrmOthers`, not a bare scalar

A resident unitholder's **s.194LBA business-trust (REIT / InvIT) interest** is slab-taxed Other
Sources income. It must be placed in the utility-read **`IntrstFrmOthers`** array, **not** in a bare
`IncOthThanOwnRaceHorse.AnyOtherIncome` scalar. This is the same silent-drop failure as B4: the
utility **ignores the bare scalar**, so the 194LBA interest falls out of taxable OS and PartB-TI,
while the 194LBA TDS (section code **4BA1**, HeadOfIncome **OS**) still claims credit. The result is
credit taken on income missing from the total, which CPC disallows. The TDS row's gross ("Amount on
which tax deducted") must tie to the business-trust income actually offered in OS. Fixtures:
`fixtures/os/case-business-trust-in-intrstfrmothers`, `fixtures/os/case-lba-tds-4ba1-head-os`.

### B9. Capital-loss `LossRemainSetOff` ties to Schedule CFL, per rate category

`ScheduleCGFor23.CurrYrLosses.LossRemainSetOff` holds the current-year capital losses that survive
intra-head set-off and must be carried forward. Each rate-category field **must equal the matching
current-AY carry-forward amount in Schedule CFL**:

- `LossRemainSetOff.StclSetoff20Per` == CFL current-AY STCL carry forward.
- `LossRemainSetOff.LtclSetOff12_5Per` == CFL current-AY LTCL carry forward.

A build that zeroes `LossRemainSetOff` (treating the loss as fully absorbed) yet still writes the
carry-forward into Schedule CFL leaves the CFL row **with no source row in Schedule CG**: the two
ledgers disagree and the return is self-contradictory. The set-off ordering that produces these
residuals is in `capital-gains.md`. A consolidated Schedule112A row with a net **negative** Balance
is a valid 112A LTCL source and must **not** be clamped to `0`. Fixtures:
`fixtures/cg/case-lossremainsetoff-ties-to-cfl`, `fixtures/cg/case-consolidated-112a-row-loss-ok`.

---

## C. Offline-utility round-trip (the digest hash)

A completed return JSON built **outside** the utility **cannot be uploaded to the portal
directly.** The portal validates a utility-computed **Digest** hash; a hand-built or hand-edited
file is rejected with:

> "Invalid hash value identified, Modification to ITR details outside Utility is not allowed."

It also does **not** load via **"Import Pre-filled Data"** (that option expects the prefill JSON
downloaded from the portal, a different shape). Your draft loads **only** via the utility's **third
import option**:

> "Import draft ITR filled in Online mode or import JSON generated from Excel/HTML utility."

After import, the utility **recomputes the digest, the interest (234B/234C), and the totals**. You
then **Generate JSON** and upload **that** file. The utility owns the interest and the digest: the
interest in your source draft is only a **seed**, and it is expected to differ from your worksheet
preview (the utility rounds and dates its own way). A difference is **not a defect** — do not chase
it. What must match is the **income and schedule content**; the utility's job is the arithmetic of
interest and the hash.

**macOS gotcha.** The downloaded offline utility `.app` is Gatekeeper-flagged as "damaged and can't
be opened." Copy the `.app` out of the mounted DMG into `/Applications`, then clear the quarantine
attribute:

```
xattr -cr /Applications/<utility>.app
```

---

## D. Pre-filing self-check

Before generating the final JSON, regenerate the utility's preview / computation and confirm:

- **PartB-TI total income equals the independently-computed total** from the worksheet. A dropped
  foreign dividend (B4) shows up here as a total-income **shortfall** equal to the missing amount —
  this is the fastest way to catch a scalar-field drop.
- **Schedule OS includes ALL income:** every dividend (Indian + foreign) and every interest line
  (`reconciliation-and-filing.md` — prefill OS is a list, not one number).
- **Schedule FA A2 and A3 are populated** for broker-held foreign equity (B6), on the calendar-year
  basis (`foreign-assets-and-ftc.md`).
- **Schedule IT challan present.** Pay the self-assessment tax and enter the challan. The utility
  and the portal do **NOT** force it: you can file with a balance payable and simply receive a
  demand notice. Confirm the challan is in `ScheduleIT` and the balance is nil (or a deliberate,
  known residual).
- **House-property tenant names and rent come from the CURRENT-year leave-and-license agreement**
  (`rent-agreement-layout.md`, `house-property-parser.md`), **not** carried from the prior-year
  prefill. Prefill HP tenant/rent is last year's; a changed tenant or rent must be re-entered.

## Cross-references

- Prior-year JSON as the structural template and the carry-forward it feeds: `prior-itr-schema.md`.
- What each schedule's numbers mean: `capital-gains.md`, `foreign-assets-and-ftc.md`,
  `reconciliation-and-filing.md`, `schedule-al.md`.
- The 234C proviso that the B1 accrual quarters drive: `reconciliation-and-filing.md`.
