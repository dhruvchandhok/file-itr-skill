# Rent / TDS / HRA Parser Spec (v0, tenant side)

Turns a **notarised Leave and License agreement** plus a **facts file** plus the **published output of
`form16-parser`** into two objects for **FY 2025-26 / AY 2026-27**:

1. a **tenant withholding-obligation object** (s.194-IB or s.195, statement, certificate, exposure), and
2. an **HRA exemption feed** for the regime comparison (s.10(13A) / Rule 2A).

This is the **tenant side**. The landlord side (ownership, annual value, s.24 deductions, s.26
apportionment, 80C principal) is `house-property-parser.md`. The two specs share one `facts.yaml`
contract and one provenance model; section 2.2 states the joint ownership rule.

The agreement is a **narrow and low-trust** document. It is narrow because it evidences the
**contract** and never the **payment**, and every rule on both sides turns on rent actually paid. It
is low-trust because it is a scan: every amount in it arrives through OCR. The central design
problems of this spec are therefore (a) refusing to trust an uncorroborated OCR amount, and
(b) refusing to let the contract's own TDS clause stand in for the statute.

This spec encodes **statutory rules only** and carries **no real figures**. Amounts in examples are
placeholder tokens (`<amt>`), never real values.

Pipeline order is **mandatory**:

```
0. Input contract (agreement scan -> OCR, facts.yaml, form16-parser output)
1. Extraction (e-Stamp cover, agreement body, clauses)
2. The residence fork and the missing-fact model  ->  may block before any arithmetic
3. Withholding: the statute over the contract
4. HRA u/s 10(13A): the period-wise computation
5. Flags
6. Output JSON
```

Step 2 runs to completion **before** steps 3 and 4 begin. The fork in step 2 selects the whole of
step 3; discovering it halfway through an arithmetic chain that has already emitted zeroes is the
failure this ordering exists to prevent.

---

## 0. Input contract

### 0.1 Declared inputs

| Input | Required | Role |
|---|---|---|
| Notarised Leave and License agreement (scan) | yes | Parties, premises, term, monthly fee, deposit, contractual TDS clause |
| `facts.yaml` | yes | Landlord residential status, PAN, shares, rent actually paid, salary components, HRA received, actual deduction and deposit |
| `form16-parser` output JSON | for the HRA feed | Employer periods, the employer's granted 10(13A) exemption, the employer's regime. Section 4.2 |
| Bank statements evidencing rent paid | no | Evidence behind `rent_paid_by_month`; not parsed in v0 (section 7) |
| Form 26AS / AIS TDS rows | no | Corroboration of `tds_actually_deposited`; hook only in v0 |

Hard stops:

- No agreement supplied -> `NO_AGREEMENT_INPUT` (**blocking**).
- No facts file supplied -> `NO_FACTS_INPUT` (**blocking**). The agreement alone can never produce
  either object. Do not emit a partial one.
- No `form16-parser` output supplied -> `NO_FORM16_FEED` (**blocking for the HRA feed only**). The
  withholding object does not depend on it and is still emitted. This is the one place where a
  missing input blocks half the output and not the other half, because the two obligations are
  genuinely independent: a tenant owes TDS whether or not they draw a salary.

**The agreement evidences the contract, never the payment.** Rent contracted is not rent paid. Both
s.194-IB (rent paid or credited) and s.10(13A) (rent actually paid) turn on payment, and nothing in
this document class establishes it. `rent_paid_by_month` is a required fact and the agreement may
never seed it, not even where the tenancy plainly ran and the amount is plainly the contractual one.

### 0.2 There is usually no text layer, and OCR is the normal path

Per `rent-agreement-layout.md` section 1:

```
pdftotext -layout <file>.pdf out.txt      # exits 0, writes ZERO bytes on a scanned agreement
```

Detection runs **per page**, before extraction:

```
text_chars_per_page[i] = printable non-whitespace characters recovered from page i
page_is_scanned(i)     = text_chars_per_page[i] < 100
```

- `pdftotext` **succeeding with empty output means scanned, not blank.** A parser that reads empty
  output as "no data in document" silently reports an empty tenancy, which flows through as no TDS
  obligation and no HRA claim. Both are wrong and only one of them is in the taxpayer's favour.
- Any page carrying the e-Stamp cover, the summary block or clauses 2, 3, 4, 7 or 18 that is scanned
  puts the **whole document** on the OCR path. Mixed documents occur: a digitally drafted agreement
  printed, signed, notarised and rescanned may retain a text layer on some pages and not others.
  Do not part-parse a mixed document by page.
- Raise `NO_TEXT_LAYER` (info, not blocking) and route to OCR.

**The OCR path is mandatory in v0, not deferred.** This is the opposite of `house-property-parser.md`
section 0.2, where a scanned certificate is blocking because bank certificates are normally
generated PDFs and a scan is the anomaly. Here the scan **is** the document class: a notarised
agreement is signed on paper by construction. A spec that deferred OCR here would defer the entire
document.

Known OCR failure modes on a stamped, sealed, signed page, all of which section 0.3 exists to catch:

- digit confusion classes `5/S`, `0/O`, `1/l`, `8/B`
- notary and government seals overprinting text, corrupting whatever they cover
- handwritten signatures and dates generally unrecoverable
- the e-stamp watermark repeating faintly across the page and injecting stray tokens
- column alignment not preserved, so label-value association must come from reading order, never
  from column position

Every extracted field carries its OCR provenance:

```
field = { value: <parsed>, raw: "<verbatim token>", page: <n>, ocr_confidence: <0..1|null>,
          corroborated_by: ["<field-path>", ...] }
```

`ocr_confidence` is whatever the engine reports and is **advisory only**. A high-confidence misread
of `S0,000` as `50,000` is exactly the case that confidence scoring does not catch, which is why
corroboration in 0.3, not confidence, is the gate.

### 0.3 Internal cross-checks, and what each one can and cannot prove

The defence against an OCR misread is **independent restatement inside the same document**, because a
digit misread corrupts one instance of a figure and not the other two. Tolerance `tol` is 1 rupee and
exists for **rounding only**; it must never be widened to reconcile an OCR divergence, since the
smallest interesting OCR error is a factor of ten, not a rupee.

| ID | Check | Proves | Does not prove |
|---|---|---|---|
| `X1` | `net_to_landlord + tds_amount == license_fee_monthly` | The clause-4 split is internally coherent | That the rate is lawful |
| `X2` | `100 * tds_amount / (net_to_landlord + tds_amount) == contract_rate_pct`, compared with a **rate tolerance of 0.01 percentage points**, not the 1-rupee `tol` | The stated rate matches the stated split | That the rate is lawful |
| `X3` | `license_fee_monthly` restated in summary item 5, clause 2, and clause 18 | The monthly fee survived OCR | Nothing about payment |
| `X4` | `deposit` restated in summary item 6, clause 3, and the clause-18 instalment list | The deposit survived OCR | Nothing; deposit drives no v0 output |
| `X5` | `consideration_price` versus `license_fee_monthly * term_months` | Order-of-magnitude sanity only | Equality. See below |
| `X6` | Parenthesised amount-in-words versus the digits, for `consideration_price` and `stamp_duty_amount` | Magnitude, robustly | Rupee-level accuracy |

Notes that decide how each check is used:

- **`X5` is not an equality.** `Consideration Price` on the e-Stamp cover is a **stamp-duty base**
  computed by a state formula that commonly folds in notional interest on the deposit and may be
  annual, notional, or unrelated to the rent. Asserting equality manufactures a failure on a
  perfectly good document. `X5` fires only when the two differ by more than an order of magnitude,
  as `CONSIDERATION_MAGNITUDE_DIVERGENCE` (warn), and even then it never overrides `X3`.
- **`X6` is the strongest magnitude check available.** Words are OCR-robust in the one dimension
  digits are weakest: `Fifty Thousand` cannot be misread into five lakh by a single-character slip,
  whereas `50,000` can. Where words and digits disagree in magnitude, **trust neither** and raise
  `AMOUNT_WORDS_DIGITS_DIVERGE` (warn), carrying both.
- Sub-checks of `X3` and `X4` compare **digit count** as well as value, because the confusion classes
  change magnitude only when a character is inserted or dropped.

**The corroboration rule:**

> No OCR-derived amount is used in any computation unless a **second independent statement of the
> same amount inside the same document** agrees with it.

- An uncorroborated **computation-driving** amount (`license_fee_monthly`, `term_months`,
  `commencement_date`) raises `AMOUNT_UNCORROBORATED` (**blocking**) naming the field, and every
  dependent output is `null`.
- An uncorroborated amount that drives nothing in v0 (`deposit`, `stamp_duty_amount`) raises the same
  code at **warn** and is carried with `corroborated_by: []`.

When a check fails, the spec must **say which conclusion it drew and why**, per
`rent-agreement-layout.md` section 5. The disambiguation is mechanical and lives in section 3.5: if
the three restatements of the monthly fee agree, the fee is sound and an `X1`/`X2` failure is a
**defective contract**; if they disagree, it is an **OCR misread**. Two different flags, two different
human actions, and the spec never merges them into one "mismatch".

---

## 1. Extraction schema

### 1.1 Furniture to strip first

Strip **before** field extraction, not after, because each of these carries digit runs that a value
regex reads as amounts:

- the two QR or barcode blocks mid-cover, which OCR as dense alphanumeric noise
- the repeating faint e-stamp watermark tokens
- the notary seal overprint region on the signature page
- party signature blocks and the `Witnesses:` block
- page furniture: `Page n of m`, scanner producer strings

### 1.2 The e-Stamp cover

```
estamp = {
  certificate_no:            string,        # IN-<STATE><run>, opaque, never parsed for meaning
  issued_date:               datetime,      # DD-Mon-YYYY HH:MM AM|PM
  account_reference:         string,
  unique_doc_reference:      string,
  purchased_by:              string,
  description_of_document:   string,        # WRAPS TWO LINES. Section 1.2 note (a)
  property_description:      string,
  consideration_price:       amount,        # note (b)
  consideration_price_words: string,
  first_party:               [string],      # licensor(s), joined by AND on one line. note (c)
  second_party:              [string],      # licensee(s)
  stamp_duty_paid_by:        string,
  stamp_duty_amount:         amount,
  stamp_duty_amount_words:   string,
}
```

