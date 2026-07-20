# House-Property Parser Spec (v0, landlord side)

Turns a **bank housing-loan interest certificate** plus a **facts file** into an **ITR-2 Schedule HP**
object **per co-owner**, for **FY 2025-26 / AY 2026-27**.

This is the **landlord side** only: ownership, annual value, s.24 deductions, s.26 apportionment and
the 80C principal hook. The tenant side (s.194-IB / s.195 withholding and HRA u/s 10(13A)) is a
separate spec and is named in section 6.

The certificate is a **narrow** document. It supplies interest and principal and nothing else. Every
fact that decides *who may deduct* and *how much* comes from the facts file, and the central design
problem of this spec is refusing to guess when the facts file is silent or unevidenced.

This spec encodes **statutory rules only** and carries **no real figures**. Amounts in examples are
placeholder tokens (`<amt>`), never real values.

Pipeline order is **mandatory**:

```
0. Input contract (certificate + facts.yaml with provenance)
1. Certificate extraction
2. Missing-fact resolution        ->  may block before any arithmetic
3. Annual-value and deduction chain (GAV -> NAV -> 24(a) -> 24(b))
4. Flags
5. Output JSON (per co-owner)
```

Step 2 runs to completion **before** step 3 begins. A blocking fact gap must not be discovered
halfway through an arithmetic chain that has already emitted zeroes.

---

## 0. Input contract

### 0.1 Declared inputs

| Input | Required | Role |
|---|---|---|
| Bank housing-loan interest certificate (`pdftotext -layout` output) | yes | Interest, principal, charges, borrower list |
| `facts.yaml` | yes | Ownership, use, rent, municipal taxes, dates, regime |
| Second and subsequent certificates (multiple loans on one property) | no | Out of v0 scope (section 6) |
| Prior-year ITR Schedule CFL / HP | no | Brought-forward HP loss; hook only in v0 |

Both required inputs absent-or-unreadable is a hard stop:

- No certificate supplied -> `NO_CERTIFICATE_INPUT` (**blocking**).
- No facts file supplied -> `NO_FACTS_INPUT` (**blocking**). The certificate alone can never produce
  a Schedule HP object. Do not emit a partial one.

### 0.2 Certificate preconditions

Per `hp-cert-layout.md`:

- Net-banking certificates are commonly password protected. The parser consumes an **already
  unlocked** file and must **not** attempt decryption. A file that still refuses to render text
  raises `CERT_ENCRYPTED` (**blocking**).
- These are normally generated PDFs with a real text layer. If `pdftotext -layout` returns empty or
  near-empty output the file is a **scan**, and v0 stops with `CERT_NO_TEXT_LAYER` (**blocking**).
  The OCR path is deferred (section 6).
- Format varies by bank. Key on **labels**, never on line or column position. Field order is
  observed-not-guaranteed.

### 0.3 The facts file and its provenance model

`facts.yaml` supplies every fact the certificate cannot. Each fact is an object, never a bare scalar:

```yaml
property_use:
  value: let_out
  provenance: agreement          # see the enum below
  source_ref: "<doc-id>#<clause>"  # free-text pointer for the human, never parsed
```

**Provenance is not a flat enum of present/absent.** An adversarial review of an earlier draft found
that a flat enum catches an **absent** fact but never a **wrong** one: an operator who confidently
supplies a wrong ownership share passes every guard, and the resulting return is wrong with full
internal consistency. So provenance is split into two classes:

| Class | Values | Meaning |
|---|---|---|
| **evidence-backed** | `sale_deed`, `municipal_receipt`, `agreement`, `form16`, `lender_interest_certificate`, `loan_sanction_letter`, `completion_certificate`, `lender_statement`, `valuer_report`, `rent_control_order`, `prior_year_itr`, `bank_statement`, `rent_receipt`, `salary_slip`, `form_26as`, `tax_residency_certificate`, `passport_stay_record` | A document exists and the operator read it |
| **asserted** | `landlord_declaration` (unaccompanied), `operator_unverified` | Someone said so |

**This enum is shared, and it is the union of both sides' values.** One `facts.yaml` feeds both this
landlord-side spec and the tenant-side `rent-tds-hra-parser.md`, so the two must recognise exactly the
same set. The first eleven evidence-backed values are the landlord-side document classes this spec
consumes; the remaining six (`bank_statement`, `rent_receipt`, `salary_slip`, `form_26as`,
`tax_residency_certificate`, `passport_stay_record`) are the tenant-side spec's, and
`landlord_declaration` is its asserted-class value. They are listed here so a tenant-side provenance on
a shared facts file is **recognised, not flagged**, under this spec. The union is defined once here and
cross-referenced: `rent-tds-hra-parser.md` section 2.2 lists only its own additions and recognises the
rest by pointing back to this table, so refining the landlord-side set here keeps both specs in step
without a second edit; **adding a genuinely new value still requires updating both specs in the same
change**.

**Provenance names a document class precisely; there is no generic `certificate` value.** An earlier
draft carried one flat `certificate` provenance, and fixtures used it to source facts that a bank
housing-loan interest certificate cannot carry. It is split into the precise landlord classes above,
each fact taking the document that can actually establish it:

