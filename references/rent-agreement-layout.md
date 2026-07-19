# Leave and License agreement: layout reference (structural only)

Hand-authored description of a notarised Indian residential Leave and License agreement, as it
appears after OCR. Observed from one Karnataka agreement for a tenancy commencing September 2025.

**Layout facts only: label strings, clause names, section order. No amounts, names, addresses,
identifiers or dates from any real agreement.** Fixture generators must invent every value.

Format varies by state, stamp vendor and drafter. Key on labels and clause headings, never on page
or line position.

---

## 1. There is usually no text layer

This is the input class that separates this document from every other one in this skill.

```
pdftotext -layout <file>.pdf out.txt      # returns ZERO bytes on a scanned agreement
```

Notarised agreements are signed on paper and scanned back, frequently on a document scanner
(observed producer: `Epson Scan 2`). `pdftotext` succeeds, exits 0, and writes an empty file. A
parser that treats empty output as "no data in document" will silently report an empty tenancy.

Rule: empty or near-empty `pdftotext` output means **scanned**, not **blank**. Raise `NO_TEXT_LAYER`
and route to an OCR or vision path. Never conclude the document holds no data.

OCR of a scanned, stamped, signed page is unreliable in specific ways the spec must anticipate:

- digits misread, particularly `5`/`S`, `0`/`O`, `1`/`l`, `8`/`B`
- notary and government seals overprint text, corrupting whatever they cover
- handwritten signatures and dates are generally not recoverable
- the e-stamp watermark repeats faintly across the page and can inject stray tokens
- column alignment is not preserved, so label-value association must come from reading order

Every OCR-derived rupee amount must therefore be cross-checked against another figure in the same
document (section 5) rather than trusted on its own.

## 2. Page one: the e-Stamp certificate

A state-government e-stamp cover page, distinct in layout from the agreement body. Header lines:

```
                        INDIA NON JUDICIAL
                     Government of <STATE>
                              e-Stamp
```

Then a label-colon-value block, labels left, values after a colon:

```
Certificate No.            :  IN-<STATE><alphanumeric run>
Certificate Issued Date    :  DD-Mon-YYYY HH:MM <AM|PM>
Account Reference          :  <vendor reference>
Unique Doc. Reference      :  <reference>
Purchased by               :  <NAME>
Description of Document    :  Article <n> Lease of Immovable Property ...
Property Description       :  LEAVE AND LICENSE AGREEMENT
Consideration Price (Rs.)  :  <amount>
                              (<amount in words>)
First Party                :  <NAME(S)>
Second Party               :  <NAME>
Stamp Duty Paid By         :  <NAME>
Stamp Duty Amount(Rs.)     :  <amount>
                              (<amount in words>)
```

Notes that matter:

- `Description of Document` wraps across two lines and its Article text describes the stamp
  article, not the tenancy. It may say "commercial industrial property" on a residential lease
  because the article covers leases generally. **It is not evidence of the property's use.**
- `Consideration Price` is a stamp-duty base, **not** the rent. It may be an annual figure, a
  notional figure, or unrelated to the monthly rent. Section 5 uses it only as a cross-check.
- `First Party` is the licensor, `Second Party` the licensee. Multiple licensors appear on one line
  joined by `AND`. This is the party list, not an ownership-share statement.
- Two QR or barcode blocks sit mid-page and OCR as noise. Strip before extraction.

## 3. The agreement body

A heading, then a numbered summary block that repeats the key terms:

```
                       LEAVE AND LICENSE AGREEMENT

1. Licensor(s):     <NAME(S)>
2. Licensee(s):     <NAME>
3. Property Address: <address>
4. Duration:        <n> Months commencing from DD/MM/YYYY
5. License Fees:    <amount>
6. Deposit:         <amount>
```

Then an execution sentence: `This agreement is made and executed on <Month> <D>, <YYYY>, at <city>`,
followed by `BETWEEN`, then the full party recitals:

```
Name: <NAME> Age: <n> Years, <Gender> and <NAME> Age: <n> Years, <Gender> residing at <address>
Herein after referred to as the "Licensor(s)" ...
AND
Name: <NAME> Age: <n> Years, <Gender>, residing at <address>
Hereinafter referred to as the 'Licensee(s)' ...
```

The licensee's stated address here is the address **before** moving in. It is not the tenancy
address and must not be read as one.

## 4. Numbered clauses

Clause numbering is continuous through the document. Headings observed, in order:

```
1. Period          2. License Fee     3. Deposit         4. TDS Payment
5. Usage, Damages & Repairs           6. No Tenancy      7. Term
8. Renewal         9. Possession     10. Alteration     11. Inspection
12. Termination   13. Commercial Use and Business Registration
14. Use of the Premises              15. Lock-in Period
16. Other Charges 17. Furniture and Appliances          18. Miscellaneous Clauses
```

Then `SCHEDULE (A)` describing the premises, an inventory table of fittings, and a signature and
notary page carrying `IN WITNESS WHEREOF`, party signature blocks, `Witnesses:` and a notary stamp.

Clauses carrying data a tax computation needs: **2 (License Fee)**, **3 (Deposit)**, **4 (TDS
Payment)**, **7 (Term)**, **15 (Lock-in)**, and **18 (Miscellaneous)**, whose sub-items often restate
the monthly rental and itemise deposit instalments with dates and payment references.

## 5. The TDS clause, and why it cannot be trusted

Clause 4 typically states a rate, a split of the monthly figure into a net-to-landlord amount and a
tax amount, a deposit deadline, and which forms the parties will file.

**The contract is not the statute.** A drafted rate can be wrong, stale, or copied from a template
for a different fact pattern. The spec must recompute the correct rate from the landlord's
residential status and the statute, then reconcile against the contractual split and flag any
divergence rather than adopting the contract's number.

Internal cross-checks available in the document, which are the defence against OCR misreads:

- `net_to_landlord + tds_amount` should equal the stated monthly `License Fee`
- `tds_amount / (net + tds)` should equal the stated rate
- monthly fee times term months should bear a stated relationship to `Consideration Price` on the
  e-stamp page, though not always equality

Any of these failing means either an OCR misread or a defective contract, and the spec must say
which it concluded and why.

The clause may also name the landlord as non-resident, sometimes only in passing, sometimes in a
parenthetical. That single word changes the entire compliance path. It is a signal to be captured,
but it is a **contractual assertion, not verified residential status**, and residential status must
remain a required input in its own right.

## 6. What this document cannot supply

Structural absences. A spec must treat each as required-but-absent, never inferred:

- the landlord's residential status as a **verified** fact
- the landlord's PAN (frequently absent entirely, and required where annual rent exceeds Rs 1,00,000)
- whether rent was actually paid, and in which months
- whether TDS was actually deducted, deposited, or returned
- the tenant's salary components, which govern the HRA least-of computation and come from Form 16
- whether the tenant occupied the premises for the whole stated term