Notes, each of which is a trap that changes an output if missed:

**(a) `Description of Document` wraps across two lines and must be joined before matching.** Its
Article text describes the **stamp article**, not the tenancy. It may read "commercial industrial
property" on a plainly residential lease, because the article covers leases generally. It is
therefore **not evidence of the property's use**, and specifically:

- it never routes the withholding between s.194-I (rent for land, building, plant, furniture, paid by
  a person liable to audit) and s.194-IB, and
- it never bears on whether the accommodation is residential for s.10(13A).

Raise `DESCRIPTION_NOT_USE_EVIDENCE` (info) whenever the Article text and the tenancy's apparent use
disagree, and change nothing on the strength of it.

**(b) `Consideration Price` is a stamp-duty base, not the rent.** It never feeds
`license_fee_monthly`, never feeds aggregate rent, and never feeds the s.194-IB threshold. Its only
use is `X5` in section 0.3. Raise `CONSIDERATION_NOT_RENT` (info) whenever a consumer would be
tempted, that is, whenever `license_fee_monthly` is `null` and `consideration_price` is not.

**(c) `First Party` is a party list, not an ownership list and not a status statement.** Multiple
licensors appear on one line joined by `AND`; parse to a list. Then, exactly as
`house-property-parser.md` section 1.4 holds for the borrower list:

> The list names the **licensors**. It carries no shares, no residential status, and no statement of
> who is beneficially entitled to the rent.

Consequences that matter on this side:

- The s.194-IB threshold is **per payee** (section 3.2). Splitting the rent between two licensors can
  take each below Rs 50,000 a month, or not, and the split comes from `landlord_shares` in the facts
  file. **Never default it to equal**, for the same reason `house-property-parser.md` section 2.3
  gives: equal shares are common enough that defaulting to them is right often enough to stop anyone
  checking. Absent shares with more than one licensor is `FACT_MISSING_LANDLORD_SHARES`
  (**blocking**).
- Where shares are present, one Form 26QC is due **per landlord-tenant pair**, not one per tenancy.
- Raise `MULTIPLE_LICENSORS` (info) whenever `first_party` holds more than one name, so the per-payee
  treatment is visible even where the facts file supplied shares.

### 1.3 The agreement body

The numbered summary block and the party recitals:

```
agreement = {
  licensors:            [string],   # summary item 1
  licensees:            [string],   # summary item 2
  premises_address:     string,     # summary item 3, corroborated by SCHEDULE (A). note (a)
  term_months:          number,     # summary item 4, "<n> Months commencing from DD/MM/YYYY"
  commencement_date:    date,       # summary item 4
  license_fee_monthly:  amount,     # summary item 5, corroborated by clause 2 and clause 18
  deposit:              amount,     # summary item 6, corroborated by clause 3 and clause 18
  execution_date:       date|null,  # note (c)
  execution_city:       string|null,
  licensee_prior_address: string,   # from the recital. note (b). NEVER the premises
}
```

**(a) The premises address is the HRA metro determinant.** It comes from summary item 3, corroborated
by `SCHEDULE (A)`. Section 4.4 turns it into the Rule 2A 50%/40% flag, so a wrong address here is a
wrong exemption, not a cosmetic defect.

**(b) The licensee's address in the recital is the address *before* moving in.** The layout reference
is explicit that it is not the tenancy address. Reading it as the premises is not a harmless
mislabel: if the taxpayer moved from Mumbai to Bengaluru, the recital says Mumbai, the premises are
in Bengaluru, and the Rule 2A limb flips from 50% to 40% of salary. Store it as
`licensee_prior_address`, never as an address of the premises, and raise
`RECITAL_ADDRESS_NOT_PREMISES` (info) whenever the two cities differ, so the divergence is seen
rather than silently resolved.

**(c) Handwritten dates and signatures are generally not recoverable.** Where `execution_date` is
handwritten it stays `null` and raises `EXECUTION_DATE_UNRECOVERABLE` (warn). It must **never** be
back-filled from `estamp.issued_date`: the stamp is purchased before execution, sometimes weeks
before, and using it shifts the tenancy start, which shifts the HRA segments and can shift the
s.194-IB deduction month.

### 1.4 Clauses

Clause numbering is continuous through the document but varies by state, vendor and drafter. **Key on
the heading text; record the observed number; never rely on it.**

| Clause heading | Extracted | Feeds |
|---|---|---|
| `License Fee` | `license_fee_monthly`, escalation terms if any | 3, 4 |
| `Deposit` | `deposit`, instalment schedule | carried only |
| `TDS Payment` | `contract_rate_pct`, `contract_net_to_landlord`, `contract_tds_amount`, `contract_deposit_deadline`, `contract_forms_named[]`, any residential-status assertion | 2.1, 3.5 |
| `Period` / `Term` | `term_months`, `commencement_date` | 1.5 |
| `Lock-in Period` | `lock_in_months` | 1.5 |
| `Termination` | notice terms | 1.5 |
| `Miscellaneous Clauses` | restated monthly rental, deposit instalments with dates and references | `X3`, `X4` |

An escalation term in the License Fee clause (a mid-term step-up, commonly at 11 months) makes the
monthly fee a **function of the month**, not a constant. v0 extracts it and, if any escalation date
falls inside the FY, raises `RENT_ESCALATION_IN_FY` (warn): every downstream figure must then come
from `rent_paid_by_month`, and any code path that multiplies one monthly figure by a month count is
wrong. Section 7 defers modelling the escalation itself.

### 1.5 The tenancy window is not the financial year

```
fy_window          = 2025-04-01 .. 2026-03-31
tenancy_window     = commencement_date .. commencement_date + term_months
fy_overlap_months  = whole months of tenancy_window inside fy_window
```

Both computations need the **overlap**, never the term:

- s.194-IB deducts in the last month **of the FY or of the tenancy, whichever is earlier**, on the
  aggregate rent for that period (section 3.2).
- Rule 2A is period-wise over months of **occupation** (section 4.3).

And the term is not evidence the tenancy ran. A lock-in clause does not guarantee occupation, a
termination clause permits early exit, and `rent-agreement-layout.md` section 6 lists occupancy for
the stated term as a structural absence. `occupancy_months_in_fy` is therefore a **fact**, not a
derivation. Where it is absent, `FACT_MISSING_OCCUPANCY_MONTHS` (**blocking**) for the HRA feed; the
withholding object can still proceed from `rent_paid_by_month`, since what was paid is what is
withheld against.

---

## 2. The residence fork and the missing-fact model

### 2.1 The fork is the landlord's residential status, not the rent quantum

This is the single most consequential rule in the spec.

> **Resolve `landlord_residential_status` first. The Rs 50,000 monthly threshold exists only inside
> the resident branch. There is no threshold at all under s.195.**

An implementation that branches on quantum first reads a Rs 20,000-a-month tenancy, finds it under
the threshold, and reports no obligation. If the landlord is non-resident, s.195 bit from rupee one,
the tenant is an assessee in default under s.201(1), and 1% per month has been running since the
first payment. The error is silent, it compounds monthly, and the quantum that triggered it is
precisely the quantum at which nobody looks.

Rules:

- The fact is **required with no default in either direction.** Absent ->
  `FACT_MISSING_LANDLORD_RESIDENTIAL_STATUS` (**blocking**), every leaf of the `withholding` object
  `null`, and specifically **`tds_required` is `null`, never `false`.** The object itself stays
  **present with its section-6 shape intact**: a null leaf, never a null object, so a consumer that
  reads `withholding.per_payee[]` gets an empty-or-nulled list rather than a type error. `false` is a computed answer meaning
  "we checked and nothing is due"; a consumer that reads it files nothing and moves on.
- **Nothing infers status.** Not an Indian address on the agreement, not an Indian PAN, not an Indian
  bank account (an NRO account is *evidence of the opposite*), not the name, not the fact that the
  landlord signed in person. Non-resident landlords routinely hold all four.
- The agreement's own assertion, including the passing parenthetical the layout reference records, is
  a **contractual assertion, not verified status**. It raises `LANDLORD_NR_ASSERTED_IN_AGREEMENT`
  (warn) and may corroborate the fact, but can never satisfy the requirement. **The absence of such
  a mention is not evidence of residence**, and must raise nothing at all: silence is not a signal.
- Provenance for this fact is graded harder than most. Evidence-backed values are
  `tax_residency_certificate`, `passport_stay_record`, and `landlord_declaration` **accompanied by**
  one of those. A bare `landlord_declaration` or `operator_unverified` is asserted-class and raises
  `FACT_ASSERTED_UNVERIFIED`. As in `house-property-parser.md` section 0.3, warn is a **floor, not a
  ceiling**: a deployment may make this fact blocking-unless-evidenced, and should.
- Status under s.6 is determined for the **previous year as a whole**, so there is no mid-year switch
  of section. The operational consequence is uncomfortable and must be surfaced rather than smoothed:
  a landlord who ends the year non-resident makes the **whole year's** rent s.195 rent, including
  months already paid without deduction. Raise `STATUS_DETERMINED_YEAR_END` (info) on every tenancy
  where status is asserted rather than certificate-backed, carrying the instruction that the position
  is provisional until the year closes.

### 2.2 The facts file, and the contract it shares with the landlord side

`facts.yaml` uses the model defined in `house-property-parser.md` section 0.3, unchanged:

```yaml
landlord_residential_status:
  value: non_resident
  provenance: tax_residency_certificate
  source_ref: "<doc-id>"
```

- `provenance` is **mandatory** on every fact; absent -> treated as asserted plus `PROVENANCE_ABSENT`
  (warn). Unrecognised -> treated as asserted plus `PROVENANCE_UNKNOWN` (warn), never promoted.
