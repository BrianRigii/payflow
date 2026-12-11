# 0004. Money as integer minor units

- **Status:** Accepted
- **Date:** 2026-12-11

## Context

PayFlow stores, compares and will later sum payment amounts in a double-entry ledger and in reconciliation against provider records. Any representation that rounds, even by a fraction of a cent, produces balances that do not reconcile.

Binary floating point cannot represent most decimal fractions exactly (`0.1 + 0.2 == 0.30000000000000004`). Currencies also differ in how many decimal places they use: ISO 4217 defines 2 for KES and USD, 0 for UGX and JPY, and 3 for KWD.

## Decision

1. **Amounts are integers in the currency's minor unit**, stored in `amount_minor` as `bigint`. KES 1,500.00 is `amount_minor: 150000, currency: "KES"`. The API accepts and returns `amount_minor`; clients never send decimal amounts.
2. **Currency is a 3-letter ISO 4217 code** stored with every amount. An amount is meaningless without its currency, and the two are never stored or passed apart.
3. **Supported currencies are an allow-list**, initially **KES and USD** (both with 2 minor-unit digits). Adding a currency means adding it to the list together with its minor-unit exponent.
4. **Constraints:** `amount_minor > 0`, enforced by a database check constraint and a model validation, plus a per-payment maximum as a safety cap against runaway or mistyped amounts.
5. **Amount and currency are immutable** once a payment is created (`attr_readonly`). Corrections are new records (refunds, adjustments), never edits.
6. **Arithmetic only between amounts of the same currency.** No implicit conversion exists anywhere in the system.

## Alternatives considered

- **`float` / `double`.** Inexact; errors accumulate across sums. Rejected outright.
- **`decimal(12,2)`.** Exact, but hardcodes two decimal places into the schema, which is wrong for 0- and 3-decimal currencies. It is also awkward at the JSON boundary: Rails encodes `BigDecimal("1500.10")` as the string `"1500.1"` (verified), dropping the trailing zero, and many clients then parse such values into floats, reintroducing rounding. Rejected.
- **A money gem (for example `money-rails`).** Provides currency tables and formatting, but adds a dependency for what is currently a column, an allow-list and a validation. Rejected for now; revisit if multi-currency formatting or exchange rates are needed.

## Consequences

- **Positive:** exact storage and arithmetic; ledger sums reconcile to the unit; the representation works for any currency exponent; JSON carries plain integers, so no client can introduce float rounding on the way in.
- **Negative:** clients and humans must convert for display (`150000` means `1,500.00`); this is a common source of off-by-100 integration bugs, so API documentation must state the unit clearly and show examples.
- **Range:** `bigint` holds up to about 9.2 × 10^18 minor units, far beyond any realistic payment, unlike a 32-bit integer, which overflows at about 21 million in two-decimal units.
- **Future work:** supporting a 0- or 3-decimal currency requires only adding its exponent to the allow-list and formatting logic, not a schema change.