| Fact | Document class that supports it |
|---|---|
| `interest_debited`, `repayment_principal`, `repayment_interest`, `repayment_charges`, `account_no`, `limit_sanctioned`, `present_rate_of_interest`, borrower names | `lender_interest_certificate` |
| `borrow_date`, `loan_purpose` | `loan_sanction_letter` |
| `completion_date` | `completion_certificate` |
| `pre_construction_interest_total` | `lender_statement` (the loan-account statement) |
| `fair_rent` | `valuer_report` |
| `standard_rent` | `rent_control_order` |
| `municipal_value`, `municipal_taxes_paid_by_owner` | `municipal_receipt` |
| `ownership_shares`, `shares_definite_and_ascertainable`, `deemed_owner_s27` | `sale_deed` |
| `brought_forward_hp_loss` | `prior_year_itr` (the previous year's ITR Schedule CFL) |

**The `lender_interest_certificate` is a narrow document and is NOT valid support for**
`completion_date`, `loan_purpose`, `borrow_date`, ownership shares, `municipal_taxes_paid_by_owner`, or
`pre_construction_interest_total`. Per `hp-cert-layout.md` section 7 every one of those is
structurally absent from the bank certificate, so citing `lender_interest_certificate` as the source
of any of them is a mis-cited source even where the value is right: the s.24(b) 30k/2L ladder in
section 3.4 turns on `completion_date`, `borrow_date` and `loan_purpose`, and none of the three is on
the certificate that supplies the interest figure the ladder caps. Fixtures must cite the sanction
letter, completion certificate, valuer report, rent-control order, lender statement or municipal
receipt for these facts, never the interest certificate.

Rules:

- `provenance` is **mandatory** on every fact. A fact supplied without one is treated as
  `operator_unverified`, and additionally raises `PROVENANCE_ABSENT` (warn).
- An unrecognised provenance value, that is one outside the shared enum above, is **not** promoted to
  evidence-backed. Treat as asserted and raise `PROVENANCE_UNKNOWN` (warn).
- **Each parser validates provenance only for the facts it consumes, and passes every unrelated fact
  through untouched and without warning.** The shared `facts.yaml` carries tenant-side facts this spec
  never reads; they are neither validated, nor echoed, nor allowed to raise `PROVENANCE_UNKNOWN`,
  `PROVENANCE_ABSENT` or `FACT_ASSERTED_UNVERIFIED` here. The provenance guards in this section and
  the `assumptions[]` echo below bind the facts consumed in section 0.4 only. This is the same
  discipline `rent-tds-hra-parser.md` section 2.2 states from the tenant side, so a facts file valid
  for one spec never raises a spurious provenance flag under the other.
- Every fact the parser consumes is echoed into `output.assumptions[]` with its value, its
  provenance and its evidence-backed boolean. The echo is unconditional: a fact used but not echoed
  is a defect.

**High-impact facts** are the ones where a wrong value silently changes the tax, as opposed to
producing an obviously absurd figure:

```
ownership_shares, property_use, is_borrower, municipal_taxes_paid_by_owner,
completion_date, borrow_date, loan_purpose, standard_rent, unrealised_rent, regime
```

A high-impact fact whose provenance is **asserted** raises `FACT_ASSERTED_UNVERIFIED` (warn) naming
that fact. This is a **warn floor, not a ceiling**: a deployment that wants ownership shares to be
blocking unless deed-backed tightens the severity, never loosens it.

### 0.4 Facts consumed

| Fact | Type | Notes |
|---|---|---|
| `property_use` | `self_occupied` \| `let_out` \| `deemed_let_out` | **Never defaulted.** Section 2. |
| `co_owners[]` | list of `{ref, share, is_owner, is_borrower}` | `share` is a fraction. **Never defaulted.** |
| `shares_definite_and_ascertainable` | boolean | Gates s.26. Section 2.4. |
| `deemed_owner_s27` | boolean + basis | Section 3.6. |
| `municipal_value` | amount | Limb of expected rent |
| `fair_rent` | amount | Limb of expected rent |
| `standard_rent` | amount \| `not_applicable` | Rent-control cap on expected rent |
| `actual_rent_received` | amount | Received **or receivable** for the let period |
| `vacancy_months` | number + `vacancy_causation_evidenced` boolean | s.23(1)(c). The boolean gates the relief. Section 3.2 |
| `unrealised_rent` | amount + Rule-4 evidence flags | Section 3.2 |
| `municipal_taxes_paid_by_owner` | amount | **Paid** in the year, by the **owner**. Section 3.3. |
| `completion_date` | date | Pre-construction and the 5-year rule |
| `borrow_date` | date | Cap ladder, and the 1999 rung |
| `loan_purpose` | `acquisition_construction` \| `repair_renovation` | Cap ladder |
| `pre_construction_interest_total` | amount | Aggregate to completion, not per year |
| `other_self_occupied_properties` | list of `{property_id, interest_debited_property_level, loan_purpose, borrow_date, completion_date, shares{}}` | The co-owner's other nil-AV property, for the aggregate ceiling. Optional. Section 3.4. |
| `regime` | `old` \| `new_115bac` | Section 3.8 |
| `principal_repaid_80c_eligible` | derived from certificate | Section 3.10 |
| `stamp_duty_and_registration` | amount | 80C(2), year of payment |
| `sold_within_5_years` | boolean | 80C clawback |

---

## 1. Certificate extraction

### 1.1 Furniture to strip first

Strip **before** field extraction, not after:

- The right-aligned signature block (`BRANCH MANAGER`, lender name).
- The footer boilerplate beginning `Housing Loan Interest Certificate can also be generated from our
  INB site`. It carries no data but **does** carry digit runs that a value regex reads as amounts.

### 1.2 Record schema

```
certificate = {
  certificate_date:          date,          # lone DD/MM/YYYY stamp, top right
  addressee_name:            string,        # first line of the addressee block
  lender_pan:                string|null,   # "Bank's PAN" value. Section 1.3.
  borrowers:                 [string],      # Name(s) block. Section 1.4.
  account_no:                string,        # ACCOUNT NO, carried as an opaque string
  limit_sanctioned:          number,        # sanctioned limit, NOT outstanding, NOT drawn
  present_rate_of_interest:  number,        # " p.a." stripped. Section 1.5.
  interest_debited:          number,        # INTEREST DEBITED DURING THE YEAR (accrual)
  repayment_as_on:           date,          # "As on DD/MM/YYYY"
  repaid_total_narrative:    number,        # the Rs figure in the narrative sentence
  period_from:               string,        # "<Month YYYY>", stated on the NEXT line
  period_to:                 string,
  repayment_principal:       number,
  repayment_interest:        number,        # interest PAID, not debited. Section 1.6.
  repayment_charges:         number,        # Section 1.7. Never folded into either.
  repayment_total:           number,
}
```

Amounts render with two decimals, no thousands separators and no currency symbol. Dates parse as
`dd/mm/yyyy`.

### 1.3 `Bank's PAN` sits on the borrower's name line

The lender's PAN appears on the **same physical line** as the borrower's name in the addressee
block. A parser splitting that line on whitespace merges the two. Extract it by its label and store
it as `lender_pan`. It is **never** the taxpayer's PAN, and it must never reach any field named for
the assessee. If a PAN-shaped token is found on the name line without the `Bank's PAN` label,
raise `LENDER_PAN_UNLABELLED` (warn) and still refuse to treat it as the borrower's.

### 1.4 The borrower list is not an ownership list

`Name(s):` labels the first name only; subsequent names are **indented continuation lines** with no
label and no delimiter but the newline. A parser reading only the labelled line captures one
borrower and silently drops the rest. Read continuation lines until the indentation block ends.

Then the load-bearing rule:

> **The list is of BORROWERS. It is not a list of owners, and it carries no shares.**

The certificate has no deed reference, no ownership percentages, and no statement of who occupies or
lets the property. **Nothing in this document can establish who is entitled to deduct under
s.24(b).** Any inference from `certificate.borrowers` to ownership, to shares, or to entitlement is
a **defect**, not a heuristic. Specifically:

- Do **not** seed `co_owners[]` from `borrowers[]`.
- Do **not** treat "two names on the certificate" as evidence of a 50:50 split. See section 2.3.
- The only lawful use of `borrowers[]` is as a **cross-check** against `facts.co_owners[].is_borrower`
  (section 3.6), and as the source of `BORROWER_LIST_NOT_OWNERSHIP` (info) whenever it holds more
  than one name.

The `borrower(s)` plural in the certifying sentence is the only structural signal that the list may
hold more than one name. It is a parsing hint, nothing more.

### 1.5 The rate cannot reconstruct interest

`PRESENT RATE OF INTEREST` carries a trailing ` p.a.` that must be stripped. It is the rate **as at
certificate date**, not a weighted average for the year. Floating-rate loans reprice mid-year and
the balance amortises monthly, so `limit_sanctioned * rate` is not the year's interest and must not
be used as a fallback, a sanity check, or a fill for a missing `interest_debited`.

### 1.6 Debited versus paid, and which one s.24(b) uses

Two interest figures exist and they measure different things:

- `interest_debited` (section 4 of the certificate) is the **accrual** for the year.
- `repayment_interest` (the breakup) is what was **paid**.

They need not agree, and when they differ neither is wrong.

**Pinned position: s.24(b) is claimed on interest _payable_ (accrued) for the year, so this spec
uses `interest_debited` as `interest_24b_gross`.** `repayment_interest` is carried, never silently
substituted. Divergence beyond `tol` raises `INTEREST_ACCRUAL_PAID_DIVERGENCE` (warn) recording both
figures and the delta as `debited - paid`.

Stating which figure is used is not optional. A spec that leaves it implicit produces two
implementations that disagree by the amount of one month's EMI.

### 1.7 The Charges line is carried separately

```
Repayment towards Principal                               <amt>
Repayment towards Interest                                <amt>
Repayment towards Charges                                 <amt>
Total Repayment                                           <amt>
```

**Invariant:** `repayment_total == principal + interest + charges` within `tol`. A mismatch means a
**mis-parse**, not a bank error, so it is `CERT_BREAKUP_MISMATCH` (**blocking**).

`Repayment towards Charges` is **neither interest nor principal**. It may hold processing fees,
prepayment charges, insurance premia or legal fees, and the certificate does not say which.

- Folding charges into interest **overstates** the s.24(b) deduction.
- Folding charges into principal **overstates** 80C.

So `repayment_charges` is carried in its own field, enters **neither** deduction, and raises
`CHARGES_UNALLOCATED` (warn) whenever it is non-zero. Its composition is a fact the human resolves;
v0 does not attempt to attribute it.

---

## 2. The missing-fact model

### 2.1 Required-but-absent is blocking, and dependents are null

For every required fact absent from `facts.yaml`:

1. Raise `FACT_MISSING_<NAME>` (**blocking**), where `<NAME>` is the upper-snake fact name, e.g.
   `FACT_MISSING_PROPERTY_USE`, `FACT_MISSING_OWNERSHIP_SHARES`, `FACT_MISSING_MUNICIPAL_TAXES_PAID`.
2. Set **every dependent output to `null`, never `0`**.

The null-not-zero rule is the whole point. `0` is a computed answer meaning "nothing was due"; a
consumer that sees `municipal_taxes_paid: 0` will subtract nothing and file. `null` means "we do not
know", and every arithmetic step propagates it: any line whose inputs include a `null` is itself
`null`, and it does **not** fall back to treating the unknown as zero. `nav`, `standard_deduction_24a`
and `income_from_house_property` are all `null` when `gav` is `null`.

A blocking flag means **do not file without human resolution**, and here it additionally means the
Schedule HP object is deliberately incomplete rather than confidently wrong.

### 2.2 Assumptions echo

Every consumed fact appears in `output.assumptions[]`:

```json
{ "fact": "property_use", "value": "let_out", "provenance": "agreement",
  "evidence_backed": true, "source_ref": "<doc-id>", "consumed_by": ["3.1", "3.3"] }
```

The echo exists so a reviewer can audit **what the answer rests on** without re-reading the facts
file, and so an asserted fact that drove a large deduction is visible at a glance.

### 2.3 Never default apportionment

Two prohibitions, both absolute:

- **Never default ownership shares to equal among borrowers.** Not equal among co-owners, not equal
  among borrowers, not proportional to who serviced the EMI, not proportional to the loan split. If
  `co_owners[].share` is absent, that is `FACT_MISSING_OWNERSHIP_SHARES` (**blocking**) and every
  per-co-owner figure is `null`. Equal shares are common, which is exactly why defaulting to them is
  dangerous: it is right often enough to stop anyone checking.
- **Never default `property_use` in either direction.** Self-occupied and let-out differ in GAV, in
  whether the 30% applies, in whether interest is capped, and in whether the loss can be set off.
  Absent use is `FACT_MISSING_PROPERTY_USE` (**blocking**).

Shares must also sum to 1 within `tol`. Otherwise `SHARES_DO_NOT_SUM` (**blocking**).

### 2.4 When s.26 fails

s.26 assesses co-owners **individually on their share** where the respective shares are **definite
and ascertainable**. Where they are not, s.26 does not apply and the property is assessed as an
**association of persons**.

- `shares_definite_and_ascertainable: false` -> `SHARES_NOT_ASCERTAINABLE` (**blocking**),
  `co_owners[].schedule_hp` all `null`, and `output.assessment_unit = "AOP"`. This is **not
  computable** by this spec: an AOP is a separate assessee with its own return. Do not approximate
  it by splitting anyway. Explicitly, `co_owners[].share`, `co_owners[].interest_24b.*`,
  `co_owners[].deduction_80c.*` and `co_owners[].setoff.*` are **also** `null`, as are the
  property-level `property.gav`, `property.municipal_taxes_paid` and `property.nav`. An
  operator-asserted share left populated in an AOP output is exactly the value a downstream
  consumer picks up, so it does not survive. `s71_3a_cap` and `clawback_risk` are constants, not
  computed figures, and keep their schema values.
- The fact being **absent** is `FACT_MISSING_SHARES_DEFINITE` (**blocking**). Absence is not consent.

**Where the rent lands changes nothing.** Rent credited entirely to one co-owner's bank account does
not shift the income; s.26 assesses each co-owner on their share regardless of the collection
account. If the facts file asserts a rent split that differs from the ownership shares, use the
**shares** and raise `RENT_SPLIT_NOT_SHARE_SPLIT` (warn).

---

## 3. The annual-value and deduction chain

### 3.1 The ordering invariant

The chain runs in exactly this order, and the order is load-bearing:

```
        expected rent  =  min( max(municipal_value, fair_rent), standard_rent )
(1)     GAV            =  per property_use, section 3.2
(2)     less           :  municipal taxes ACTUALLY PAID BY THE OWNER during the year
(3)     NAV            =  (1) - (2)
(4)     less           :  30% of NAV                        [s.24(a)]
(5)     less           :  interest on borrowed capital       [s.24(b)]
(6)     income / loss from house property
```

Three ways this goes wrong, all of which the invariant forbids:

- **The 30% is of NAV, never of GAV.** Taking 30% of GAV inflates the deduction by 30% of the
  municipal taxes. Assert `standard_deduction_24a == round(nav * 0.30)` whenever `nav` is non-null
  and positive.
- **Municipal taxes come out before the 30%, not after.** They are not a s.24 deduction; they are
  the GAV-to-NAV step.
- **Interest is last.** It is deducted from NAV-less-30%, and it is the only line that can drive the
  head negative.

`standard_deduction_24a` is `0` when `nav <= 0`, and `null` when `nav` is `null`.

### 3.2 GAV is not "rent received"

The single most common error on this head is reading `actual_rent_received` into GAV and stopping.
s.23(1) does not say that.

**Let out** (`property_use: let_out`):

```
expected_rent = min( max(municipal_value, fair_rent), standard_rent )   # standard_rent caps
gav           = max( expected_rent, actual_rent_received_less_unrealised )
```

`standard_rent` is a **ceiling** on expected rent under rent control, applied after the
municipal-value / fair-rent comparison. Where `standard_rent: not_applicable`, expected rent is
`max(municipal_value, fair_rent)` unchanged.

**s.23(1)(c) vacancy relief.** Where the property was let and was **vacant for part of the year**,
and **owing to that vacancy** the actual rent received is **less than** the expected rent, the
actual rent is the GAV, and `gav_basis` is `vacancy_23_1_c`. Emit `VACANCY_RELIEF_APPLIED` (info)
with the vacancy months and both figures.

The relief is conditional on the shortfall being **owing to the vacancy**, and that causal fact is
carried by `vacancy_causation_evidenced`. Where `vacancy_months > 0` but that flag is not true,
**do not apply the relief**: GAV stays on the ordinary s.23(1) basis
`max(expected_rent, actual_rent_received_less_unrealised)`, `gav_basis` records whichever limb won
on that footing, `VACANCY_RELIEF_APPLIED` is **not** emitted, and `VACANCY_CAUSATION_UNEVIDENCED`
(warn) is raised. Applying the relief on an unevidenced causal fact would default to the
taxpayer-favourable answer and understate GAV by the whole expected-minus-actual gap.

**Unrealised rent (Rule 4).** Unrealised rent is excluded from actual rent only where all four
Rule-4 conditions are satisfied: the tenancy is bona fide, the defaulting tenant has vacated or
steps have been taken to compel vacation, the tenant is not in occupation of any other property of
the assessee, and the assessee has taken reasonable steps to institute legal proceedings or has
satisfied the assessing officer that such proceedings would be useless. Where `unrealised_rent > 0`
and the Rule-4 evidence flags are not all true, **do not exclude it**, and raise
`UNREALISED_RENT_RULE4_UNEVIDENCED` (warn).

**The vacancy rule and Rule 4 are the same shape, and must stay symmetric.** Each is a statutory
relief that lowers taxable rent, and each is conditional on a fact the facts file may simply not
evidence. Both resolve an unevidenced condition the same way: **the relief is not applied**, the
figure stands on its unrelieved footing, and a warn records the open point for a human. Neither
treats absence of evidence as satisfaction of the condition, and neither blocks, because the
unrelieved figure is a filable answer that errs against the taxpayer rather than for them. If a
later change makes one of the two apply its relief by default, or makes one blocking while the
other warns, the two have diverged and the change is wrong.

**Deemed let out** (`property_use: deemed_let_out`):

```
gav = expected_rent      # expected rent ALONE. There is no actual rent to compare against.
```

**Self-occupied** (`property_use: self_occupied`): annual value is **nil** under s.23(2), so
`gav = 0`, `nav = 0`, `standard_deduction_24a = 0`, and the only deduction is s.24(b) interest
subject to the section 3.4 ladder. The head is therefore always a loss or nil.

Two self-occupied properties may be treated as nil-AV. That came from **Finance (No. 2) Act 2019**
(effective AY 2020-21). **Finance Act 2025 separately amended s.23(2)** to remove the occupation
conditions. These are two distinct amendments and must not be conflated into one; the two-property
allowance is not a 2025 change. Which properties get the nil-AV treatment when more than two exist
is a multi-property choice, deferred to section 6.

### 3.3 Municipal taxes: paid, by the owner, in the year

Deduct municipal taxes **actually paid** by the **owner** **during the previous year**. Not levied,
not accrued, not demanded, not paid by the tenant.

- Taxes **levied but unpaid** are not deductible. Where the facts file supplies a levied figure and
  no paid figure, deduct **nothing** and raise `MUNICIPAL_TAX_LEVIED_NOT_PAID` (warn). Do not fall
  back to the levied figure.
- Taxes paid **by the tenant** are not deductible by the owner. Where `municipal_taxes_paid_by_owner`
  is absent but a total tax figure exists, that is `FACT_MISSING_MUNICIPAL_TAXES_PAID`
  (**blocking**), not an invitation to use the total.
- Arrears of earlier years paid in this year **are** deductible in this year, because the test is
  payment, not the year of levy.

### 3.4 s.24(b) interest

For a **let-out** or **deemed let-out** property, interest is **uncapped**. Emit
`cap_applied: null` and `cap_rung: "none_letout"` so that no downstream consumer can mistake the
absence of a cap for an unfilled field.

For a **self-occupied** (nil-AV) property, the cap is a **ladder**, not a constant:

| Rung | Cap | Condition |
|---|---|---|
| 1 | Rs 30,000 | Loan borrowed **before 01-04-1999** |
| 2 | Rs 30,000 | Loan for **repair or renovation** (any date) |
| 3 | Rs 30,000 | Construction **not completed within 5 years** of the end of the FY in which the capital was borrowed |
| 4 | Rs 2,00,000 | Otherwise (acquisition or construction, post-01-04-1999, completed in time) |

Evaluate rungs 1 to 3 first; **any** of them lands the Rs 30,000 cap. Emit the rung that applied as
`cap_rung` and raise `CAP_LADDER_30K` (warn) with the triggering condition, since a taxpayer
expecting Rs 2,00,000 will otherwise read the output as an error. The flag is raised **once per
co-owner for each self-occupied property** on a 30,000 rung, and its `detail.cap` carries that
property's **own ceiling**, 30000, not whatever ceiling the aggregation below leaves it.

The 5-year test runs from the **end of the financial year in which the capital was borrowed**, not
from the borrowing date itself. Where `completion_date` is absent the rung cannot be decided:
`FACT_MISSING_COMPLETION_DATE` (**blocking**).

**The cap is AGGREGATE across both nil-AV self-occupied properties, and it is per co-owner.** It is
not per property and not per loan. Two self-occupied properties with separate loans share one
Rs 2,00,000 ceiling for that co-owner.

The ladder and the aggregate ceiling are **two different limbs of s.24** and must not be collapsed
into one. The first and second provisos fix each property's **own** ceiling from the rungs above;
the **fourth proviso** caps the **aggregate** of those deductions at **Rs 2,00,000 flat**. So a
Rs 30,000 rung limits only the property sitting on it and never drags the other property down to
Rs 30,000 as well. Taking the aggregate ceiling to be the lower of the two rungs understates the
deduction by up to Rs 1,70,000 per co-owner.

Per co-owner, over that co-owner's self-occupied properties:

```
own_ceiling(p)    = the rung from the table above, for property p
claim(p)          = min( gross_interest(p) + pre_construction_instalment(p), own_ceiling(p) )
aggregate_ceiling = 200000                          # fourth proviso, flat, per co-owner
```

The aggregate ceiling is then **allocated greedily in a pinned order**: the property this
certificate covers first, then `other_self_occupied_properties[]` in the order the facts file
supplies them. Each property takes `min(claim(p), remaining)` and reduces `remaining` by what it
took; `combined_allowed` is the sum. The total is `min(sum of claim(p), 200000)` whatever the order,
so the order is pinned only to make the per-property split reproducible across implementations. Each
property's allocated share is the `interest_borrowed_capital_24b` of its line in
`schedule_hp_properties[]` (3.9), so the aggregate ceiling is carried through to a per-property
schedule and no property after the first is dropped.

`cap_applied` for a property is `min(own_ceiling(p), remaining_before(p))`, so for every property
after the first it is an **intermediate remainder**, not a rung constant. Anything asserting that
`cap_applied` is always either Rs 30,000 or Rs 2,00,000 cannot express the fourth proviso.

Where the ladder puts the co-owner's self-occupied properties on **different rungs**, raise
`CAP_RUNG_CONFLICT` (warn) per co-owner. The flag records the divergence for human confirmation; it
does **not** lower the aggregate ceiling.

`other_self_occupied_properties` is **optional**. When it is absent the co-owner has one
self-occupied property and the aggregate ceiling simply never binds below `own_ceiling`. Absence
here is not a guess about ownership, only a statement that no second nil-AV property was declared,
so it is not blocking; the fact is echoed into `assumptions[]` either way.

For a let-out or deemed let-out property nothing is capped, so
`interest_24b.aggregate_across_self_occupied` is `null` alongside `cap_applied`.

### 3.5 Pre-construction interest

Interest for the period before completion is **not** deductible in the year it accrues. Instead:

1. Aggregate all interest from borrowing to the **end of the FY preceding the completion year**.
2. Deduct **one fifth** per year for **five years**, beginning with the **year of completion**.

The instalment is `pre_construction_interest_total / 5`, emitted as
`interest_24b.pre_construction_instalment` with the instalment index (1 to 5) so a later year can be
computed without recomputing the aggregate.

**The instalments sit INSIDE the Rs 2,00,000 self-occupied cap**, not on top of it. The cap applies
to current-year interest **plus** the instalment taken together. Emit
`PRECONSTRUCTION_INSIDE_CAP` (info) whenever an instalment is present on a self-occupied property,
because "2 lakh plus one fifth" is a widely repeated error.

For a let-out property the instalments are deductible in full alongside current-year interest, since
nothing is capped.

### 3.6 Owner AND borrower, and s.27

s.24(b) requires the claimant to be **both owner and borrower**. Neither alone suffices:

| Facts | Interest deduction |
|---|---|
| Owner and borrower | Their share of interest |
| **Co-borrower not on the deed** | **Nil.** Raise `INTEREST_CLAIMANT_NOT_OWNER` (warn). |
| **Co-owner who is not a borrower** | **Nil.** Raise `INTEREST_OWNER_NOT_BORROWER` (warn). |

Both cases compute cleanly to zero, so they are warns, not blocks. What they must never do is
compute to a positive figure.

Cross-check `facts.co_owners[].is_borrower` against `certificate.borrowers[]`. A co-owner marked
`is_borrower: true` who does not appear on the certificate raises `BORROWER_NOT_ON_CERTIFICATE`
(warn). The reverse (a certificate name absent from `co_owners[]`) raises
`CERT_NAME_NOT_IN_FACTS` (warn). Neither resolves the other: the certificate cannot correct the
facts file on ownership, and the facts file cannot correct the certificate on who borrowed.

**s.27 deemed ownership.** Where `deemed_owner_s27` is true (transfer to spouse or minor child
without adequate consideration, holder of an impartible estate, member of a co-operative society or
company allotted a building, a s.53A part-performance transferee, or a lease of at least 12 years),
the deemed owner is assessed on the property notwithstanding the deed. Raise `DEEMED_OWNER_S27`
(**blocking**): the facts file's ownership shares and the statutory assessee have diverged, and
resolving that divergence is a legal call, not a parse.

### 3.7 Apportionment under s.26

Compute the property-level chain once, then apportion:

```
per_co_owner.gav                    = property.gav * share
per_co_owner.municipal_taxes_paid   = property.municipal_taxes_paid * share
per_co_owner.nav                    = per_co_owner.gav - per_co_owner.municipal_taxes_paid
per_co_owner.standard_deduction_24a = per_co_owner.nav * 0.30
per_co_owner.interest_24b           = per co-owner, section 3.6 entitlement, then capped per 3.4
```

The first four lines are linear, so property-then-split and split-then-compute agree exactly; the
order is pinned only so two implementations produce the same intermediate fields. **Interest is
not part of that linearity**: it is per co-owner because entitlement (3.6) and the cap (3.4) are
both per co-owner. A property-level interest total split by share is wrong the moment one co-owner
is not a borrower.

### 3.8 Regime effects, and the per-regime output pair

`facts.regime` states which regime the taxpayer has **declared**. It does not narrow what this
parser computes. **Both arms are computed on every run**, because `regime-comparison.md` compares
two regimes and cannot do so against an output carrying one, and because several of the facts that
comparison needs are visible only here.

Shape of the pair:

- `meta.regime` carries the declared regime unchanged. It selects which arm is **primary**, and
  nothing else.
- The primary fields (`co_owners[].schedule_hp`, `.interest_24b.allowed`, `.setoff.*`,
  `.deduction_80c.eligible`) hold the **declared** regime's arm, so a consumer that ignores the pair
  still reads the taxpayer's own position rather than a blend of two.
- The other arm is emitted **alongside, never in place of**: `co_owners[].schedule_hp_by_regime.old`
  and `.schedule_hp_by_regime.new_115bac` are both present and both computed, together with the
  `_old_regime`-suffixed siblings named in 3.9 and section 5. `output.regimes` carries the
  head-level summary for each regime.
- Emitting the declared arm alone is **information-destroying** and a defect. A fact such as
  `brought_forward_hp_loss` that is consumed and then denied by the new regime cannot be
  reconstructed by any downstream consumer, and the old-regime arm becomes uncomputable.

**The pair is emitted under a declared old regime too.** The rule is symmetric, and it is worth
saying because the field naming is not: the siblings are `_old_regime`-suffixed, which reads as
though the pair only exists to rescue an old arm from a new-regime run. It does not. Under
`meta.regime: "old"` the primary fields already hold the old arm, the `_old_regime` siblings repeat
them (3.9), and the arm that would otherwise be lost is the **new** one, carried in
`schedule_hp_by_regime.new_115bac` and `regimes.new_115bac`. A comparison step must be able to cost
the regime the taxpayer did **not** declare, whichever one that is. So `schedule_hp_by_regime` has
both keys and `regimes` has both keys on **every** run, including one where the two arms hold
identical figures because nothing in 3.8 bites (a let-out property with income, say).

Two consequences that are otherwise left to the reader:

- **A blocking flag nulls both arms.** Where 2.1 makes the primary figures `null`, the keys
  `schedule_hp_by_regime.old`, `.new_115bac` and the `_old_regime` siblings are still **present**
  and their figures are `null`, per section 5. "Both computed" above means "neither arm is dropped
  because of the declared regime"; it never means an arm manufactures a figure that 2.1 refused.
  Presence is unconditional, a computed number is not.
- **`regimes.*.deduction_80c_eligible` states the regime's own rule**, `true` for old and `false`
  for new, and nothing about any particular co-owner. It is not an aggregate of
  `co_owners[].deduction_80c.eligible`: 3.10's owner-and-borrower gate applies **on top** of it and
  can make a co-owner ineligible under the old regime, which does not make 80C unavailable under
  that regime. Being a rule and not a figure, it stays `true`/`false` even where a blocking flag
  nulls the money figures around it.

Under **s.115BAC** (new regime):

- Self-occupied interest is **disallowed outright**. Not capped at Rs 30,000, not capped at
  Rs 2,00,000: disallowed. Emit `interest_24b.allowed = 0` with `cap_applied: null`, because a
  ceiling figure standing beside a nil deduction reads as "capped" when the statutory position is
  refusal. `cap_rung` and `own_ceiling` are still emitted, being the old arm's inputs, and
  `interest_24b.allowed_old_regime` carries what that rung would have allowed. Keep
  `interest_24b.gross` populated and raise `SOP_INTEREST_DISALLOWED_115BAC` (info). That flag is
  keyed to the **arm**, not to the declaration: it is raised whenever `allowed_old_regime` is
  non-zero for a self-occupied property and the new arm refuses it, so a taxpayer who declared the
  **old** regime also sees what switching would cost. This is the same rule
  `rent-tds-hra-parser.md` 4.1 applies to `HRA_DISALLOWED_115BAC`.
- A let-out loss **cannot be set off against other heads**: `loss_eligible_for_setoff = 0`. **Zero,
  not null.** The denial is a computed answer under 2.1's rule, not an unknown; leaving it unstated
  is how two implementations come to disagree.
- **Brought-forward** house-property losses are usable only under the **old** regime, so
  `brought_forward_hp_loss = 0` in the new arm while the facts-file figure survives in
  `setoff.brought_forward_hp_loss_old_regime`.
- 80C is `eligible: false` with `total_unclamped` still populated (3.10), for the same reason.

Whether a **current-year** let-out loss may be **carried forward** under the new regime is **not
cleanly settled**. This spec therefore pins an operational position and labels it as such rather
than asserting it as law:

```json
{ "code": "PINNED_INTERPRETATION",
  "topic": "115bac_letout_loss_carry_forward",
  "position": "carry forward permitted; set-off against other heads denied for the current year",
  "basis": "s.115BAC(2) denies set-off against other heads and denies brought-forward HP loss; it does not in terms extinguish the current-year loss. Contrary readings exist.",
  "confidence": "unsettled",
  "action": "human confirmation required before filing" }
```

It is emitted into `output.interpretations[]` **every time** a new-regime let-out loss arises, and
it never silently becomes a computed zero. "Arises" means **in either arm**, so a declared *old*
regime with a let-out loss emits it as well: the new arm is computed on that run too, its
`loss_carry_forward_s71b` rests on this unsettled position, and a comparison step reading
`regimes.new_115bac` would otherwise take that figure as settled. Conversely a let-out property
whose head figure is positive emits nothing, because no loss arises in either arm. Positions of this kind must be visible; a spec that
resolves an unsettled question by picking one and saying nothing is the failure mode this entry
exists to prevent.

Under the **old** regime the deduction and set-off rules run normally: the ladder of 3.4, the
s.71(3A) ceiling of 3.9, the brought-forward loss as supplied, and 80C `eligible: true` subject to
3.10. That arm is computed whether or not it is the declared one.

### 3.9 Set-off hooks

House-property loss is bounded downstream, not here:

- **s.71(3A)** caps set-off of HP loss against **other heads** at **Rs 2,00,000 per year**.
- **s.71B** carries the balance forward **8 assessment years**, settable against **house-property
  income only**.

v0 emits the hooks and does **not** apply them, because both need the other heads' figures, which
this parser does not own:

```
setoff = {
  hp_loss:                    number|null,   # HEAD total for this co-owner, all their properties
  s71_3a_cap:                 200000,
  loss_eligible_for_setoff:   number|null,   # declared arm: min(|hp_loss|, cap) old, 0 new (3.8)
  loss_carry_forward_s71b:    number|null,   # declared arm: balance, 8 AYs, HP income only
  brought_forward_hp_loss:    number|null,   # declared arm: last year's ITR; 0 under new (3.8)

  # the old arm, emitted on every run so the comparison in regime-comparison.md is computable
  loss_eligible_for_setoff_old_regime: number|null,   # min(|hp_loss|, 200000)
  loss_carry_forward_s71b_old_regime:  number|null,   # |hp_loss| less the line above
  brought_forward_hp_loss_old_regime:  number|null    # the facts-file figure, undenied
}
```

The `_old_regime` siblings are computed from the same `hp_loss`, so under a declared old regime they
simply repeat the primary fields. They are emitted either way: a consumer must not have to know
which regime was declared in order to know which field to read.

`hp_loss` is a **head** figure, not a property figure: s.71 operates on the head, so it is this
co-owner's income summed over **every** self-occupied property: the certificate property
(`schedule_hp.income_from_house_property`) **plus** the income of each property in
`other_self_occupied_properties` (nil annual value, so minus that property's allowed interest from
3.4).

`schedule_hp` itself stays property-level and carries **only** the certificate property, so it must
not be the only schedule line a filing step reads. Emit `schedule_hp_properties[]`, one entry per
self-occupied property in the pinned order of 3.4 (the certificate property first, then
`other_self_occupied_properties[]` as supplied), each carrying that property's `annual_value`,
`standard_deduction_24a`, the `interest_borrowed_capital_24b` it was **allocated** from the
aggregate ceiling, and its `income_from_house_property`. Building ITR-2 Schedule HP from
`schedule_hp` alone drops every property after the first and under-claims their interest; a
conforming consumer builds it from `schedule_hp_properties[]`. The per-property incomes reconcile to
the head: `sum(schedule_hp_properties[].income_from_house_property) == hp_loss` within `tol`. With no
other self-occupied property declared the array has one entry and coincides with `schedule_hp`.

Raise `HP_LOSS_EXCEEDS_71_3A_CAP` (info) when the loss exceeds the cap, so the carry-forward is
noticed at preparation time rather than next year.

### 3.10 80C principal

Principal repayment is a **Chapter VIA** deduction, not a s.24 one, and it is emitted as a hook for
the tax step:

```
deduction_80c = {
  principal_repaid:              number|null,   # owner AND borrower only; else 0. See below.
  stamp_duty_and_registration:   number|null,   # s.80C(2), year of payment
  total_unclamped:               number|null,
  eligible:                      boolean|null,
  clawback_risk:                 boolean
}
```

Rules:

- **Owner AND borrower, exactly as in 3.6.** s.80C(2)(xviii)(c) allows deduction for "repayment of
  the amount borrowed by the assessee", and s.80C requires the property to be one the income from
  which is chargeable under the head *Income from house property* for that assessee. So:

  ```
  principal_repaid = if (is_owner and is_borrower)
                     then certificate.repayment_principal * share
                     else 0
  ```

  A co-owner who is not a borrower has no borrowed amount to repay: `principal_repaid = 0`, and
  raise `PRINCIPAL_CLAIMANT_NOT_BORROWER` (warn). A borrower who is not an owner has no income
  under the head: set `eligible: false` and raise `PRINCIPAL_CLAIMANT_NOT_OWNER` (warn). Both
  conditions also force `eligible: false`, so the boolean never disagrees with the figure.

  This is the same gate 3.6 applies to s.24(b), and it must be applied here independently rather
  than inferred. Leaving 3.10 ungated hands a non-borrower a share of somebody else's principal,
  and the wrong `eligible` boolean stays masked only while `share` is 0.

- **Old regime only.** Under s.115BAC set `eligible: false`.
- Allowed only **from the FY of completion**. Principal repaid before completion is **not**
  deductible and is not carried forward. Where `completion_date` falls after the year end, set
  `eligible: false` and raise `PRINCIPAL_PRE_COMPLETION` (warn).
- **Stamp duty and registration** charges are deductible under s.80C(2) in the year of payment.
- **Clawback:** if the property is transferred within **5 years** from the end of the FY of
  possession, deductions previously allowed are **added back** to income in the year of transfer.
  Where `sold_within_5_years` is true raise `80C_CLAWBACK` (warn).
- **Emit `total_unclamped`.** The **Rs 1,50,000** ceiling is applied at the **tax computation step**
  across all 80C items, not here. Clamping here would double-clamp once other 80C items are added,
  or hide the fact that this property alone exhausts the ceiling.

`repayment_charges` (section 1.7) enters neither `principal_repaid` nor the interest figure.

---

## 4. Flag taxonomy

**Blocking** flags populate `output.blocking[]` as **bare code strings**, e.g.
`["SHARES_NOT_ASCERTAINABLE"]`, so membership is a plain string test. Where a blocking flag carries
detail, emit it **additionally** as a full object in `output.flags[]` with `severity: "blocking"`;
`blocking[]` itself never holds objects. A non-empty `blocking` array means **do not file without
human resolution**, and every dependent figure is `null`. All others populate `output.flags[]` and
are advisory. Severity `info` items never block.

| Flag | Severity | Meaning |
|---|---|---|
| `NO_CERTIFICATE_INPUT` | **blocking** | No interest certificate supplied |
| `NO_FACTS_INPUT` | **blocking** | No facts file; a Schedule HP object cannot be built from the certificate alone |
| `CERT_ENCRYPTED` | **blocking** | Password-protected file; parser does not decrypt (0.2) |
| `CERT_NO_TEXT_LAYER` | **blocking** | Scanned certificate; OCR path deferred (0.2) |
| `CERT_BREAKUP_MISMATCH` | **blocking** | `Total != Principal + Interest + Charges`; a mis-parse (1.7) |
| `FACT_MISSING_<NAME>` | **blocking** | Required fact absent; dependents `null`, never `0` (2.1) |
| `SHARES_DO_NOT_SUM` | **blocking** | `co_owners[].share` does not sum to 1 (2.3) |
| `SHARES_NOT_ASCERTAINABLE` | **blocking** | s.26 fails; assessment is as an AOP, not computable here (2.4) |
| `DEEMED_OWNER_S27` | **blocking** | Statutory assessee diverges from the deed (3.6) |
| `FACT_ASSERTED_UNVERIFIED` | warn | High-impact fact carries `operator_unverified` provenance (0.3) |
| `PROVENANCE_ABSENT` | warn | Fact supplied with no provenance; treated as asserted |
| `PROVENANCE_UNKNOWN` | warn | Unrecognised provenance value; treated as asserted |
| `CHARGES_UNALLOCATED` | warn | Non-zero Charges line; in neither 24(b) nor 80C (1.7) |
| `INTEREST_ACCRUAL_PAID_DIVERGENCE` | warn | Debited != paid; accrual used (1.6) |
| `LENDER_PAN_UNLABELLED` | warn | PAN-shaped token on the name line without the `Bank's PAN` label (1.3) |
| `MUNICIPAL_TAX_LEVIED_NOT_PAID` | warn | Levied figure only; nothing deducted (3.3) |
| `VACANCY_CAUSATION_UNEVIDENCED` | warn | Vacancy present but no evidence the shortfall was owing to it; s.23(1)(c) relief NOT applied (3.2) |
| `UNREALISED_RENT_RULE4_UNEVIDENCED` | warn | Rule-4 conditions not all evidenced; not excluded from actual rent (3.2) |
| `RENT_SPLIT_NOT_SHARE_SPLIT` | warn | Asserted rent split differs from ownership shares; shares used (2.4) |
| `CAP_LADDER_30K` | warn | Rs 30,000 rung applied; which rung recorded (3.4) |
| `CAP_RUNG_CONFLICT` | warn | Two self-occupied properties on different rungs; each keeps its own rung and the aggregate ceiling is unchanged (3.4) |
| `INTEREST_CLAIMANT_NOT_OWNER` | warn | Co-borrower not on the deed; interest nil (3.6) |
| `INTEREST_OWNER_NOT_BORROWER` | warn | Co-owner not a borrower; interest nil (3.6) |
| `BORROWER_NOT_ON_CERTIFICATE` | warn | Facts file claims a borrower the certificate does not name (3.6) |
| `CERT_NAME_NOT_IN_FACTS` | warn | Certificate names a borrower absent from `co_owners[]` (3.6) |
| `PRINCIPAL_CLAIMANT_NOT_BORROWER` | warn | Co-owner is not a borrower; no amount borrowed to repay, 80C principal nil (3.10) |
| `PRINCIPAL_CLAIMANT_NOT_OWNER` | warn | Borrower is not an owner; no income under the head, 80C ineligible (3.10) |
| `PRINCIPAL_PRE_COMPLETION` | warn | Principal repaid before completion; not 80C eligible (3.10) |
| `80C_CLAWBACK` | warn | Property transferred within 5 years; prior deductions added back (3.10) |
| `BORROWER_LIST_NOT_OWNERSHIP` | info | Multi-borrower certificate; the list is not an ownership list (1.4) |
| `VACANCY_RELIEF_APPLIED` | info | s.23(1)(c) applied; actual rent is GAV (3.2) |
| `PRECONSTRUCTION_INSIDE_CAP` | info | Instalment sits inside the self-occupied cap, not on top (3.5) |
| `SOP_INTEREST_DISALLOWED_115BAC` | info | New regime; self-occupied interest disallowed outright (3.8) |
| `HP_LOSS_EXCEEDS_71_3A_CAP` | info | Loss above Rs 2,00,000; balance carries forward u/s 71B (3.9) |
| `PINNED_INTERPRETATION` | info | An unsettled position was taken and recorded in `interpretations[]` (3.8) |

---

## 5. Output JSON schema (jq-runnable)

```json
{
  "meta": {
    "fy": "2025-26",
    "ay": "2026-27",
    "form_recommendation": "ITR-2",
    "generated_from": "bank-interest-certificate + facts.yaml",
    "regime": "old|new_115bac",
    "tolerance": 1.0
  },
  "blocking": [],
  "flags": [
    { "code": "CAP_LADDER_30K", "severity": "warn", "co_owner": "<ref>",
      "detail": { "rung": "repair_renovation", "cap": 30000 } }
  ],
  "interpretations": [
    { "code": "PINNED_INTERPRETATION", "topic": "115bac_letout_loss_carry_forward",
      "position": "<string>", "basis": "<string>", "confidence": "unsettled",
      "action": "human confirmation required before filing" }
  ],
  "assumptions": [
    { "fact": "property_use", "value": "let_out", "provenance": "agreement",
      "evidence_backed": true, "source_ref": "<doc-id>", "consumed_by": ["3.1"] }
  ],
  "assessment_unit": "CO_OWNERS|AOP",
  "regimes": {
    "old": {
      "interest_24b_allowed": null,
      "income_from_house_property": null,
      "loss_eligible_for_setoff": null,
      "loss_carry_forward_s71b": null,
      "brought_forward_hp_loss": null,
      "deduction_80c_eligible": true
    },
    "new_115bac": {
      "interest_24b_allowed": null,
      "income_from_house_property": null,
      "loss_eligible_for_setoff": null,
      "loss_carry_forward_s71b": null,
      "brought_forward_hp_loss": null,
      "deduction_80c_eligible": false
    }
  },
  "certificate": {
    "certificate_date": "<yyyy-mm-dd>",
    "lender_pan": "<PAN>",
    "borrowers": ["<NAME>"],
    "account_no": "<opaque>",
    "limit_sanctioned": 0,
    "present_rate_of_interest": 0,
    "interest_debited": 0,
    "period_from": "<Month YYYY>",
    "period_to": "<Month YYYY>",
    "repayment_principal": 0,
    "repayment_interest": 0,
    "repayment_charges": 0,
    "repayment_total": 0
  },
  "property": {
    "property_id": "<ref>",
    "use": "self_occupied|let_out|deemed_let_out",
    "expected_rent": {
      "municipal_value": null, "fair_rent": null, "standard_rent": null, "value": null
    },
    "actual_rent_received": null,
    "unrealised_rent_excluded": null,
    "vacancy_months": null,
    "gav": null,
    "gav_basis": "expected_rent|actual_rent|vacancy_23_1_c|nil_23_2",
    "municipal_taxes_paid": null,
    "nav": null
  },
  "co_owners": [
    {
      "ref": "<ref>",
      "share": null,
      "is_owner": true,
      "is_borrower": true,
      "schedule_hp": {
        "gross_rent_or_letable_value": null,
        "taxes_paid_to_local_authority": null,
        "annual_value": null,
        "standard_deduction_24a": null,
        "interest_borrowed_capital_24b": null,
        "arrears_unrealised_rent_25a": null,
        "income_from_house_property": null
      },
      "schedule_hp_properties": [
        { "property_id": "<ref>", "use": "self_occupied",
          "annual_value": null, "standard_deduction_24a": null,
          "interest_borrowed_capital_24b": null, "income_from_house_property": null }
      ],
      "schedule_hp_by_regime": {
        "old":        { "interest_borrowed_capital_24b": null, "income_from_house_property": null },
        "new_115bac": { "interest_borrowed_capital_24b": null, "income_from_house_property": null }
      },
      "interest_24b": {
        "gross": null,
        "allowed_old_regime": null,
        "pre_construction_instalment": null,
        "pre_construction_instalment_index": null,
        "own_ceiling": null,
        "cap_applied": null,
        "cap_rung": "pre_1999|repair_renovation|not_completed_5y|standard|none_letout",
        "allowed": null,
        "aggregate_across_self_occupied": {
          "ceiling": 200000,
          "combined_allowed": null,
          "properties": [
            { "property_id": "<ref>", "rung": "standard", "own_ceiling": 0,
              "claim": 0, "cap_applied": 0, "allowed": 0 }
          ]
        }
      },
      "deduction_80c": {
        "principal_repaid": null,
        "stamp_duty_and_registration": null,
        "total_unclamped": null,
        "eligible": null,
        "clawback_risk": false
      },
      "setoff": {
        "hp_loss": null,
        "s71_3a_cap": 200000,
        "loss_eligible_for_setoff": null,
        "loss_carry_forward_s71b": null,
        "brought_forward_hp_loss": null,
        "loss_eligible_for_setoff_old_regime": null,
        "loss_carry_forward_s71b_old_regime": null,
        "brought_forward_hp_loss_old_regime": null
      }
    }
  ]
}
```

`schedule_hp` and every unsuffixed `setoff` field hold the **declared** regime's arm (3.8);
`schedule_hp_by_regime` and the `_old_regime` siblings hold both arms unconditionally. `regimes.*`
figures are head-level, summed across `co_owners[]`, so a comparison step reads them without
re-aggregating. Where a blocking flag makes the primary figures `null`, both arms are `null` too:
the pair does not manufacture a computed answer that 2.1 refused.

### 5.1 Example jq checks

```bash
# (1) The 30% is of NAV, never of GAV
jq -e '[.co_owners[] | select(.schedule_hp.annual_value != null)
        | (.schedule_hp.standard_deduction_24a
           == (if .schedule_hp.annual_value > 0
               then (.schedule_hp.annual_value * 0.30 | round) else 0 end))] | all' out.json

# (2) Ordering: NAV is GAV less municipal taxes, before any s.24 deduction
jq -e '[.co_owners[] | select(.schedule_hp.annual_value != null)
        | .schedule_hp.annual_value
          == (.schedule_hp.gross_rent_or_letable_value - .schedule_hp.taxes_paid_to_local_authority)]
       | all' out.json

# (3) Null, not zero: any blocking flag means no computed income figure anywhere
jq -e 'if (.blocking | length) > 0
       then [.co_owners[] | .schedule_hp.income_from_house_property == null] | all
       else true end' out.json

# (4) Ownership shares were never defaulted: absent shares block and stay null
jq -e 'if ([.blocking[] | select(. == "FACT_MISSING_OWNERSHIP_SHARES")] | length) > 0
       then [.co_owners[] | .share == null] | all else true end' out.json

# (5) Let-out interest is uncapped: cap_applied is null, and the rung says so explicitly
jq -e 'if .property.use != "self_occupied"
       then [.co_owners[] | .interest_24b.cap_applied == null
                            and .interest_24b.cap_rung == "none_letout"] | all
       else true end' out.json

# (6) Self-occupied: allowed never exceeds the ceiling applied, that ceiling never exceeds the
# property's own rung, and the aggregate never exceeds the fourth proviso's Rs 2,00,000.
# cap_applied may be an intermediate remainder, so it is NOT asserted to be a rung constant (3.4).
# Under the new regime cap_applied is null (nothing was capped, the deduction was refused), so the
# ceiling comparison is guarded on cap_applied rather than on allowed.
jq -e 'if .property.use == "self_occupied"
       then [.co_owners[] | select(.interest_24b.cap_applied != null)
             | .interest_24b.allowed <= .interest_24b.cap_applied
               and .interest_24b.cap_applied <= .interest_24b.own_ceiling
               and .interest_24b.aggregate_across_self_occupied.combined_allowed <= 200000] | all
       else true end' out.json

# (7) Pre-construction instalments sit INSIDE the cap, not on top of it
jq -e 'if .property.use == "self_occupied"
       then [.co_owners[] | select(.interest_24b.cap_applied != null)
             | .interest_24b.allowed <= .interest_24b.cap_applied] | all
       else true end' out.json

# (8) A co-owner who is not a borrower deducts nothing
jq -e '[.co_owners[] | select(.is_borrower == false)
        | (.interest_24b.allowed // 0) == 0] | all' out.json

# (9) The Charges line reaches neither deduction: 80C principal is the certificate's
# principal times share, with no charges folded in, and the breakup invariant holds.
jq -e '. as $r
       | ($r.certificate.repayment_total
          == ($r.certificate.repayment_principal + $r.certificate.repayment_interest
              + $r.certificate.repayment_charges))
         and ([.co_owners[] | select(.deduction_80c.principal_repaid != null)
               | ((.deduction_80c.principal_repaid
                   - (if (.is_owner and .is_borrower)
                      then ($r.certificate.repayment_principal * .share) else 0 end))
                  | fabs) <= 1] | all)' out.json

# (9b) The 80C gate is the same owner-AND-borrower gate as s.24(b) (3.6, 3.10)
jq -e '[.co_owners[] | select(.is_owner == false or .is_borrower == false)
        | ((.deduction_80c.principal_repaid // 0) == 0)
          and (.deduction_80c.eligible != true)] | all' out.json

# (10) 80C is emitted unclamped; the 1.5L ceiling belongs to the tax step
jq -e '[.co_owners[] | select(.deduction_80c.total_unclamped != null)
        | .deduction_80c.total_unclamped
          == (.deduction_80c.principal_repaid + .deduction_80c.stamp_duty_and_registration)] | all' out.json

# (11) Every consumed fact is echoed with its provenance
jq -e '.assumptions | all(has("fact") and has("provenance") and has("evidence_backed"))' out.json

# (12) An unsettled position is never silently resolved
jq -e 'if (.meta.regime == "new_115bac" and .property.use != "self_occupied"
           and ([.co_owners[] | (.setoff.hp_loss // 0) < 0] | any))
       then [.interpretations[] | .topic == "115bac_letout_loss_carry_forward"] | any
       else true end' out.json

# (12b) Both arms are emitted, whichever regime was declared, and the old arm's inputs survive
jq -e '((.regimes | has("old")) and (.regimes | has("new_115bac")))
       and ([.co_owners[] | (.schedule_hp_by_regime | has("old") and has("new_115bac"))
                            and (.setoff | has("brought_forward_hp_loss_old_regime"))] | all)' out.json

# (13) s.26 failure is not approximated by splitting anyway
jq -e 'if .assessment_unit == "AOP"
       then [.co_owners[] | .schedule_hp.income_from_house_property == null] | all
       else true end' out.json

# (14) The two unevidenced-relief paths of 3.2 resolve the same way: relief withheld, warn raised.
# Vacancy causation unevidenced means s.23(1)(c) did not engage, so GAV is still the s.23(1) max
# and no VACANCY_RELIEF_APPLIED sits alongside the warn. Rule 4 unevidenced means nothing was
# excluded from actual rent. Either arm defaulting to the relief is the divergence 3.2 forbids.
jq -e '. as $r
       | (if ([$r.flags[] | select(.code == "VACANCY_CAUSATION_UNEVIDENCED")] | length) > 0
          then ($r.property.gav_basis != "vacancy_23_1_c")
               and (([$r.flags[] | select(.code == "VACANCY_RELIEF_APPLIED")] | length) == 0)
               and ((($r.property.gav
                      - ([$r.property.expected_rent.value,
                          ($r.property.actual_rent_received - $r.property.unrealised_rent_excluded)]
                         | max)) | fabs) <= 1)
          else true end)
         and (if ([$r.flags[] | select(.code == "UNREALISED_RENT_RULE4_UNEVIDENCED")] | length) > 0
              then $r.property.unrealised_rent_excluded == 0
              else true end)' out.json
```

---

## 6. Deliberately deferred (not in v0)

Named here so a later iteration adds behaviour without renegotiating shape.

| Deferred | Section it will land in | Why not v0 |
|---|---|---|
| The tenant side: s.194-IB / s.195 withholding, Form 26QC / 27Q, HRA u/s 10(13A) | new sibling spec | Different document (`rent-agreement-layout.md`), different assessee, different fork (landlord residential status). Sharing a spec would blur which side each rule binds. |
| **Which** properties take the nil-AV treatment where more than two exist, and aggregation of the let-out chain across properties | 3.2 | v0 fixes one property's chain. The choice across properties is an optimisation over the whole return, and it needs the tax step. The s.24(b) aggregate ceiling across self-occupied properties is **not** deferred: it is computed in 3.4 from `other_self_occupied_properties`. |
| Multiple loans on one property, and joint-loan interest split diverging from ownership share | 1, 3.7 | v0 pins one certificate to one property. The split rule needs a second evidence source the certificate does not carry. |
| s.25A arrears and unrealised rent **received** in a later year (taxable, less 30%) | 3.2, 5 | Field is present and `null` in the schema so adding it changes no consumer. Needs prior-year figures this parser is not given. |
| Applying s.71(3A) and s.71B, and the Rs 1,50,000 80C ceiling | 3.9, 3.10 | Both need other heads' income and the full Chapter VIA set. Asserting a figure here would fabricate one. |
| s.25 disallowance where TDS on interest paid to a non-resident lender was not deducted | 3.4 | Needs the withholding record, which is the tenant-side spec's document class. |
| OCR path for scanned certificates | 0.2 | Blocking flag emitted instead, so the shape does not change when OCR lands. |
| Co-owner identity resolution (name matching between certificate and facts file) | 3.6 | v0 flags both directions of mismatch and refuses to resolve; fuzzy name matching on an ownership question is exactly where a silent wrong answer comes from. |
| Property let for part of the year and self-occupied for the rest | 3.2 | Composite use needs a period-wise chain; v0 takes one `property_use` for the year. |
| Fixtures | n/a | No fixtures in v0, by instruction. |

---

## Notes / provenance

- Layout facts are taken from `references/hp-cert-layout.md`, a structural description authored from
  one real FY 2025-26 certificate. Format varies by bank, so every rule here keys on labels and
  treats field order as observed-not-guaranteed.
- Statutory rules are pinned to **AY 2026-27 / FY 2025-26**. Re-verify against the Income Tax
  Department's current-year instructions before filing.
- `regime-comparison.md` owns the **narrative** on old-versus-new and states the self-occupied
  interest position at the headline Rs 2,00,000. This spec owns the **computation** and refines that
  headline with the ladder in 3.4 and the s.115BAC disallowance in 3.8. Where the two read
  differently, the sections here govern the computation; the narrative is not restated.
- This parser computes and reconciles; a human enters figures and files. Not tax advice; CA sign-off
  is advised.
- Sibling references: `hp-cert-layout.md` (layout), `rent-agreement-layout.md` (the tenant-side
  document class), `regime-comparison.md` (regime narrative and HRA), `capital-gains-parser.md`
  (owns s.54/54F reinvestment out of any property sale), `reconciliation-and-filing.md` (tie-out).