- Every consumed fact is echoed into `output.assumptions[]` with value, provenance and
  `evidence_backed`. A fact used but not echoed is a defect.

**Joint ownership of the provenance enum.** The two specs read one facts file, so the enum is the
**union** and both specs recognise all of it. This spec adds tenant-side values:

| Class | Added by this spec |
|---|---|
| evidence-backed | `bank_statement`, `rent_receipt`, `salary_slip`, `form_26as`, `tax_residency_certificate`, `passport_stay_record` |
| asserted | `landlord_declaration` (unaccompanied), `operator_unverified` |

A value one spec knows and the other does not would raise `PROVENANCE_UNKNOWN` on a perfectly good
facts file, so **adding a provenance value requires updating both specs in the same change.** That
constraint is the point of stating the enum jointly rather than twice. `house-property-parser.md`
section 0.3 now carries the same union table from the landlord side, so the enum is defined once and
referenced from both, not asserted here and omitted there.

**Each parser validates provenance only for the facts it consumes, and passes every unrelated fact
through untouched and without warning.** The shared `facts.yaml` carries landlord-side facts this
tenant-side spec never reads; they are neither validated, nor echoed, nor allowed to raise
`PROVENANCE_UNKNOWN`, `PROVENANCE_ABSENT` or `FACT_ASSERTED_UNVERIFIED` here. The provenance guards
above and the `assumptions[]` echo bind the facts consumed in section 2.3 only. `house-property-parser.md`
section 0.3 states the mirror rule from the landlord side, so a facts file valid for one spec never
raises a spurious provenance flag under the other.

### 2.3 Facts consumed

| Fact | Type | Notes |
|---|---|---|
| `landlord_residential_status` | `resident` \| `non_resident` | **Never defaulted.** Section 2.1 |
| `landlord_pan` | PAN \| `absent` | s.206AA (3.4); HRA documentation (4.5). `absent` is a value, not a null |
| `landlord_shares[]` | list of `{ref, share}` | **Never defaulted.** Section 1.2(c). Must sum to 1 |
| `rent_paid_by_month` | map month -> amount | The agreement can never supply this. Section 0.1 |
| `occupancy_months_in_fy` | list of months | Occupation, not tenure. Section 1.5 |
| `premises_city` | string | Rule 2A metro flag (4.4); corroborates the extracted address |
| `salary_components_by_period[]` | `{from, to, basic, da, da_in_retirement_benefits, commission_on_turnover}` | Not derivable from the Form-16 feed. Section 4.2 |
| `hra_received_by_period[]` | `{from, to, amount}` | Not derivable from the Form-16 feed. Section 4.2 |
| `tds_actually_deducted` | amount \| `none` | Exposure (3.6). `none` is a value |
| `tds_actually_deposited` | `{amount, date}` \| `none` | Exposure (3.6) |
| `statement_filed` | `{form, date}` \| `none` | s.234E, s.271H (3.6) |
| `landlord_total_income_band` | band \| `unknown` | **Not an input to the deduction rate.** The s.195 surcharge band comes from the sum paid to the payee (3.3). Carried for the human only, and `unknown` is the normal value |
| `lower_deduction_certificate` | `{section, rate, ref}` \| `none` | s.195(2) / s.197 (3.3) |
| `net_of_tax_contract` | boolean | s.195A gross-up (3.5) |

**High-impact facts**, where a wrong value silently changes the answer rather than producing an
obviously absurd one:

```
landlord_residential_status, landlord_pan, landlord_shares, rent_paid_by_month,
occupancy_months_in_fy, premises_city, salary_components_by_period, hra_received_by_period,
tds_actually_deducted, tds_actually_deposited
```

Each of these carrying asserted provenance raises `FACT_ASSERTED_UNVERIFIED` naming the fact.

### 2.4 Required-but-absent is blocking, and dependents are null

Identical discipline to `house-property-parser.md` section 2.1, restated because it binds here too:

1. Raise `FACT_MISSING_<NAME>` (**blocking**).
2. Set every dependent output to **`null`, never `0`**, and propagate: any line whose inputs include
   a `null` is itself `null` and never falls back to treating the unknown as zero.

> **A blocking flag nulls what it feeds, and nothing else.** Dependency is read off the statute, not
> off the flag's prefix. `FACT_MISSING_LANDLORD_RESIDENTIAL_STATUS` nulls the withholding object,
> because s.194-IB and s.195 turn on that fact; it must leave the HRA feed alone, because s.10(13A)
> and Rule 2A never mention the landlord's residential status. Nulling the whole output on any
> blocking code is the same defect as blanket-zeroing it: section 2.4 defines `null` as **not
> determinable**, so reporting a computable exemption as `null` tells a downstream regime comparison
> that the old regime is uncosted when it is not. Section 0.1 already holds that the two obligations
> are genuinely independent; this rule is that holding applied to blocking.

The three most dangerous zeroes on this side, each of which reads as an all-clear:

| Field | `0`/`false` reads as | Correct value when unknown |
|---|---|---|
| `withholding.tds_required` | "nothing to deduct" | `null` |
| `exposure.total` | "you are clean" | `null` |
| `hra_feed.exempt_if_old_regime` | "no exemption available" | `null` |

The dual error is nulling the **container** rather than the field: `hra_feed: null` in place of an
`hra_feed` object whose figures are `null`. That is forbidden by the same rule, and 4.1 states the
shape the object always takes.

---

## 3. Withholding: the statute over the contract

### 3.1 The resolution order

```
(1) landlord_residential_status                      required, no default          [2.1]
(2) branch:  non_resident -> s.195,   NO threshold
             resident     -> s.194-IB, threshold test on rent per payee            [3.2, 3.3]
(3) split rent per payee by landlord_shares          never defaulted               [1.2c]
(4) rate build-up from the statute alone             contract not consulted        [3.2, 3.3]
(5) s.206AA overlay                                                                [3.4]
(6) reconcile against the contractual split          compare, never consume        [3.5]
(7) exposure, if actual deduction diverges                                         [3.6]
```

The quantum test appears at step (2) and **only in one branch**. Step (4) reads no field extracted
from the agreement's clause 4; that clause enters only at step (6), as the right-hand side of a
comparison.

### 3.2 Resident landlord: s.194-IB

| Element | Position |
|---|---|
| Rate | **2%** |
| Rate basis | Reduced from 5% by Finance (No. 2) Act 2024 with effect from **01-Oct-2024**. FY 2025-26 begins after that date, so the **whole year is 2%** and no split-rate treatment arises |
| Threshold | Rent **exceeding Rs 50,000** for a month or part of a month, **per payee** |
| When | **Once**, in the last month of the FY, or the last month of the tenancy if it ends earlier, on the **aggregate** rent for that period |
| TAN | **Not required.** s.203A does not apply to 194-IB |
| Statement | **Form 26QC**, challan-cum-statement, within **30 days** from the end of the month in which deduction is made |
| Certificate | **Form 16C**, within **15 days** from the 26QC due date |
| Per payee | One 26QC per landlord-tenant pair per FY |

`rate_basis` is emitted as text, not discarded, so that a later reader who copies this spec into
FY 2024-25 sees immediately that the flat 2% is a consequence of the date boundary and not a
constant. A FY 2024-25 tenancy splits at 01-Oct-2024 and this spec does not cover it.

**`tan_required: false` is emitted explicitly.** A tenant who obtains a TAN and files Form 26Q has
filed the wrong return: 26QC is PAN-based and the deduction is reported against the tenant's PAN.
Emitting the field rather than omitting it is what stops an implementation from reaching for the
non-resident branch's answer by default.

**The part-month threshold is an unsettled reading and is pinned, not asserted.** s.194-IB(1) speaks
of rent "exceeding fifty thousand rupees for a month or part of a month". Where a tenancy begins
mid-month and the first payment is a pro-rated amount below Rs 50,000 under a monthly rate above it,
two readings are available. Whenever a part-month payment occurs, emit into
`output.interpretations[]`:

```json
{ "code": "PINNED_INTERPRETATION",
  "topic": "194ib_part_month_threshold",
  "position": "the threshold is tested against the contractual monthly rate, not against the pro-rated part-month payment",
  "basis": "the words 'or part of a month' read as extending the charge to broken months rather than as creating a lower effective threshold for them; the contrary reading tests the sum actually paid for the part month. Not settled by the section itself.",
  "confidence": "unsettled",
  "action": "human confirmation required before filing" }
```

The position is deliberately the one that deducts more. Where the two readings diverge only in a
broken first month, the cost of the pinned position is a small over-deduction the landlord recovers
in their own return; the cost of the other is a s.201 default.

### 3.3 Non-resident landlord: s.195

| Element | Position |
|---|---|
| Threshold | **None.** Deduction from rupee one |
| Chargeability | Rent from immovable property situated in India is Indian-source income and chargeable, so no separate chargeability determination arises for this document class |
| Rate | **"Rates in force"** on the sum chargeable: 30% base for a non-resident individual, **plus surcharge by income band, plus 4% cess** |
| When | At **credit or payment, whichever is earlier**, so **per payment**, not once a year |
| TAN | **Mandatory** (s.203A) |
| Statement | **Form 27Q**, quarterly |
| Certificate | **Form 16A** |
| Deducting less | Lawfully only via **s.195(2)** (application by the payer) or a **s.197** certificate held by the landlord |

**The rate is a conditional build-up, never a constant.** `31.2%` is the **no-surcharge case**, which
is the case on essentially every residential tenancy, so it is usually the answer. It is still built
rather than hard-coded, because a hard-coded 31.2% survives unchanged into the bands where it is
wrong:

```
effective = 30 * (1 + surcharge_pct/100) * 1.04
```

**The surcharge band is keyed to the sum this deductor pays this payee, not to the landlord's total
income.** Part II of the First Schedule to the Finance Act levies the deduction surcharge by
reference to "the income or the aggregate of such incomes paid or likely to be paid and subject to
the deduction". That is the aggregate rent this tenant pays this landlord in the year, which the
tenant knows exactly because it is its own rent:

