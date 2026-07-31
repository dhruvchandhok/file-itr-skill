# Capital Gains (FY 2025-26)

Rates reflect the Budget 2024 change effective 23 July 2024; FY 2025-26 is a full post-change year, so a single rate set applies for the whole year.

## Indian listed equity shares / equity mutual funds (STT paid)

| Type | Holding | Section | Rate |
|---|---|---|---|
| Short-term | ≤ 12 months | 111A | 20% (raised from 15% by Budget 2024) |
| Long-term | > 12 months | 112A | 12.5% on gains **above ₹1,25,000/year** |

- **Grandfathering (112A):** for units/shares acquired **before 1 Feb 2018**, cost = higher of (actual cost) and (lower of FMV on 31 Jan 2018 and sale value). Source the gain from the broker tax-P&L's grandfathered **Taxable Profit** column (which already applies this higher-of rule) rather than a raw sale-minus-actual-cost, and verify it by recomputing. When the 31-Jan-2018 FMV lies **between** the actual cost and the sale value, the stepped-up FMV becomes the cost and the gain is **lowered**. Allowable transfer charges reduce the gain, but **STT is excluded** (proviso to s.48) and is never deductible.
- The ₹1.25L LTCG exemption is a single annual bucket across all 112A gains.
- **Resident basic-exemption absorption (residents/HUF only, NOT non-residents):** if slab income *excluding* these gains is below the basic-exemption limit (₹4,00,000 new / ₹2,50,000 old, or the senior figure), the shortfall reduces the special-rate gains **before** the 111A/112A rate applies (first proviso to s.111A(1) and to s.112A(2)). Absorb against the higher-taxed 111A STCG (20%) first, then 112A LTCG (after its ₹1.25L exemption), to minimise tax.

## Other capital assets, incl. foreign shares and RSUs/ESPPs

Foreign-listed shares are treated as **unlisted** for Indian tax (no STT), so 111A/112A do **not** apply.

| Type | Holding | Section | Rate |
|---|---|---|---|
| Short-term | ≤ 24 months | slab | at your slab rate |
| Long-term | > 24 months | 112 | 12.5% (no indexation) |

- **RSUs:** the value on vesting is already taxed as a salary perquisite (in Form-16). On **sale**, capital gain = sale price − FMV-on-vesting (the perquisite value already taxed). Do not tax the vesting value again.
- **ESPPs:** discount at purchase is a perquisite; gain on sale is capital gain over the purchase FMV.
- Foreign-currency cost and sale must be converted per the prescribed SBI TT buying rate on the relevant dates (telegraphic transfer buying rate on the last day of the month preceding the transaction, per Rule 115 / CG rules — verify current-year rule).
- The same foreign shares are **also** reported in Schedule FA (holding) — see `foreign-assets-and-ftc.md`.

## Classification traps (rate follows the asset, not the wrapper)

- **ETF STCG is slab-rate, not s.111A.** s.111A/112A apply only to **STT-paid equity shares and
  equity-oriented fund units**. A silver / gold / commodity / debt **ETF is not equity-oriented**,
  so its STCG is filed under Schedule CG `SaleOnOtherAssets` at the **normal slab rate**, never in
  the 111A special-rate bucket (code 1A). Mis-filing an ETF STCG as 111A taxes it at 20% instead of
  slab and mis-declares the head. Fixture: `fixtures/cg/case-etf-stcg-slab-not-111a`.
- **A listed REIT / InvIT unit LTCG is s.112A.** A unit of a business trust that is STT-paid and
  long-term is a qualifying **112A** asset: its LTCG lands in the 112A bucket, shares the single
  ₹1.25L annual exemption, and is taxed at 12.5%. Do not route it to the s.112 other-assets bucket
  (which has no ₹1.25L exemption). Fixture: `fixtures/cg/case-reit-unit-ltcg-in-112a`.

## Set-off and carry-forward

Set-off is intra-head under s.70/74 and keys on the **holding period, never on the tax rate**:

- **STCL** sets off against **both STCG and LTCG**. A leftover STCL after absorbing STCG spills into
  LTCG. Because set-off is by holding period not rate, a 20% equity STCL validly offsets a
  slab-rate (non-equity ETF) STCG; the differing rates are irrelevant. Fixtures:
  `fixtures/cg/case-stcl-against-stcg-and-ltcg`, `fixtures/cg/case-stcl-sets-off-slab-stcg-first`.
- **LTCL** sets off against **LTCG only**. It never reaches STCG, salary, or other sources. STCG and
  salary must read identically to a world where the LTCL did not exist. Fixture:
  `fixtures/cg/case-ltcl-only-against-ltcg`.
- **Residual after set-off carries forward** by category (STCL and LTCL kept apart). Conservation:
  `gross_loss = loss_used_this_year + loss_carried_forward` per loss type; no rupee vanishes.
  Fixture: `fixtures/cg/case-residual-stcl-ltcl-carry-forward`.
- **A consolidated Schedule112A row with a net negative Balance is a valid 112A LTCL** and is the
  source of the CFL carry forward; never clamp it to `0`. The `LossRemainSetOff` fields in Schedule
  CG must equal the Schedule CFL current-AY carry forward per category (`json-output-and-utility.md`
  B9). Fixtures: `fixtures/cg/case-consolidated-112a-row-loss-ok`,
  `fixtures/cg/case-lossremainsetoff-ties-to-cfl`.
- Unabsorbed capital losses carry forward **8 assessment years**: keep a loss when
  `assessment_year_age <= 8`, drop it when the age exceeds 8 (the 8th year is still allowed). Fixture:
  `fixtures/cg/case-capital-loss-8yr-aging`.
- **Carry-forward requires an on-time return.** The return must be filed **on or before the s.139(1)
  due date** (s.80 / s.139(3)). A **belated** return **forfeits** the unabsorbed capital loss
  entirely: carried-forward = 0. Fixture: `fixtures/cg/case-carryfwd-needs-ontime-139-1`.
- Pull brought-forward losses from **last year's ITR** and enter in Schedule CFL. This is the "use old ITR to get old assets" step.

## Reconciliation

Every sale in the broker P&L should appear in AIS (SFT-17 securities data). Reconcile totals; AIS often has gaps or duplicates for off-market or foreign trades — trust the broker statement and correct AIS via feedback where needed.
