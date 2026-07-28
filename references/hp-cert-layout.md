# Housing-loan interest certificate: layout reference (structural only)

Hand-authored description of the `pdftotext -layout` render of a bank housing-loan interest
certificate. Observed from one SBI certificate for FY 2025-26.

**Layout facts only: label strings, field order, wrapping behaviour. No amounts, names, account
numbers or rates from any real certificate.** Fixture generators must invent every value.

Format varies by bank. Key on labels, never on line or column position, and treat field order as
observed-not-guaranteed.

---

## 1. Extraction

```
pdftotext -layout <file>.pdf out.txt
```

These are usually generated PDFs with a real text layer, unlike the scanned Leave and License
agreement in `rent-agreement-layout.md`. If `pdftotext` returns empty or near-empty output the file
is a scan, and the OCR path in that sibling reference applies here too.

Certificates downloaded from net banking are commonly password protected. The parser consumes an
already-unlocked file and must not attempt decryption.

## 2. Page structure

A date stamp sits alone in the top right, format `DD/MM/YYYY`.

Then an addressee block, left aligned, wrapping across up to four lines:

```
<Salutation> <BORROWER NAME>                              Bank's PAN : <PAN>
<address line>
<city>

<pincode>
```

Note `Bank's PAN` is the **lender's** PAN on the same physical line as the borrower's name. A parser
splitting that line on whitespace will merge the two. It is the bank's PAN, never the borrower's.

Then two centred title lines:

```
                    TO WHOMSOEVER IT MAY CONCERN
                         INTEREST CERTIFICATE
```

Then a certifying sentence beginning `This is to certify that we have sanctioned a Housing loan to
the under mentioned borrower(s),`. The phrase `borrower(s)` is the only structural signal that the
list which follows may hold more than one name.

## 3. The borrower block

```
Name(s):        <Salutation>. <NAME ONE>
                <Salutation>. <NAME TWO>
                <Salutation>. <NAME THREE>
```

The label appears once. Subsequent names are indented continuation lines with no label and no
delimiter other than the newline. A parser reading only the labelled line captures one borrower and
silently drops the rest.

**This list is of BORROWERS, not owners.** The certificate carries no ownership shares, no deed
reference, and no indication of who occupies or lets the property. Nothing in this document can
establish who is entitled to deduct interest under s.24(b). Treat any inference from this list to
ownership as a defect.

## 4. The labelled field block

Label on the left, value right-aligned far across the line, one field per row:

```
ACCOUNT NO                                                <digits>
LIMIT SANCTIONED                                          <amount>
PRESENT RATE OF INTEREST                                  <rate> p.a.
INTEREST DEBITED DURING THE YEAR                          <amount>
```

- Amounts render with two decimal places and no thousands separators or currency symbol.
- `PRESENT RATE OF INTEREST` carries a trailing ` p.a.` that must be stripped before parsing. It is
  the rate **as at certificate date**, not a weighted average for the year, so it cannot be used to
  reconstruct interest.
- `LIMIT SANCTIONED` is the sanctioned limit, not the outstanding balance and not the drawn amount.
- `INTEREST DEBITED DURING THE YEAR` is the accrual figure and need not equal the repayment-side
  interest in section 5. When they differ, neither is wrong; they measure different things.

## 5. The repayment narrative and breakup

A free-text sentence carrying the period and the total, wrapping across two lines:

```
As on DD/MM/YYYY the borrower has repaid a sum of Rs. <amount>(in words): <AMOUNT IN WORDS>.
During the period from <Month YYYY> to <Month YYYY>
```

Two hazards. There is no space before `(in words)`, so a naive split on `(` is required rather than
on whitespace. And the period is stated in the *second* line, after the sentence that uses it, so a
line-at-a-time parser reads the amount before it knows the period it covers.

Then the breakup, same label-left value-right shape:

```
The break up towards the principal and interest is given below:

Repayment towards Principal                               <amount>
Repayment towards Interest                                <amount>
Repayment towards Charges                                 <amount>
Total Repayment                                           <amount>
```

- `Total Repayment` should equal the sum of the three components. Assert it; a mismatch means a
  mis-parse, not a bank error.
- **`Repayment towards Charges` is neither interest nor principal.** It may hold processing fees,
  prepayment charges, insurance premia or legal fees, and the certificate does not say which.
  Folding it into interest overstates the s.24(b) deduction; folding it into principal overstates
  80C. It must be carried separately and flagged.
- The interest figure here is what was **paid**; section 4's figure is what was **debited**. For
  s.24(b) the accrual figure generally governs, but the spec must state which it uses rather than
  assuming they agree.

## 6. Footer

A signature block right-aligned:

```
                                                          BRANCH MANAGER
                                                          STATE BANK OF INDIA
```

Then boilerplate contact text beginning `Housing Loan Interest Certificate can also be generated
from our INB site`. Carries no data. Must be stripped before field extraction, since it contains
digit runs that look like amounts.

## 7. What this document cannot supply

Structural absences. A spec must treat each as a required-but-absent input, never infer it:

- ownership shares (the sale deed supplies these; the borrower list does not)
- whether the property is self-occupied, let out, or deemed let out
- rent received
- municipal taxes paid, and by whom
- date of completion of construction (needed for pre-construction interest and the 5-year rule)
- pre-construction period interest
- which borrower actually serviced the EMI
- whether the property was sold within 5 years (80C clawback)