```
surcharge_base = aggregate rent paid or payable to this payee in the FY   [per payee, 3.1 step (3)]
```

| `surcharge_base` | Surcharge | Effective |
|---|---|---|
| up to Rs 50,00,000 | 0% | 31.2% |
| above Rs 50,00,000 to Rs 1,00,00,000 | 10% | 34.32% |
| above Rs 1,00,00,000 to Rs 2,00,00,000 | 15% | 35.88% |
| above Rs 2,00,00,000 to Rs 5,00,00,000 | 25% | 39.0% |
| above Rs 5,00,00,000, reading A (Part II as written) | 37% | 42.744% |
| above Rs 5,00,00,000, reading B (s.115BAC(1A) proviso) | 25% | 39.0% |

**The four lower bands are settled. The top band above Rs 5,00,00,000 is not, and it is pinned
rather than asserted.** One reading takes Part II of the First Schedule as written, where the top
slab levies 37% (effective 42.744%). The other reads the proviso Part II itself carries, capping
surcharge at 25% where the income is chargeable under s.115BAC(1A): that regime is now the DEFAULT,
so the cap may reach the deduction rate and give 25% (effective 39.0%). The question is genuinely
open, so this spec does not pick one. It emits both readings as candidates for the band and,
whenever the selected band is the above-5cr band, records a `PINNED_INTERPRETATION` into
`interpretations[]` rather than a single computed rate:

```json
{ "code": "PINNED_INTERPRETATION",
  "topic": "s195_above_5cr_surcharge",
  "position": "the above-5cr surcharge is unsettled between 37% (effective 42.744%) and 25% (effective 39.0%); no single rate is computed for this band without human confirmation",
  "alternatives": [
    { "reading": "part_ii_as_written",  "surcharge_pct": 37, "effective_pct": 42.744,
      "basis": "Part II of the First Schedule levies 37% on the top slab; the 25% cap is read as an s.115BAC assessment feature that does not enter the deduction rate" },
    { "reading": "s115bac_1a_proviso",  "surcharge_pct": 25, "effective_pct": 39.0,
      "basis": "the proviso in Part II caps surcharge at 25% where income is chargeable under s.115BAC(1A), which is now the DEFAULT regime, so the cap reaches the deduction rate" }
  ],
  "confidence": "unsettled",
  "action": "human confirmation required before filing" }
```

This is the same discipline the s.115BAC let-out-loss carry-forward pin uses in
`house-property-parser.md` section 3.8: an unsettled question is recorded and kept visible with both
bases cited, never resolved silently by picking one and saying nothing. The earlier draft asserted
"the top band is 37% with no regime alternative" on the ground that the 25% cap is purely an
assessment feature; because Part II carries the s.115BAC(1A) cap in its own text and that regime is
now the default, that assertion is not safe to make as settled law.

Therefore:

- Emit the whole ladder as `rate_buildup.candidates[]`, each carrying `surcharge_pct` and its
  arithmetic `effective_pct`, so the figures are derived and the band selection is visible.
- Where `surcharge_base` is determinable **and falls in one of the four lower bands**, select the
  band from it, populate `surcharge_pct` and `effective_pct`, and compute every `tds_amount`. Raise
  `SURCHARGE_BAND_FROM_PAYMENTS` (info) carrying the base and the band selected, so the basis of the
  selection is on the record.
- The above-5cr band is the one exception to auto-selection. Where `surcharge_base` falls above Rs
  5,00,00,000 the band is still recorded via `SURCHARGE_BAND_FROM_PAYMENTS`, but `surcharge_pct`,
  `effective_pct` and every `tds_amount` for the payee are left `null` and a `PINNED_INTERPRETATION`
  (topic `s195_above_5cr_surcharge`, confidence `unsettled`) is emitted carrying both the
  37%/42.744% and the 25%/39.0% readings and their competing bases, because the rate is genuinely
  unsettled and must be confirmed by a human before filing. No fixture exercises this band.
- `SURCHARGE_BAND_UNKNOWN` (**blocking**) is reserved for the case where `surcharge_base` is itself
  not determinable, that is where `rent_paid_by_month` is absent or the per-payee split is blocked.
  It is **not** raised merely because the landlord's total income is unknown, and it is not the
  normal case. Keying it to total income makes an ordinary tenancy undeterminable, so the tenant
  deducts nothing and s.201(1A) runs at 1% a month, which is exactly the failure section 2.1 exists
  to prevent.
- A `lower_deduction_certificate` fixes the rate and overrides the build-up.

Where `surcharge_base` really is unknown, blocking would leave a tenant with nothing, and deducting
nothing is the worst available outcome. So the object then also carries a floor, fenced so it cannot
be mistaken for the answer:

```json
"surcharge_unknown_floor": { "rate_pct": 31.2, "is_computed_answer": false,
  "meaning": "the no-surcharge case; deducting at this rate leaves exposure for the difference if the landlord is in any surcharge band",
  "lawful_cure": "s.195(2) application by the tenant, or a s.197 certificate obtained by the landlord" }
```

Section 6.1 check (3) asserts that no `tds_amount` is ever populated while
`SURCHARGE_BAND_UNKNOWN` is present, so the floor can be read by a human and can never leak into a
computed figure.

**s.195A gross-up** applies where the contract puts the tax on the tenant (section 3.5).

### 3.4 s.206AA, and why it is a no-op on the non-resident branch

s.206AA requires deduction at the **higher** of the rate in force and **20%** where the payee has not
furnished a PAN.

**Resident branch.** Landlord PAN absent -> **20%**, subject to the proviso to s.194-IB(4): the
deduction **shall not exceed the amount of rent payable for the last month** of the previous year or
of the tenancy. The cap is that one month's rent, not the aggregate, and the shortfall between 20% of
aggregate rent and that cap is **not** the tenant's default, because the statute itself caps it.
Emit `s206AA: { applied: true, rate_pct: 20, cap_basis: "last_month_rent", cap_amount: <amt>,
capped: true|false }` and raise `S206AA_RESIDENT_20PCT` (warn).

**Non-resident branch.** 206AA applies in law and is **inoperative in arithmetic**: rates in force
are at least 31.2%, which already exceeds 20%, so the "higher of" test never selects 20%.

> **Invariant: on the s.195 branch, s.206AA never changes the rate. It must not be "applied" by
> setting the rate to 20%, and it must not be applied by adding 20%.**

Both mistakes occur. The first *reduces* the deduction below the statutory rate while appearing to
tighten it, which is the more dangerous of the two. Emit
`s206AA: { applied: true, inoperative: true, reason: "rates in force exceed 20%" }` and raise
`S206AA_INOPERATIVE_NR` (info).

The Rule 37BC relief from 206AA, available where a non-resident furnishes alternative particulars,
covers interest, royalty, fees for technical services and payments on transfer of a capital asset.
**Rent is not among them**, so the relief does not reach this case. This changes no arithmetic and is
recorded so that nobody claims it to justify a lower rate.

### 3.5 Reconciling the contractual TDS split

> **The contract is not the statute. A drafted rate can be wrong, stale, or copied from a template
> for a different fact pattern. The contract governs the parties' private allocation of a burden; it
> cannot amend the Act, and it cannot create or extinguish an obligation to the revenue.**

Procedure, in order:

1. Extract `contract_rate_pct`, `contract_net_to_landlord`, `contract_tds_amount`,
   `contract_deposit_deadline`, `contract_forms_named[]` from the TDS Payment clause.
2. Run `X1` and `X2` (section 0.3) on the contract's own figures.
3. **Disambiguate a failure**, and record which conclusion was drawn:

   | `X3` (three restatements of the monthly fee) | Conclusion | Flag |
   |---|---|---|
   | agree | The fee survived OCR, so the split arithmetic is wrong **in the document** | `CONTRACT_SPLIT_ARITHMETIC_WRONG` (warn) |
   | disagree | The document is coherent and the **OCR misread** one instance | `OCR_AMOUNT_DIVERGENCE` (**blocking**) |

   These are two different failures with two different human actions: one is a call to the drafter,
   the other is a re-scan. A spec that emits a single undifferentiated "mismatch" sends the human
   down the wrong one half the time.
4. **Recompute the statutory rate independently** from `landlord_residential_status` alone. The
   contract's rate is never an input, never a fallback for a missing rate, and never a tie-breaker.
5. Compare, and classify the divergence:

   | Code | Condition | Severity | Note |
   |---|---|---|---|
   | `CONTRACT_RATE_STALE` | Contract states 5% where the statute gives 2% | warn | The 01-Oct-2024 reduction is exactly the stale-template case; a 2025 tenancy drafted from a 2023 precedent says 5% |
   | `CONTRACT_RATE_WRONG_SECTION` | Contract names a section or form inconsistent with the fork, e.g. Form 26QC or s.194-IB against a non-resident landlord, or s.194-I where the tenant is not liable to audit | warn | The named **form** is as diagnostic as the named rate |
   | `CONTRACT_RATE_BELOW_STATUTE` | Contractual rate lower | **blocking** | Following the contract creates the s.201 exposure in section 3.6. It blocks **filing**, and it does **not** null `tds_amount`: the statutory figure was computed at step (4) without reference to the contract, and nulling it because the contract is wrong is the contract being consumed by the back door |
   | `CONTRACT_RATE_ABOVE_STATUTE` | Contractual rate higher | warn | Over-deduction is not the tenant's default, but whatever was deducted **must still be deposited**: deducted-not-deposited runs at 1.5% per month |

   These rows are **independently triggered**, so several fire on one contract: here the clause both
   names Form 26QC / s.194-IB against a non-resident (`CONTRACT_RATE_WRONG_SECTION`) and states 5%
   against a 31.2% floor (`CONTRACT_RATE_BELOW_STATUTE`). Emit **every** matching row as its own
   entry in `flags[]` at its own severity. The scalar `contract_reconciliation.divergence` is a
   summary of that set, not a substitute for it: it carries the **most severe** matching
   classification, a blocking row outranking a warn row, so where both fire `divergence` is
   `below_statute`. Collapsing to `wrong_section` would report a filing-blocking under-deduction as a
   mere warn and drop the more consequential finding. Where several rows of **equal** severity
   match, the order of the rows in this table breaks the tie, so a stale template that is
   consequently above the statute reports `stale`, naming the cause rather than the symptom.

