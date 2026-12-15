# 0007. Payment processing and the simulated provider

- **Status:** Accepted
- **Date:** 2026-12-15

## Context

Payments are created `pending` (ADR 0003) and the model allows `pending → processing → succeeded | failed`, each transition under a row lock. Nothing moves them yet. The brief asks for asynchronous processing against a simulated provider, with retries and failure handling, and no real money movement.

Three facts shape the design:

1. **Jobs run at least once** (ADR 0005). A processing job can run twice, including at the same moment.
2. **A provider timeout is ambiguous.** The request may never have arrived, or the charge may have succeeded and only the response was lost. Retrying a charge that has no idempotency protection can charge the customer twice.
3. **The brief's reconciliation module** will compare our payments against the provider's records, so the provider needs records of its own.

## Decision

1. **`ProcessPaymentJob`** is enqueued explicitly in the transaction that inserts the payment (`Payment.create_idempotently!`), so the payment and its job commit together. A replayed request (same idempotency key) does not enqueue again. No `after_create` callback: creating a payment from a console or a data fix must not trigger processing silently.
2. **The job** stops if the payment is already final, moves `pending → processing`, calls the provider **without holding a row lock or transaction**, then records `succeeded` or `failed`. Arriving at a state another run already reached counts as done, not as an error.
3. **Our payment `reference` is the provider's idempotency key.** Retrying a charge returns the existing charge instead of making a new one. A retry with the same reference but a different amount or currency is refused.
4. **Retries:** timeouts and provider outages are transient and retried with growing waits (about 5 attempts). Declines are final and never retried.
5. **Never fail a payment automatically after retries run out.** It stays `processing`, because marking it `failed` could be wrong when money may have moved, leading the customer to pay twice. A recurring sweeper re-enqueues payments stuck in `pending` or `processing`, which is safe because the provider call is idempotent, and reports those stuck past a threshold through `Rails.error` for alerting. Resolving them belongs to reconciliation.
6. **Duplicate runs are reduced and made harmless:** Solid Queue's `limits_concurrency` (one run per payment at a time) reduces them; the checks in decisions 2 and 3 make any that still happen harmless.
7. **The simulated provider** chooses outcomes by the amount's last two minor-unit digits, so tests and demos are predictable:

   | Ends in | Outcome |
   |---|---|
   | `51` | Declined, `insufficient_funds` |
   | `52` | Declined, `do_not_honor` |
   | `53` | Charged, then the first response is lost (timeout); a retry returns the charge |
   | `54` | Unavailable for the first 2 requests, then approved |
   | `55` | Always unavailable |
   | anything else | Approved |

   It records every request in its own table, `simulated_provider_charges`, unique on `reference`, and waits a configurable delay per call to behave like a network request (none in tests).
8. **One boundary:** the job uses `PaymentProvider.current`, whose `charge` returns a result (approved or declined) or raises a transient or permanent error. A real provider would replace the simulator behind this interface without changing the job.

## Alternatives considered

- **Random outcomes with a configurable failure rate.** Realistic for load tests, but tests and demos become unpredictable. Rejected for now; can be added later behind a setting.
- **Mark the payment `failed` when retries are exhausted.** Simpler and leaves no stuck payments, but reports a failure that may not be true. Rejected.
- **Enqueue from an `after_create` callback.** Equally atomic, but hides a side effect and fires for every insert path. Rejected.
- **Hold the payment's row lock during the provider call.** Prevents concurrent runs on its own, but blocks every other update to that payment and holds a database connection for the whole network call. Rejected in favour of `limits_concurrency` plus idempotent steps.
- **An in-memory simulator.** Can't remember charges across worker processes or restarts, so its idempotency would not be real. Rejected.

## Consequences

- **Positive:** no double charges from retries or duplicate jobs; every outcome is reproducible; the simulator's table is ready for reconciliation; webhooks and ledger entries have one clear place to attach (the transitions to `succeeded` and `failed`).
- **Negative:** some payments can stay `processing` until a person or the reconciliation module resolves them. The simulator shares PayFlow's database, unlike a real provider. It is reached only through `PaymentProvider`, and the job never calls it inside its own transaction, so it still fails like an external call would.
- **Interview-relevant:** a timeout is "unknown", not "failed". Idempotency is needed in both directions: merchants to us (the `Idempotency-Key` header) and us to the provider (the payment reference).
