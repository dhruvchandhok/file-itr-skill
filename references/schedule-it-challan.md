# Schedule IT: enter the self-assessment challan before filing

When the reconciled return shows tax **payable** at filing (total tax minus TDS/TCS/advance tax,
plus 234B/234C interest, is positive), the self-assessment tax is paid by challan, and that challan
**must be entered in Schedule IT of the return before the JSON is generated**. Schedule IT is the
only place CPC reads a self-assessment payment from.

## Failure mode: empty Schedule IT raises a full demand

If Schedule IT is left empty and the challan is paid separately (before or after upload, e.g. via
e-Pay Tax on the filing day), CPC's s.143(1) processing never sees the payment. It raises a demand
equal to the uncredited tax **plus extra s.234B interest**: 234B runs to the processing month
instead of the actual payment month, adding roughly one extra month at 1% of the shortfall. The
income, tax, and FTC are otherwise accepted unchanged; the entire demand is the uncredited challan
plus that interest.

## What to enter

Per challan, from the **challan receipt** (the OLTAS / e-Pay fields), not derived from the displayed
CIN string:

- **BSR code** (7 digits)
- **Challan serial number** (5 digits)
- **Date of deposit**
- **Amount**, minor head **300 (Self-Assessment Tax)**

The Schedule IT total must equal the self-assessment tax paid. A single transposed BSR or serial
digit prevents CPC from matching the challan.

## Remedy if it already happened

Do not pay again. File a **Rectification u/s 154** (Rectification of order passed by CPC) with
request type **"Tax Credit Mismatch Correction"**, and add the challan under "payments of Advance
Tax and Self Assessment Tax." CPC reprocesses, credits the challan at its actual date, 234B reverts
to the payment-date figure, and the demand clears to nil. A rectification does not need e-Verify.

Fixture: `fixtures/recon/case-schedule-it-challan-required`.