6. **Net-of-tax clauses.** Where the clause makes the rent net to the landlord with the tax borne by
   the tenant, s.195A grosses the income up for the purposes of deduction under Chapter XVII-B:

   ```
   grossed_up = net / (1 - effective_rate)
   ```

   On the non-resident branch `effective_rate` is `null` while `SURCHARGE_BAND_UNKNOWN` stands, so
   `grossed_up` is `null` too, and the gross-up cannot be quietly computed at the 31.2% floor. Raise
   `NET_OF_TAX_GROSS_UP` (warn) only where `net_of_tax_contract` is true, or the clause puts the tax
   **on top of** the monthly fee, which on the page reads as `contract_net_to_landlord ==
   license_fee_monthly` with the tax stated in addition. A clause whose split satisfies `X1`
   (`net + tax == fee`) is an **ordinary deduction out of the fee**, borne by the landlord, and is
   not a net-of-tax arrangement. Every conventional TDS clause is drafted that way, so raising the
   flag on the split alone fires it on every document and trains the reader to ignore it.

7. A clause allocating the TDS burden to the landlord's account, or indemnifying the tenant, is a
   **private indemnity between the parties**. It is recorded and it changes no obligation, no rate
   and no exposure figure.

### 3.6 Exposure

Computed only from `tds_actually_deducted`, `tds_actually_deposited` and `statement_filed`. Where
those facts are absent, `FACT_MISSING_TDS_ACTUALLY_DEDUCTED` (**blocking**) and every exposure field
is `null`. **`exposure.total: 0` means "computed, and you are clean", and is the most damaging
possible default on this side.**

| Provision | Trigger | Charge |
|---|---|---|
| s.201(1) | Failure to deduct, or to pay after deducting | Assessee in default for the tax |
| s.201(1A)(i) | **Failure to deduct** | **1% per month or part**, from the date the tax was deductible to the date it is deducted |
| s.201(1A)(ii) | **Deducted, not deposited** | **1.5% per month or part**, from the date of deduction to the date of payment |
| s.234E | Late statement (26QC or 27Q) | **Rs 200 per day** of delay, **capped at the TDS in that statement** |
| s.271H | Failure to furnish the statement | **Rs 10,000 to Rs 1,00,000** |

Three details that are routinely dropped and each of which changes the number:

- **"Month or part of a month" means a part month counts as a whole one.** A one-day slip across a
  month boundary costs a full month's interest at either rate. Interest is computed on whole months
  by that rule, never pro-rated by days.
- **The two rates are not interchangeable.** 1% is for not deducting; 1.5% is for deducting and
  sitting on it. Selecting by the wrong predicate understates or overstates by half as much again.
  The predicate is `tds_actually_deducted == none`, not whether a payment was late.
- **s.271H(3) relief.** The penalty is **not leviable** where the statement is delivered **within one
  year** of the due date **and** the tax, the s.234E fee and the s.201(1A) interest have been paid.
  Omitting this relief reports a penalty on a taxpayer who does not owe one, and the natural
  remediation, filing now, is exactly what the relief rewards. Emit
  `s271H: { exposed: bool, relief_available: bool, relief_basis: "s.271H(3): within one year of the
  due date, with tax, fee and interest paid", days_remaining_for_relief: <n>|null }`.

The **first proviso to s.201(1)** relieves the payer from assessee-in-default status where the payee
has furnished a return, included the income, paid the tax and furnishes an accountant's certificate
in **Form 26A**. Interest under s.201(1A) still runs, from the date the tax was deductible to the
date the payee furnished their return. Whether that proviso reaches a **non-resident** payee has been
amended over time and must be **verified against the current text** before it is relied on; v0 emits
`s201_proviso: { route: "Form 26A", verified_for_non_resident_payee: null }` and does not net it off.

**Interest accrues, so an exposure figure without a date is meaningless.** Every exposure object
carries `as_of_date`, and a consumer that caches one without it will silently report a stale number.

---

## 4. HRA u/s 10(13A): the period-wise computation

`regime-comparison.md` owns the narrative and the decision heuristic. **This section owns the
computation**, and where the two read differently this section governs.

### 4.1 The feed is regime-conditional data, not a regime decision

s.10(13A) is **old regime only**; under s.115BAC the exemption is not available. But the regime is a
**return-level choice made after both computations exist**, and it is precisely what the feed is for.
So this spec does not require a regime fact and does not branch on one. It emits both:

```
exempt_if_old_regime : <computed>
exempt_if_new_regime : 0            # computed and disallowed, not unknown
```

`exempt_if_new_regime` is `0`, not `null`, for the same reason `house-property-parser.md` section 3.8
emits `interest_24b.allowed = 0` for a self-occupied property under the new regime: the answer is
known, and it is zero. Raise `HRA_DISALLOWED_115BAC` (info) whenever `exempt_if_old_regime` is
non-zero, so a taxpayer choosing the new regime sees what the choice costs.

**`hra_feed` is an object on every run, and is never itself `null`.** Whatever blocks the feed,
the object is emitted and the *fields inside it* carry the nulls:

```
hra_feed:
  computable            : false      # boolean, never null: whether a single old-regime figure exists
  segments              : []         # empty list where no segment is derivable, not null
  exempt_if_old_regime  : null       # not determinable (2.4)
  exempt_if_new_regime  : 0          # still computed and still disallowed
  exempt_bounds         : null       # or the pair, where 4.2's DA ambiguity produced one
  landlord_pan_required : <computed> # keyed off rent paid in the FY, which the feed does not need
  form16_crosscheck     : { ..., status: "UNCOMPUTED" }
```

Replacing the whole object with `null` is a defect, not a shorthand for it. `null` at
`hra_feed` collapses three distinguishable states into one: "no feed was supplied", "a feed was
supplied but the exemption is not determinable", and "the exemption is determinable and is zero".
It also destroys the fields that do **not** depend on the missing input. `exempt_if_new_regime`
is `0` whatever happened, by the paragraph above; `landlord_pan_required` is keyed off rent paid
in the FY under s.10(13A)'s fourth proviso and never off the Form 16; and `computable: false` is
the parser's own answer, which a consumer cannot recover from an absent object. It is the same
error as blanket-nulling the withholding object, which the 2.4 rule already forbids: a blocking
flag nulls what it feeds, and `NO_FORM16_FEED` feeds the exemption figure, not the container.

Consumers may therefore index `hra_feed` unconditionally. A check written as
`.hra_feed.exempt_if_old_regime == null` is satisfied by both shapes and so cannot police this;
the shape is asserted directly with `(.hra_feed | type) == "object"`.

**The employer's regime does not bind the return.** `form16-parser` reports `meta.regime` for the
employer's TDS. A taxpayer whose employer deducted under the new regime may still file under the old
one, in which case the exemption was never granted in Form 16 and is claimed in the return, producing
a refund and requiring Schedule S to be restated. Raise `REGIME_DIVERGENCE_EMPLOYER_VS_RETURN` (info)
whenever the Form-16 feed says `new` and `exempt_if_old_regime` is non-zero. Suppressing the HRA feed
because the Form 16 says `new` would pre-empt the very comparison the feed exists to enable.

### 4.2 What the Form-16 feed can and cannot supply

This spec **consumes** `form16-parser`'s published output and never re-parses a Form 16. Reading its
section 8 schema against Rule 2A's inputs produces a finding that shapes the rest of this section:

| Rule 2A input | Present in `form16-parser` output? | Source used here |
|---|---|---|
| Actual **HRA received** | **No.** Only `section10_exemptions.hra_10_13A`, which is the **exemption granted**, not the allowance paid | fact `hra_received_by_period` |
| **Basic** salary | **No.** `gross_17_1` is a single figure for salary u/s 17(1) | fact `salary_components_by_period` |
| **DA** (retirement-benefit) | **No** | fact `salary_components_by_period` |
| **Commission on turnover** | **No** | fact `salary_components_by_period` |
| **Rent paid** | **No.** Not a Form 16 item at all | fact `rent_paid_by_month` |
| Employment **periods** | **Yes**: `employers[].period_from` / `period_to` | consumed, as segment boundaries (4.3) |
| Employer's **granted exemption** | **Yes**: `section10_exemptions.hra_10_13A` | cross-check only (4.6) |
| Employer's **regime** | **Yes**: `meta.regime` | not binding (4.1) |

> **`gross_17_1` must never be substituted for Rule 2A salary.** Rule 2A salary is
> **basic + DA (to the extent it enters retirement benefits) + commission on turnover**. Gross salary
> includes the HRA itself, every other allowance, and perquisites.

The substitution is not conservatively wrong, which is why it cannot be waved through: inflating
salary **shrinks** limb 2 (`rent paid - 10% of salary`) and **inflates** limb 3 (`40%/50% of salary`).
The two move in opposite directions, so the direction of the error in the least-of depends on which
limb binds, and it cannot be signed in advance.

Absent components -> `FACT_MISSING_SALARY_COMPONENTS` (**blocking**); the HRA feed's computed
figures are `null` and `computable` is `false`. The `hra_feed` object is still emitted, per 4.1.

**DA that does not enter retirement benefits does not count.** Where the facts file gives DA without
stating whether it forms part of retirement benefits, the ambiguity again cuts both ways: excluding
it raises limb 2 and lowers limb 3. v0 therefore refuses to pick, computes both, and emits bounds:

```
exempt_if_old_regime : null
exempt_bounds        : { excluding_da: <amt>, including_da: <amt> }
```

with `DA_TERMS_UNKNOWN` (**blocking**). The bounds are informative for the human; the single figure
stays `null`, on the same pattern as the s.195 surcharge floor in section 3.3.

### 4.3 The computation is period-wise, and the least is taken per segment

**Segment boundaries.** A new segment starts in any month in which **any** factor changes:

