# Shareworks RSU documents: layout reference (structural only)

Hand-authored description of the `pdftotext -layout` render of the two Morgan Stanley Shareworks
documents an Indian employee of a US company receives for restricted stock units: the per-vest
Release Confirmation and the quarterly Statement. Observed from real AY 2026-27 documents.

**Layout facts only: label strings, field order, wrapping. No amounts, share counts, prices,
names, account numbers, CUSIPs or identifiers from any real document.** Fixture generators must
invent every value.

Format is issuer-specific (Uber via Shareworks by Morgan Stanley here). Key on labels, not position.

---

## 1. Extraction

```
pdftotext -layout <file>.pdf out.txt
```

These are generated PDFs with a real text layer. Values sit far to the right of their labels on the
same physical line, so split on runs of whitespace, not single spaces. Some labels wrap; the value
lands on the label's first line.

---

## 2. Release Confirmation (one per vest event)

Title line: `Release Confirmation`. Issuer block top-right: `Uber Technologies, Inc.`,
`Shareworks by Morgan Stanley`, an address, `Corporation Tax ID: NN-NNNNNNN`, customer-service
phones. Recipient name and address block on the left.

A free-text sale sentence, the anchor for the disposal:

```
You sold N.0000 shares at $P.pppppp per share on Trade Date DD-Mon-YYYY
```

Then a `Transaction Detail` block, label left, value right, two columns across the page:

```
Security Name:            <NAME>                 Total Gain (FMV x Quantity Released):   $A
Trading Symbol:           <SYM>                  Aggregate Award Price:                  $0.00
Plan Name:                <plan> (R..)           Taxable Compensation:                   $A
Award Date:               DD-Mon-YYYY
Award Type:               RSU                     Tax Information
Award ID:                 U######                 ***Total Tax Amount Due:                $T
Award Price:              $0.0000
Release Date:             DD-Mon-YYYY
Settlement Date:          DD-Mon-YYYY
**FMV @ Vest:             $F.ffff
Quantity Released:        R.0000
Quantity Sold:            (S.0000)
Net Quantity:             K.0000
*WA Sale Price for Quantity Sold /Sale Date:  $P.pp/DD-Mon-YYYY
Sale PricexQuantity Sold:                     ($V)
Less Total Release Cost:                       ($C)
Net Proceeds:                                  $NP
```

Then a `Total Release Cost Calculation` block: `Total Aggregate Award Price`, `Total Tax Amount Due`,
`Total Release Cost` (parenthesised, negative), `Primary Payment Method: STC`, `Additional Tax
Withholding`. Footer: `**Fair Market Value (FMV) is calculated according to the Company's Plan.`,
`***Taxes due have been marked as paid pursuant to company rule.`, a `CUSIP:` line (9-character
issuer id), an `Order Reference #:` line, `Morgan Stanley Smith Barney acted as agent`.

### The facts a Release Confirmation carries, and the traps

- **`Total Gain (FMV x Quantity Released)` equals `Taxable Compensation`.** This is the PERQUISITE:
  the whole released quantity times FMV-at-vest, taxed as salary in the vest year. It is NOT a
  capital gain, and `Total Gain` here does not mean gain on sale.
- **Sell-to-cover.** `Quantity Released` splits into `Quantity Sold` (sold immediately to fund the
  tax) and `Net Quantity` (retained). Only `Quantity Sold` is a capital-asset disposal.
- **The sale's cost basis is FMV-at-vest, never zero and never the award price ($0).** Award Price
  and Aggregate Award Price are $0.00 for an RSU; using them as the CG cost basis double-taxes the
  already-taxed perquisite. Capital gain on the sold lot = `WA Sale Price` minus `FMV @ Vest`, per
  share, times `Quantity Sold`.
