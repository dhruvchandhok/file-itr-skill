# Foreign Assets, Foreign Income, and Foreign Tax Credit

This is the highest-risk part of the return. Non-disclosure of foreign assets carries penalties under the Black Money Act, independent of whether any tax was due. A CA sign-off is strongly advised here.

## Who must report

Only a **Resident and Ordinarily Resident (ROR)** must file Schedule FA. RNOR/NR generally do not. Confirm residential status first (`itr-form-selection.md`).

## Reporting period — the classic trap

Schedule FA is reported for the **relevant accounting period**, which for AY 2026-27 is the **calendar year ending 31 December 2025 (Jan–Dec 2025)** — NOT the Indian financial year. Peak and closing balances are taken over that calendar year. Getting this wrong is a common cause of mismatch.

## What goes in Schedule FA

Report every foreign asset held **at any time** during the period, even if closed before year-end:
- Foreign **depository accounts** (bank accounts) — Table A1/A2.
- Foreign **custodial accounts** (brokerage holding shares) — peak and closing balance.
- Foreign **equity and debt interest** — RSUs/ESPPs/foreign stock: acquisition cost, peak value, closing value, and income earned.
- Foreign **cash-value insurance / annuity** contracts.
- Foreign **immovable property** and any other capital asset.
- Report **initial value, peak value, closing value, and gross income** (dividend/interest/proceeds) per holding.

## Sweep every foreign account and reconcile against last year's FA

Schedule FA is **not** the current employer's RSU plan alone. Enumerate **every** foreign account the taxpayer holds or held during the period, across all current and prior employers and every brokerage. Never build the FA from the current-employer plan and stop; the sweep count is the union of the prior-year FA baseline and the full set of currently-held accounts.

Reconcile that full current set against the **prior-year Schedule FA baseline** (`prior-itr-parser.md` section 6, `fa_continuity[]`). Two directions, both mandatory:

1. **Continuity forward.** Any asset in last year's FA that is **still held** must **reappear** in this year's FA. A still-held prior-FA asset dropped from the current return is a disclosure break, not a closure. An asset in last year's FA that was genuinely disposed before the period need not reappear.
2. **Omission backward (Black Money Act).** Any asset **held during a prior year** (acquired on or before that year's FA period end and still held) that was **omitted from that year's Schedule FA** is undisclosed foreign-asset exposure under the Black Money (Undisclosed Foreign Income and Assets) Act, **independent of any tax due**. Flag it as **blocking**; never fold it silently into the current FA as if first-acquired. Because the s.139(5) revise window for the prior AY has closed, the remedy is an **updated return (ITR-U, s.139(8A))** for that prior AY, not a revised return. Escalate to a CA.

An account first held after the prior FA period end is a normal **new acquisition**, not an omission.

## Foreign income

- **Foreign dividends** and **foreign interest** are taxable as Income from Other Sources at **slab rates in both regimes**.
- Report the **gross** amount (before foreign withholding tax), then claim FTC for the tax withheld.
- Also enter this income in **Schedule FSI** (foreign source income, country-wise).

### Two periods for the same shares. Never conflate them.

The **same** foreign shares are reported under **two different periods**:
- **Schedule FA** uses the **calendar year** (Jan to Dec 2025 for AY 2026-27), per the trap above.
- **Foreign dividend income** (Schedule OS / FSI) uses the Indian **financial year** (1 Apr 2025 to 31 Mar 2026), like all other income.

A quarterly dividend stream is therefore sliced differently by each schedule: the calendar-year window keeps the pre-April quarter and drops the following Jan to Mar quarter, while the financial-year window does the reverse. A calendar-year Form 1042-S is only a **fair proxy** for the financial-year dividend (you drop the pre-April quarter and add the following March quarter, roughly a wash), not an exact match. Compute each schedule against its own window. Never carry the Schedule-FA calendar-year income figure into the taxable-dividend line, or vice versa.

### Held all year, no sale, no dividend: Schedule FA ONLY

A foreign equity held for the whole period with **no sale and no dividend** is a
**disclosure-only** event. Schedule FA is **required** (an ROR holding a foreign asset: report cost,
peak, closing). But foreign income is **zero**, so **Schedule FSI, Schedule TR, and Form 67 are NOT
required and must NOT be filed**. FSI/TR/Form 67 exist to relieve double taxation of foreign
**income**; filing them against a holding with no income fabricates an income line and an FTC claim
with no underlying income, which CPC disallows. Tie the FSI/TR/Form-67 requirement to
`foreign_income > 0`. Fixture: `fixtures/ftc/case-held-foreign-asset-no-sale-fa-only`.

## Foreign Tax Credit (FTC) and Form 67

To claim credit for tax paid abroad (e.g. US withholding on dividends) under the DTAA (Sec 90) or Sec 91:
1. File **Form 67 online** up to the **end of the assessment year** (31 March 2027 for AY 2026-27) per amended Rule 128(9). This applies where the return is filed under s.139(1) **or** belated under s.139(4); for a s.139(8A) updated return, Form 67 must precede the updated return. Form 67 must still precede the FTC being claimed in processing.
2. Enter foreign income and tax in **Schedule FSI** and the relief in **Schedule TR**.
3. FTC is the lower of the foreign tax paid and the Indian tax on that same income. It is further **capped at the DTAA treaty rate**: e.g. the India-US treaty caps dividend withholding at 25% for an individual, so tax withheld above the treaty rate is not creditable and must be recovered from the foreign jurisdiction, not India.
4. Keep the foreign tax statement (e.g. Form 1042-S for US dividends) as proof.
5. **FTC is per foreign account.** A taxpayer may hold foreign shares across several brokerage accounts (a current employer's RSU plan plus prior employers' accounts). Evaluate the Form 1042-S of *every* foreign account before concluding FTC is nil: one account carrying no US withholding does not mean another does not. The claimable FTC is the **sum of the per-account creditable amounts**, each account's credit computed as the three-way min in point 3. Never conclude nil from the current-employer account alone.

**No Form 67 → FTC disallowed**, so Form 67 stays mandatory for the credit, even though it may now be furnished up to the end of the assessment year rather than by the return due date.

## Cross-references

- The same foreign shares appear in **Schedule CG** when sold (`capital-gains.md`).
- Prior-year Schedule FA from last year's ITR is the baseline for "which assets are old vs newly acquired this year."
- If total income exceeds ₹50L, the same foreign shares ALSO appear in **Schedule AL**, but at **acquisition cost** as on 31 March, NOT the FA peak/closing value or the calendar-year date (`schedule-al.md`).