- HRA received changes
- any Rule 2A salary component changes (including at a job change, whose dates come from
  `form16.employers[].period_from`/`period_to`)
- rent paid changes, including to or from zero
- the premises city changes, flipping the metro limb
- occupation starts or ends

**Per segment**, over that segment's months only:

```
limb_1 = HRA actually received in the segment
limb_2 = rent paid in the segment  -  10% of Rule-2A salary for the segment
limb_3 = (50% if metro else 40%) of Rule-2A salary for the segment
exempt_segment = max(0, min(limb_1, limb_2, limb_3))
```

```
exempt_if_old_regime = sum over segments of exempt_segment
```

> **Invariant: the least is taken per segment and the segment results are summed. It is never the
> least of three annual totals.** The two agree only where nothing changed all year.

- **Months with no rent paid contribute zero**, and the HRA received in those months is fully
  taxable. They do not average against months that had rent. A tenancy commencing in September makes
  April to August five zero-exemption months, not a fifth of a year's smoothing.
- **`limb_2` is floored at zero per segment.** A negative segment must not offset a positive one; a
  month in which 10% of salary exceeded the rent yields no exemption, not a deduction from another
  month's.

**Annualising a mid-year tenancy is materially wrong**, and wrong in both directions at once: it
subtracts twelve months of 10%-of-salary from the rent of however many months were actually paid,
understating limb 2, while taking twelve months of HRA and twelve months of salary into limbs 1 and 3,
overstating both. Which error survives into the answer depends on which limb binds, so the result is
not merely imprecise but unsigned. Raise `ANNUALISATION_REJECTED` (info) on any tenancy whose
occupancy is shorter than the FY, recording that the period-wise path was taken.

**Segments are whole months.** Rule 2A works in months. A factor that changes mid-month attributes
that whole month to the new segment, and raises `SEGMENT_MID_MONTH_CHANGE` (warn) so the
approximation is visible rather than assumed.

### 4.4 Metro is Rule 2A's list, and it comes from the premises

Rule 2A names **Bombay, Calcutta, Delhi and Madras** and nothing else, that is **Mumbai, Kolkata,
Delhi and Chennai**. The 50% limb applies to those four. **Everything else is 40%**, including
Bengaluru, Hyderabad, Pune, Ahmedabad and every other metropolitan city in ordinary speech.

**Delhi means Delhi.** Gurugram, Noida, Faridabad and Ghaziabad are not Delhi and take 40%, however
the tenancy is described commercially.

The flag derives from the **premises address** (section 1.3(a)), corroborated against
`facts.premises_city`. It does **not** derive from:

- the licensee's prior address in the recital (section 1.3(b)),
- the employer's location or the office the taxpayer attends,
- the city on the e-Stamp cover, which is the stamp vendor's state, or
- the city of execution.

All four are wrong for the same reason: the exemption follows where the taxpayer **lived**. Where the
extracted premises city and `facts.premises_city` disagree, raise `PREMISES_CITY_CONFLICT`
(**blocking**), because the divergence is exactly a 10-percentage-point swing in limb 3 and there is
no safe side to pick. A taxpayer who moves cities mid-year changes the metro flag and therefore
starts a new segment (section 4.3).

### 4.5 Landlord PAN above Rs 1,00,000 of annual rent

Where rent **paid** in the FY exceeds **Rs 1,00,000**, the landlord's PAN is required. Two things
about this rule are commonly stated wrongly:

- **The threshold is on rent actually paid in the FY, not on the contractual annual rate.** A tenancy
  commencing in January at Rs 40,000 a month pays Rs 1,20,000 a year contractually but only
  Rs 1,20,000 across three FY months, that is Rs 1,20,000 contractually and Rs 1,20,000 within the
  year only if three months of it fall inside it. Compute from `rent_paid_by_month` over the FY, never
  from `license_fee_monthly * 12`.
- **No statute denies the exemption for the PAN's absence.** It is an **employer-documentation**
  requirement, administered through the circulars governing employer TDS on salary. The exemption
  itself is not forfeited.

Nonetheless v0 treats it as **blocking** (`LANDLORD_PAN_REQUIRED_OVER_1L`), as a matter of **policy,
not law**, so that the human decides consciously. The flag detail must distinguish the two routes,
because they have different consequences:

```json
{ "code": "LANDLORD_PAN_REQUIRED_OVER_1L", "severity": "blocking",
  "detail": {
    "basis": "policy, not statute: no provision denies 10(13A) for want of the landlord's PAN",
    "employer_route": "the employer will not grant the exemption in Form 16 without the landlord's PAN (or Form 60 where the landlord has none); the exemption must then be claimed directly in the return",
    "direct_itr_route": "claimable in the return; the claim will diverge from Form 16 and the AO may require proof that rent was actually paid",
    "rent_paid_in_fy": null } }
```

Stating the basis as policy inside the flag is deliberate: without it, a later reader finds no statute
behind a blocking flag and removes the block as unfounded.

### 4.6 HRA and house-property interest together, and the Form 16 cross-check

**There is no bar on claiming HRA and let-out or self-occupied interest in the same return.**
s.10(13A) requires only that rent was actually paid for accommodation occupied by the assessee and
not owned by them. A taxpayer may appear as the landlord in `house-property-parser.md`'s output and
as the tenant here, in the same return, and neither object constrains the other.

The one genuine tension is **factual, not statutory**: claiming a property as self-occupied under
s.23(2) while claiming HRA for rented accommodation **in the same city** is a fact pattern an
assessing officer will test. It is not prohibited, and it has ordinary explanations. Raise
`SOP_AND_HRA_SAME_CITY` (warn) when the sibling spec reports a self-occupied property whose city
equals `premises_city`, and change nothing.

**Cross-check against the employer's granted exemption**, `form16.consolidated.section10_exemptions.hra_10_13A`:

| Condition | Code | Severity | Consequence |
|---|---|---|---|
| Employer granted 0 or null, computed feed > 0 | `HRA_NOT_GRANTED_BY_EMPLOYER` | info | Claim in the return; expect a refund; Schedule S restated |
| Employer granted **more** than the computed feed | `HRA_EMPLOYER_EXCEEDS_COMPUTED` | warn | The return must **reduce** it; tax **increases**. Commonly caused by the employer annualising a mid-year tenancy, or accepting the employee's declaration unchecked |
| Agreement within `tol` | `HRA_MATCHES_FORM16` | info | Nothing to do |

The second row is the one that matters. It is the only output in this spec that increases the
taxpayer's liability, which is precisely why it must be surfaced explicitly rather than left to be
noticed.

---

## 5. Flag taxonomy

**Blocking** flags populate `output.blocking[]`. A non-empty `blocking` array means **do not file
without human resolution**, and every dependent figure is `null`. All others populate `output.flags[]`
and are advisory. Severity `info` never blocks.

A blocking flag appears **twice**: its code as a bare string in `blocking[]`, so membership tests stay
trivial, and its full object with `"severity": "blocking"` in `flags[]`, so the detail is never lost.
The two must not drift apart.

| Flag | Severity | Meaning |
|---|---|---|
| `NO_AGREEMENT_INPUT` | **blocking** | No agreement supplied (0.1) |
| `NO_FACTS_INPUT` | **blocking** | No facts file; neither object can be built from the agreement alone (0.1) |
| `NO_FORM16_FEED` | **blocking (HRA feed only)** | Withholding object still emitted (0.1) |
| `AMOUNT_UNCORROBORATED` | **blocking** / warn | Blocking for computation-driving amounts, warn otherwise (0.3) |
| `OCR_AMOUNT_DIVERGENCE` | **blocking** | Restatements of one figure disagree; an OCR misread (0.3, 3.5) |
| `FACT_MISSING_<NAME>` | **blocking** | Required fact absent; dependents `null`, never `0` (2.4) |
| `FACT_MISSING_LANDLORD_RESIDENTIAL_STATUS` | **blocking** | The fork itself; `tds_required` is `null`, not `false` (2.1) |
| `FACT_MISSING_LANDLORD_SHARES` | **blocking** | Multiple licensors with no shares; never defaulted to equal (1.2c) |
| `LANDLORD_SHARES_DO_NOT_SUM` | **blocking** | `landlord_shares[].share` does not sum to 1 |
| `SURCHARGE_BAND_UNKNOWN` | **blocking** | The sum paid to the payee is itself not determinable, so the band is not; no `tds_amount` emitted. Never raised merely because the landlord's total income is unknown (3.3) |
| `CONTRACT_RATE_BELOW_STATUTE` | **blocking** | Following the contract creates s.201 exposure (3.5) |
| `PREMISES_CITY_CONFLICT` | **blocking** | Extracted premises city and facts disagree; 50% vs 40% swing (4.4) |
| `DA_TERMS_UNKNOWN` | **blocking** | DA retirement-benefit status unknown; bounds emitted, figure `null` (4.2) |
| `LANDLORD_PAN_REQUIRED_OVER_1L` | **blocking** | Rent paid above Rs 1,00,000 with no landlord PAN. Policy, not statute (4.5) |
| `FACT_ASSERTED_UNVERIFIED` | warn | High-impact fact carries asserted provenance (2.2, 2.3) |
| `PROVENANCE_ABSENT` | warn | Fact supplied with no provenance; treated as asserted |
| `PROVENANCE_UNKNOWN` | warn | Unrecognised provenance value; treated as asserted |
| `LANDLORD_NR_ASSERTED_IN_AGREEMENT` | warn | The agreement asserts non-residence; corroboration only, never the fact (2.1) |
| `AMOUNT_WORDS_DIGITS_DIVERGE` | warn | Words and digits disagree in magnitude; trust neither (0.3) |
| `CONSIDERATION_MAGNITUDE_DIVERGENCE` | warn | `X5` off by more than an order of magnitude (0.3) |
| `EXECUTION_DATE_UNRECOVERABLE` | warn | Handwritten; never back-filled from the e-Stamp date (1.3c) |
| `RENT_ESCALATION_IN_FY` | warn | Monthly fee is not constant across the FY (1.4) |
| `CONTRACT_SPLIT_ARITHMETIC_WRONG` | warn | Clause-4 split fails `X1`/`X2` while the fee is corroborated (3.5) |
| `CONTRACT_RATE_STALE` | warn | Contract states the pre-01-Oct-2024 5% rate (3.5) |
| `CONTRACT_RATE_WRONG_SECTION` | warn | Named section or form inconsistent with the fork (3.5) |
| `CONTRACT_RATE_ABOVE_STATUTE` | warn | Over-deduction; must still be deposited (3.5) |
| `NET_OF_TAX_GROSS_UP` | warn | s.195A gross-up arises; `null` while the rate is unknown (3.5) |
| `S206AA_RESIDENT_20PCT` | warn | Resident landlord PAN absent; 20% capped at the last month's rent (3.4) |
| `SEGMENT_MID_MONTH_CHANGE` | warn | A factor changed mid-month; the month is attributed whole (4.3) |
| `HRA_EMPLOYER_EXCEEDS_COMPUTED` | warn | Employer over-exempted; the return reduces it and tax rises (4.6) |
| `SOP_AND_HRA_SAME_CITY` | warn | Self-occupied property and rented accommodation in one city; factual, not statutory (4.6) |
| `NO_TEXT_LAYER` | info | Scanned document; OCR path taken, which is normal here (0.2) |
| `MULTIPLE_LICENSORS` | info | Per-payee threshold and one Form 26QC per payee (1.2c) |
| `DESCRIPTION_NOT_USE_EVIDENCE` | info | The stamp Article is not evidence of the property's use (1.2a) |
| `CONSIDERATION_NOT_RENT` | info | The stamp base is not the rent (1.2b) |
| `RECITAL_ADDRESS_NOT_PREMISES` | info | The recital address is where the licensee lived before (1.3b) |
| `STATUS_DETERMINED_YEAR_END` | info | s.6 status is a whole-year attribute; the position is provisional (2.1) |
| `S206AA_INOPERATIVE_NR` | info | 206AA applies and never changes the rate (3.4) |
| `SURCHARGE_BAND_FROM_PAYMENTS` | info | s.195 surcharge band selected from the sum paid to this payee, carrying the base and the band (3.3) |
| `ANNUALISATION_REJECTED` | info | Occupancy shorter than the FY; period-wise path taken (4.3) |
| `HRA_DISALLOWED_115BAC` | info | New regime; exemption is 0, and the old-regime figure shows the cost (4.1) |
| `REGIME_DIVERGENCE_EMPLOYER_VS_RETURN` | info | Employer deducted under one regime; the return may choose the other (4.1) |
| `HRA_NOT_GRANTED_BY_EMPLOYER` | info | Claim in the return; Schedule S restated (4.6) |
| `HRA_MATCHES_FORM16` | info | Employer's exemption agrees within `tol` (4.6) |
| `PINNED_INTERPRETATION` | info | An unsettled position was taken and recorded in `interpretations[]` (3.2) |