- **`Total Tax Amount Due` is the withholding funded by the sale.** For an Indian employee this is
  usually Indian TDS run through employer payroll, not US tax. It is not automatically FTC-creditable
  US tax; the document does not say which jurisdiction withheld. Treat the jurisdiction as a
  required-but-absent fact.
- **Every figure is USD.** Nothing here is INR. Conversion is a separate step keyed to specific
  dates (vest date for perquisite, sale/acquisition dates for CG), at a rate the document does not
  supply.
- Dates: `Award Date` is the grant, `Release Date`/`Settlement Date` bracket the vest, `Trade Date`
  is the sale. These differ by days and each keys a different figure to a different date.

## 3. Quarterly Statement (Schedule FA holdings basis)

Header: `STATEMENT   For the Period <Month D> - <Month D>, YYYY`. A `Plan Details` block (Plan
Number, Company Name, Issuer Description, `Account Number: <alnum>`) and a Morgan Stanley contact
block. Recipient name/address lower on the page.

The holdings table, the FA anchor:

```
Share Purchase and Holdings Summary
                                         Opening Value        Closing Value
                                        (as of MM/D/YY)      (as of MM/D/YY)
   Number of Shares                          O.000              C.000
   Share Price                             $Po.pppp           $Pc.pppp
   Share Value                             $VO.oo             $VC.cc
   Cash Value                               $0.00              $0.00
   Net Unsettled Cash                       $0.00              $0.00
   Total Account Value                      $VO.oo            $VC.cc
The quarter-end market closing price is utilized to calculate the Share Value.
```

Later pages carry SEC/SIPC boilerplate and a `Gain/(Loss) Information` note stating the gain/loss
figures are informational and NOT a substitute for IRS Form 1099 or for tax preparation. There is a
`Total Income (This Year/This Period)` note covering dividends/interest credited during the calendar
year (Uber pays no dividend, so this is typically nil).

### The facts a Quarterly Statement carries, and the traps

- **Values are quarter-END only.** `Closing Value` is the market close on the last day of the
  quarter. Schedule FA needs the PEAK value during the calendar year, which no quarterly statement
  supplies. Peak is a required-but-absent input.
- **Opening/Closing are a period pair, not year figures.** The Q4 (Oct-Dec) statement's closing is
  the 31-Dec value that Schedule FA for that calendar year uses; the Q1 (Jan-Mar) statement's
  closing belongs to the NEXT year's FA.
- **All USD.** Schedule FA is reported in INR at the SBI TT buying rate on the relevant date (the
  FA rule date), which the statement does not supply.
- `Number of Shares` closing is the count held at period end, for the FA holding line.

## 4. W-8BEN (context only, not an income document)

A US IRS form. `Part I Identification of Beneficial Owner` (name, country of citizenship, address,
`U.S. taxpayer identification number (SSN/ITIN)`, `Foreign tax identifying number (FTIN)`).
`Part II Claim of Tax Treaty Benefits` certifying the beneficial owner is a resident of India
within the meaning of the India-US income-tax treaty. `Part III Certification` with signature/date.

- It carries NO income figure and maps to NO ITR line.
- It records that reduced US treaty withholding was claimed; relevant only as context for any US tax
  actually withheld (FSI/TR/Form 67 analysis), never as an income or deduction source.
- It contains an SSN/ITIN and an FTIN, both hard PII that must never appear in a fixture.

## 5. What these documents cannot supply

Structural absences a spec must treat as required-but-absent, never inferred:

- the SBI TT buying rate for any date (perquisite conversion, CG conversion, FA conversion)
- the calendar-year PEAK balance for Schedule FA
- confirmation that the vest perquisite is already inside Form 16 gross (comes from form16 output)
- which jurisdiction withheld the `Total Tax Amount Due` (India payroll TDS vs US wage withholding)
- any US tax paid that would be creditable under FTC / Form 67
- the acquisition-date SBI rate for a retained lot sold in a later year
- Adobe or any other employer's equity: a different broker, different documents, out of scope here