---

## 6. Output JSON schema (jq-runnable)

```json
{
  "meta": {
    "fy": "2025-26",
    "ay": "2026-27",
    "form_recommendation": "ITR-2",
    "generated_from": "leave-and-license-agreement + facts.yaml + form16-parser-output",
    "tolerance": 1.0
  },
  "blocking": [],
  "flags": [
    { "code": "CONTRACT_RATE_STALE", "severity": "warn",
      "detail": { "contract_rate_pct": 5, "statutory_rate_pct": 2 } }
  ],
  "interpretations": [
    { "code": "PINNED_INTERPRETATION", "topic": "194ib_part_month_threshold",
      "position": "<string>", "basis": "<string>", "confidence": "unsettled",
      "action": "human confirmation required before filing" }
  ],
  "assumptions": [
    { "fact": "landlord_residential_status", "value": "resident",
      "provenance": "landlord_declaration", "evidence_backed": false,
      "source_ref": "<doc-id>", "consumed_by": ["3.1", "3.2"] }
  ],
  "document": {
    "ocr_path_used": true,
    "text_chars_per_page": [0, 0],
    "estamp": {
      "certificate_no": "<opaque>",
      "issued_date": "<yyyy-mm-dd>",
      "consideration_price": null,
      "consideration_price_words": "<string>",
      "first_party": ["<NAME>"],
      "second_party": ["<NAME>"],
      "stamp_duty_amount": null
    },
    "agreement": {
      "premises_address": "<string>",
      "licensee_prior_address": "<string>",
      "term_months": null,
      "commencement_date": "<yyyy-mm-dd>",
      "license_fee_monthly": null,
      "deposit": null,
      "execution_date": null
    },
    "cross_checks": [
      { "id": "X3", "field": "license_fee_monthly",
        "restatements": ["summary_item_5", "clause_license_fee", "clause_miscellaneous"],
        "agree": true, "conclusion": "corroborated" }
    ]
  },
  "tenancy": {
    "fy_overlap_months": null,
    "occupancy_months_in_fy": null,
    "premises_city": "<string>",
    "metro_rule_2a": null,
    "rent_paid_in_fy": null
  },
  "landlord": {
    "residential_status": "resident|non_resident|null",
    "status_evidence_backed": false,
    "pan_present": false,
    "payees": [ { "ref": "<ref>", "share": null, "rent_share_in_fy": null } ]
  },
  "withholding": {
    "tds_required": null,
    "section": "194-IB|195|null",
    "threshold_applies": null,
    "threshold_amount_monthly": null,
    "rate_buildup": {
      "derived_from": "statute",
      "base_pct": null,
      "surcharge_base": null,
      "surcharge_pct": null,
      "cess_pct": null,
      "effective_pct": null,
      "rate_basis": "<string>",
      "candidates": []
    },
    "surcharge_unknown_floor": null,
    "s206AA": {
      "applied": false, "rate_pct": null, "inoperative": false,
      "cap_basis": null, "cap_amount": null, "capped": false, "reason": null
    },
    "deduction_event": { "when": "last_month_of_fy_or_tenancy|on_each_credit_or_payment|null",
                         "month": null },
    "tan_required": null,
    "statement": { "form": "26QC|27Q|null", "due": "<string>", "per_payee": null },
    "certificate": { "form": "16C|16A|null", "due": "<string>" },
    "lower_deduction_route": null,
    "per_payee": [
      { "ref": "<ref>", "aggregate_rent": null, "tds_amount": null,
        "grossed_up_amount": null }
    ]
  },
  "contract_reconciliation": {
    "contract_rate_pct": null,
    "contract_net_to_landlord": null,
    "contract_tds_amount": null,
    "contract_forms_named": [],
    "x1_split_sums": null,
    "x2_rate_consistent": null,
    "conclusion": "contract_defective|ocr_misread|consistent|null",
    "statutory_rate_pct": null,
    "divergence": "none|stale|wrong_section|below_statute|above_statute|null",
    "net_of_tax_contract": false
  },
  "exposure": {
    "as_of_date": "<yyyy-mm-dd>",
    "tds_deducted": null,
    "tds_deposited": null,
    "s201_default": null,
    "s201_proviso": { "route": "Form 26A", "verified_for_non_resident_payee": null },
    "s201_1A": { "rate_pct_applied": null, "basis": "failure_to_deduct|deducted_not_deposited|null",
                 "months": null, "amount": null },
    "s234E": { "days_late": null, "amount": null, "capped_at_statement_tds": null },
    "s271H": { "exposed": null, "relief_available": null,
               "relief_basis": "s.271H(3): statement within one year of the due date, with tax, fee and interest paid",
               "days_remaining_for_relief": null },
    "total": null
  },
  "hra_feed": {
    "computable": null,
    "segments": [
      { "from": "<yyyy-mm>", "to": "<yyyy-mm>", "months": null,
        "reason_for_boundary": "tenancy_start|job_change|rent_change|hra_change|city_change|tenancy_end",
        "hra_received": null,
        "salary_rule_2a": { "basic": null, "da_retirement": null, "commission_turnover": null,
                            "total": null },
        "rent_paid": null,
        "metro": null,
        "limb_1_hra_received": null,
        "limb_2_rent_less_10pct": null,
        "limb_3_metro_pct": null,
        "exempt_segment": null }
    ],
    "exempt_if_old_regime": null,
    "exempt_if_new_regime": 0,
    "exempt_bounds": null,
    "landlord_pan_required": null,
    "form16_crosscheck": {
      "employer_granted_hra_10_13A": null,
      "computed": null,
      "status": "MATCHED|NOT_GRANTED|EMPLOYER_EXCEEDS|UNCOMPUTED"
    }
  }
}
```

### 6.1 Example jq checks

```bash
# (1) The fork is residential status, not quantum: a non-resident landlord has NO threshold
jq -e 'if .landlord.residential_status == "non_resident"
       then .withholding.section == "195"
            and .withholding.threshold_applies == false
            and .withholding.threshold_amount_monthly == null
       else true end' out.json

# (2) Status absent blocks, and tds_required is null, never false
jq -e 'if ([.blocking[] | select(. == "FACT_MISSING_LANDLORD_RESIDENTIAL_STATUS")] | length) > 0
       then .withholding.tds_required == null and .withholding.section == null
       else true end' out.json

# (3) 31.2% is never emitted as the answer: an unknown surcharge band yields no amount
jq -e 'if ([.blocking[] | select(. == "SURCHARGE_BAND_UNKNOWN")] | length) > 0
       then .withholding.rate_buildup.effective_pct == null
            and ([.withholding.per_payee[] | .tds_amount == null] | all)
            and .withholding.surcharge_unknown_floor.is_computed_answer == false
       else true end' out.json

# (4) s.206AA never changes the rate on the s.195 branch
jq -e 'if .withholding.section == "195"
       then (.withholding.s206AA.applied | not) or
            (.withholding.s206AA.inoperative == true
             and .withholding.s206AA.rate_pct == null)
       else true end' out.json

# (5) Resident 206AA is capped at the LAST MONTH'S rent, not the aggregate
jq -e '. as $r
       | if .withholding.section == "194-IB" and .withholding.s206AA.applied
         then .withholding.s206AA.rate_pct == 20
              and .withholding.s206AA.cap_basis == "last_month_rent"
              and ([$r.withholding.per_payee[] | select(.tds_amount != null)
                    | .tds_amount <= $r.withholding.s206AA.cap_amount] | all)
         else true end' out.json

# (6) The contract is compared, never consumed: the emitted rate is the statutory one
jq -e '.withholding.rate_buildup.derived_from == "statute"
       and (if .contract_reconciliation.statutory_rate_pct != null
                and .withholding.rate_buildup.effective_pct != null
            then .withholding.rate_buildup.effective_pct
                 == .contract_reconciliation.statutory_rate_pct
            else true end)' out.json

# (7) A failed split is classified as contract-defective or OCR-misread, never merged
jq -e 'if .contract_reconciliation.x1_split_sums == false
       then (.contract_reconciliation.conclusion == "contract_defective"
             or .contract_reconciliation.conclusion == "ocr_misread")
       else true end' out.json

# (8) A blocking flag nulls what it FEEDS. The two sides are tested against two explicit
# code lists, never one blanket "all null" and never a startswith("FACT_MISSING_") sweep:
# the fork flag is a FACT_MISSING_ code that the HRA feed does not depend on (2.4).
jq -e '["FACT_MISSING_SALARY_COMPONENTS", "FACT_MISSING_HRA_RECEIVED",
        "FACT_MISSING_RENT_PAID_BY_MONTH", "FACT_MISSING_OCCUPANCY_MONTHS",
        "FACT_MISSING_PREMISES_CITY", "NO_FORM16_FEED", "DA_TERMS_UNKNOWN",
        "PREMISES_CITY_CONFLICT", "LANDLORD_PAN_REQUIRED_OVER_1L"] as $hra
       | ["FACT_MISSING_LANDLORD_RESIDENTIAL_STATUS", "FACT_MISSING_LANDLORD_SHARES",
          "FACT_MISSING_RENT_PAID_BY_MONTH", "LANDLORD_SHARES_DO_NOT_SUM",
          "SURCHARGE_BAND_UNKNOWN"] as $wh
       | .blocking as $b
       | (if ($b | any(. as $c | $hra | index($c) != null))
          then .hra_feed.exempt_if_old_regime == null else true end)
         and
         (if ($b | any(. as $c | $wh | index($c) != null))
          then [.withholding.per_payee[] | .tds_amount == null] | all else true end)' out.json

# (9) Exposure carries an as-of date whenever any exposure figure is populated
jq -e 'if (.exposure.total != null or .exposure.s201_1A.amount != null)
       then (.exposure.as_of_date != null) else true end' out.json

# (10) s.201(1A) selects 1% for failure-to-deduct and 1.5% for deducted-not-deposited
jq -e 'if .exposure.s201_1A.basis == "failure_to_deduct"
       then .exposure.s201_1A.rate_pct_applied == 1
       elif .exposure.s201_1A.basis == "deducted_not_deposited"
       then .exposure.s201_1A.rate_pct_applied == 1.5
       else true end' out.json

# (11) The s.271H one-year relief is always modelled, never dropped
jq -e 'if .exposure.s271H.exposed == true
       then (.exposure.s271H | has("relief_available")) and .exposure.s271H.relief_basis != null
       else true end' out.json

# (12) HRA is period-wise: the total is the SUM of per-segment leasts,
# never the least of three annual totals
jq -e 'if .hra_feed.exempt_if_old_regime != null
       then .hra_feed.exempt_if_old_regime
            == (([.hra_feed.segments[].exempt_segment] | add) // 0)
       else true end' out.json

# (13) Each segment took the least of the three limbs, then floored at zero.
# The zero belongs OUTSIDE the min: including it in the list makes every segment zero.
jq -e '[.hra_feed.segments[] | select(.exempt_segment != null)
        | .exempt_segment == ([.limb_1_hra_received, .limb_2_rent_less_10pct,
                               .limb_3_metro_pct] | min | if . < 0 then 0 else . end)]
       | all' out.json

# (14) A month with no rent contributes nothing
jq -e '[.hra_feed.segments[] | select(.rent_paid == 0) | .exempt_segment == 0] | all' out.json

# (15) Rule 2A salary is basic + DA + commission, never gross
jq -e '[.hra_feed.segments[] | select(.salary_rule_2a.total != null)
        | .salary_rule_2a.total == ((.salary_rule_2a.basic // 0)
                                    + (.salary_rule_2a.da_retirement // 0)
                                    + (.salary_rule_2a.commission_turnover // 0))] | all' out.json

# (16) Metro is Rule 2A's four cities only. Bengaluru is not one of them. Both the statutory
# names (4.4) and the modern ones count, so a premises_city of "Bombay" is not read as non-metro.
jq -e '(.tenancy.premises_city // null) as $c
       | if $c == null or .tenancy.metro_rule_2a == null then true
         else .tenancy.metro_rule_2a
              == (["Mumbai","Bombay","Kolkata","Calcutta","Delhi","Chennai","Madras"]
                  | index($c) != null) end' out.json

# (17) The new regime figure is a computed zero, not an unknown
jq -e '.hra_feed.exempt_if_new_regime == 0' out.json

# (18) An unknown DA basis yields bounds and no single figure
jq -e 'if ([.blocking[] | select(. == "DA_TERMS_UNKNOWN")] | length) > 0
       then .hra_feed.exempt_if_old_regime == null
            and .hra_feed.exempt_bounds != null
       else true end' out.json

# (19) Every consumed fact is echoed with its provenance
jq -e '.assumptions | all(has("fact") and has("provenance") and has("evidence_backed"))' out.json

# (20) An unsettled position is never silently resolved
jq -e 'if ([.flags[] | select(.code == "PINNED_INTERPRETATION")] | length) > 0
       then [.interpretations[] | .confidence == "unsettled"] | any
       else true end' out.json
```

---

## 7. Deliberately deferred (not in v0)

Named here so a later iteration adds behaviour without renegotiating shape.

| Deferred | Section it will land in | Why not v0 |
|---|---|---|
| A `salary_components` extension to `form16-parser` output (basic, DA-in-retirement-benefits, commission on turnover, HRA received) | 4.2 | The gap is in the sibling spec's schema, not here. v0 sources these from facts and names the extension so the change is a schema addition, not a re-parse |
| Parsing bank statements to derive `rent_paid_by_month` | 0.1, 2.3 | A separate document class with its own layout reference. v0 takes the fact with `bank_statement` provenance |
| Mid-term rent escalation modelled as a function of month | 1.4 | Flagged in v0; modelling it needs the escalation clause's own grammar, which varies more than the rest of the document |
| s.194-I where the tenant is an individual or HUF liable to audit, and the 10% rate | 3.2 | A different payer class. Conflating it with 194-IB is a named flag in v0, which is the useful half |
| Whether s.197 reaches s.194-IB at all | 3.2, 3.3 | s.197(1) enumerates the sections it covers and s.194-IB does not appear in the list as this spec reads it. Verify against the current text before relying on it either way; v0 emits the s.195 routes only |
| Whether the first proviso to s.201(1) reaches a non-resident payee | 3.6 | Amended over time; v0 emits `verified_for_non_resident_payee: null` rather than netting it off |
| Applying s.195(2) or s.197 certificate rates | 3.3 | The fact is consumed and the route named; applying a certificate rate needs the certificate's own validity window and cap |
| Rent paid to more than one landlord across separate tenancies in one FY | 4.3 | Each is its own agreement; aggregation across tenancies belongs to the return-level step, not the parser |
| Reconciling `tds_actually_deposited` against 26AS / AIS rows | 3.6 | `ais-tis-parser.md` owns those rows; the join key and the tie-out belong there |
| The s.10(13A) proviso denying exemption where the assessee owns and occupies the accommodation | 4.6 | v0's fact set does not carry occupation-of-own-property; the same-city warn is the useful half |
| OCR engine selection, and per-field confidence calibration | 0.2 | The spec fixes the corroboration gate, which is engine-independent; the engine is an implementation choice |
| Fixtures | n/a | No fixtures in v0, by instruction |

---

## Notes / provenance

- Layout facts are taken from `references/rent-agreement-layout.md`, a structural description
  authored from one real Karnataka agreement. Format varies by state, stamp vendor and drafter, so
  every rule here keys on labels and clause headings and treats clause numbering as
  observed-not-guaranteed.
- Statutory rules are pinned to **AY 2026-27 / FY 2025-26**. The 2% s.194-IB rate in particular is a
  consequence of the 01-Oct-2024 boundary and does not carry backwards. Re-verify against the Income
  Tax Department's current-year instructions before filing.
- `regime-comparison.md` owns the **narrative** on old-versus-new and states the HRA least-of at a
  headline level. This spec owns the **computation** and refines that headline with the period-wise
  rule in 4.3, the Rule 2A salary definition in 4.2 and the metro list in 4.4. Where the two read
  differently, the sections here govern the computation; the narrative is not restated.
- `house-property-parser.md` is the landlord-side sibling. The two share one `facts.yaml`, one
  provenance model (2.2), and one null-not-zero discipline (2.4). Neither constrains the other's
  output: the same taxpayer may be landlord there and tenant here in the same return (4.6).
- `form16-parser.md`'s published output is **consumed, never re-derived**. Where its schema cannot
  supply a Rule 2A input, this spec sources the fact and records the gap (4.2, 7) rather than
  re-parsing a Form 16.
- The section 6.1 checks are runnable as written. They were exercised against constructed outputs
  covering the resident branch, the non-resident branch and the s.206AA branch, and against mutated
  copies of each, to confirm that every check fails when the rule it names is broken. Check 13 in
  particular is stated with the zero outside the `min`: inside it, the check passes trivially on
  every input by asserting that every segment exempts nothing.
- This parser computes and reconciles; a human enters figures and files. Not tax advice; CA sign-off
  is advised, and a non-resident landlord makes it close to mandatory.
