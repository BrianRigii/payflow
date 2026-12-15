# PayFlow application architecture

PayFlow is a modular monolith: one Rails 8.1 API application, one PostgreSQL 18 database, with clear internal boundaries between authentication, merchants and payments. This document describes the application as of Milestone 1; the infrastructure it will run on is planned for Milestones 2 to 6.

Decisions referenced here are recorded in [docs/adr](adr/README.md).

## System context

```mermaid
flowchart LR
    client["Merchant backend<br/>(server-to-server)"]
    subgraph payflow["PayFlow (Rails 8.1 API, Puma)"]
        api["/api/v1 endpoints"]
    end
    db[("PostgreSQL 18<br/>merchants, api_keys, payments")]

    client -- "HTTPS + Bearer API key<br/>JSON" --> api
    api -- "ActiveRecord" --> db
```

Merchants integrate from their own servers; there is no browser front end and no session state. Every request carries an API key.

## Request lifecycle

```mermaid
sequenceDiagram
    autonumber
    participant C as Merchant backend
    participant AC as ApplicationController
    participant AK as ApiKey
    participant PC as PaymentsController
    participant P as Payment
    participant DB as PostgreSQL

    C->>AC: POST /api/v1/payments<br/>Authorization: Bearer pf_test_...<br/>Idempotency-Key: 9f1c...
    AC->>AK: authenticate(token)
    AK->>DB: SELECT by SHA-256 digest (unique index),<br/>key active, merchant active
    alt no matching key
        AC-->>C: 401 unauthorized (identical for every cause)
    end
    AK-->>AC: api_key (merchant loaded in the same query)
    AC->>AC: Current.merchant = api_key.merchant
    AC->>PC: create
    PC->>P: create_idempotently!(merchant, key, params)
    P->>DB: INSERT (unique index on merchant_id + idempotency_key)
    P-->>PC: [payment, replayed]
    PC-->>C: 201 Created (or 200 + Idempotent-Replayed: true)
```

1. **Authentication** (`Authenticatable`, included in `ApplicationController`) runs before every action. Public endpoints must opt out explicitly, so a forgotten line locks an endpoint rather than exposing it.
2. **`Current.merchant`** holds the authenticated merchant for this request only; Rails resets it between requests.
3. **Controllers stay thin:** they parse parameters, call the model, and render through a serializer.
4. **Models own business rules** (idempotency, state transitions, key revocation), so the same rules apply from a console, a job or a future admin tool.

## Components

```mermaid
flowchart TB
    subgraph http["HTTP layer"]
        routes["config/routes.rb<br/>/api/v1"]
        appc["ApplicationController"]
        authc["Authenticatable<br/>(concern)"]
        errc["ErrorRendering<br/>(concern)"]
        mc["MerchantsController"]
        kc["ApiKeysController"]
        pc["PaymentsController"]
    end
    subgraph domain["Domain layer"]
        merchant["Merchant"]
        apikey["ApiKey"]
        payment["Payment"]
        current["Current<br/>(per-request state)"]
    end
    subgraph out["Response layer"]
        ser["MerchantSerializer<br/>ApiKeySerializer<br/>PaymentSerializer"]
    end

    routes --> mc & kc & pc
    mc & kc & pc -. inherit .-> appc
    appc --> authc & errc
    authc --> apikey
    authc --> current
    mc --> merchant
    kc --> merchant & apikey
    pc --> payment
    merchant --> apikey & payment
    mc & kc & pc --> ser
```

| Component | Responsibility |
|---|---|
| `Authenticatable` | Parses `Authorization: Bearer`, calls `ApiKey.authenticate`, records key usage, sets `Current`, renders 401 |
| `ErrorRendering` | One JSON error shape; maps `RecordNotFound` to 404 and `ParameterMissing` to 400 |
| `Merchant` | Profile, status, email normalisation; refuses revoking the last active key (row lock) |
| `ApiKey` | Generates keys, stores SHA-256 digests, authenticates, revokes, throttles usage writes |
| `Payment` | Money validation, references, idempotent creation, state machine |
| Serializers | Explicit allow-lists of response fields, so new columns never leak by accident |

## Data model

```mermaid
erDiagram
    MERCHANTS ||--o{ API_KEYS : "authenticates with"
    MERCHANTS ||--o{ PAYMENTS : "creates"

    MERCHANTS {
        uuid id PK "uuidv7()"
        string name "NOT NULL"
        string email "NOT NULL, UNIQUE, lowercased"
        string status "active or suspended, CHECK"
    }
    API_KEYS {
        uuid id PK "uuidv7()"
        uuid merchant_id FK "NOT NULL"
        string token_digest "SHA-256, UNIQUE, read-only"
        string token_hint "last 4 characters"
        string name "NOT NULL"
        datetime last_used_at "written at most once a minute"
        datetime revoked_at "keys are revoked, never deleted"
    }
    PAYMENTS {
        uuid id PK "uuidv7()"
        uuid merchant_id FK "NOT NULL"
        string reference "PF + 10 base32, UNIQUE"
        string merchant_reference "not unique"
        bigint amount_minor "CHECK above 0, read-only"
        string currency "KES or USD, read-only"
        string status "pending, processing, succeeded or failed, CHECK"
        string idempotency_key "UNIQUE per merchant"
        string request_fingerprint "SHA-256 of request fields"
    }
```

All tables use UUIDv7 primary keys generated by PostgreSQL ([ADR 0002](adr/0002-uuidv7-primary-keys.md)). Foreign keys forbid orphaned rows, and merchants with keys or payments cannot be deleted. Payments also store `description`, failure details and a timestamp per state.

### Indexes

| Table | Index | Serves |
|---|---|---|
| `api_keys` | `token_digest` UNIQUE | Authenticating every request in one indexed query |
| `payments` | `(merchant_id, idempotency_key)` UNIQUE | The idempotency guarantee |
| `payments` | `(merchant_id, id)` | Cursor pagination, read backwards with no sort step; any lookup by merchant |
| `payments` | `reference` UNIQUE | Lookup by human reference; collision detection |
| `payments` | `(merchant_id, merchant_reference)` | Finding the payments for a merchant's order |
| `merchants` | `email` UNIQUE | Registration uniqueness, race-safe |

## Payment lifecycle

```mermaid
stateDiagram-v2
    [*] --> pending: create_idempotently!
    pending --> processing: start_processing!
    processing --> succeeded: succeed!(provider_reference)
    processing --> failed: fail!(code, message, provider_reference)
    succeeded --> [*]
    failed --> [*]
```

Payments only move forward, and `succeeded` and `failed` are final. Each transition takes a row lock (`SELECT ... FOR UPDATE`) and re-reads the current state first, so two workers cannot both settle the same payment. A model validation also rejects any invalid status change, including a direct `update!`. `ProcessPaymentJob` drives these transitions; see the next section.

## Payment processing

[ADR 0007](adr/0007-payment-processing.md) records the design.

```mermaid
sequenceDiagram
    participant API as web (Puma)
    participant DB as PostgreSQL
    participant W as worker (Solid Queue)
    participant P as Simulated provider
    API->>DB: one transaction: INSERT payment (pending) + INSERT job
    API-->>API: 201, status pending
    W->>DB: claim job (FOR UPDATE SKIP LOCKED)
    W->>DB: lock payment: pending to processing
    W->>P: charge(reference, amount, currency), no lock held
    alt approved or declined
        P-->>W: result + provider_reference
        W->>DB: lock payment: succeeded or failed
    else timeout or unavailable
        P-->>W: TransientError
        W->>DB: schedule retry (growing wait, 5 attempts)
    end
```

- **At least once, safely.** A run stops if the payment is final, resumes a payment left in `processing`, and accepts a result another run recorded first. `limits_concurrency` allows one run per payment at a time.
- **No double charges.** The payment `reference` is the provider's idempotency key: a retried charge, including one whose first response was lost, returns the original charge.
- **No lock during the network call.** The payment row is locked only for the short state changes before and after the provider call.
- **Retries run out:** the payment stays `processing` and the error is reported through `Rails.error`. It is never failed automatically, because the money may have moved.
- **The sweeper.** `SweepStuckPaymentsJob` runs every 5 minutes from `config/recurring.yml`. It re-enqueues payments `pending` for over 5 minutes or `processing` for over 15 (longer than a full retry chain), at most once per payment every 15 minutes (`last_swept_at`), and reports those stuck for over 30 minutes with their id and reference. A partial index on unsettled payments keeps the query off settled rows.

The simulated provider's outcome depends on the amount's last two minor-unit digits:

| Ends in | Outcome |
|---|---|
| `51` / `52` | Declined: `insufficient_funds` / `do_not_honor` |
| `53` | Charged, then the first response is lost; the retry returns the same charge |
| `54` | Unavailable for two requests, then approved |
| `55` | Always unavailable |
| other | Approved |

It keeps its own records in `simulated_provider_charges`, unique on `reference`, which the reconciliation module will compare with `payments`.

## Idempotent payment creation

```mermaid
flowchart TD
    start(["POST /payments"]) --> hasKey{"Idempotency-Key<br/>present?"}
    hasKey -- no --> e400["400 idempotency_key_missing"]
    hasKey -- yes --> lookup{"Payment with this key<br/>for this merchant?"}
    lookup -- yes --> same{"Same request<br/>fingerprint?"}
    same -- yes --> replay["200 + Idempotent-Replayed: true<br/>existing payment, current state"]
    same -- no --> e422["422 idempotency_key_reused"]
    lookup -- no --> insert["INSERT inside a savepoint"]
    insert -- "unique index:<br/>key taken by a concurrent request" --> lookup
    insert -- "unique index:<br/>reference collision" --> regen["Regenerate reference<br/>(up to 3 attempts)"] --> insert
    insert -- "validation error" --> e422v["422 validation_failed"]
    insert -- ok --> created["201 Created, status pending"]
```

The guarantee comes from the database's unique index, not from application timing ([ADR 0003](adr/0003-payment-idempotency.md)). The fingerprint is computed from type-cast, normalised values, so `150000` and `"150000"`, or `kes` and `KES`, count as the same request.

## Consistency guarantees

Business rules are enforced in the model for clear errors and in the database for correctness.

| Rule | Model | Database |
|---|---|---|
| Unique merchant email, any case | `normalizes` + `uniqueness` | Unique index |
| One payment per idempotency key | `create_idempotently!` | Unique index on `(merchant_id, idempotency_key)` |
| Positive amount | `numericality` | `CHECK (amount_minor > 0)` |
| Valid status values | `enum ... validate: true` | `CHECK (status IN ...)` |
| No orphaned keys or payments | `belongs_to`, `restrict_with_exception` | Foreign keys, NOT NULL |
| Immutable money and keys | `attr_readonly` | |
| Last active key cannot be revoked | `Merchant#revoke_api_key!` | Row lock serialises concurrent revocations |

## Security

- **Credentials:** API keys are generated with about 187 bits of randomness and stored only as SHA-256 digests; the raw key appears in exactly one response. Request logs filter parameters such as tokens and emails, and the `Authorization` header is not logged.
- **Authentication by default:** every controller inherits the API key check; registration is the only public endpoint and is rate-limited.
- **Uniform failures:** unknown, revoked and suspended-merchant keys return identical 401 responses, so callers cannot probe which keys or accounts exist.
- **Tenant isolation:** records are always fetched through `Current.merchant`; a foreign id is a 404, indistinguishable from a missing one.
- **Mass assignment:** `params.expect` accepts only named fields; clients cannot set `status`, `reference` or similar server-owned fields.
- **Static analysis:** Brakeman and bundler-audit run in `bin/ci`.

## Runtime and health checks

Every process runs from one production image ([Dockerfile](../Dockerfile)), configured only by environment variables. [compose.yaml](../compose.yaml) runs it locally; ECS will run the same image in Milestone 4.

| Service | Command | Lifecycle |
|---|---|---|
| `migrate` | `bin/rails db:prepare` | Runs once and exits. `web` starts only after it exits with status 0, so a failed migration stops the rollout. |
| `web` | `bin/rails server` (Puma) | Long-running; the only service with a published port. |
| `worker` | `bin/jobs` (Solid Queue) | Long-running supervisor of the job workers, dispatcher and recurring-task scheduler. Each writes a heartbeat to `solid_queue_processes`. On SIGTERM it stops claiming jobs and lets running ones finish. |
| `db`, `cache` | PostgreSQL 18, Valkey 9.1 | Long-running; reachable only inside the Compose network and on `127.0.0.1`. |

### Health checks

`/up` is a **liveness** check: it returns 200 once Rails has booted and does not touch the database or the cache. Container and load balancer health checks use it.

It deliberately does not check dependencies. If it did, a short database outage would fail every task's health check at once, and the orchestrator would replace every healthy web process with new ones that fail the same check. A restart cannot fix a database outage, so liveness answers only "is this process working?".

Dependency failures are reported per request instead:

- A lost or exhausted database connection returns **503 `service_unavailable`** with `Retry-After: 5`, in the usual JSON error shape, and is reported through `Rails.error`.
- If Valkey is unreachable, the cache store reports the error and treats reads as misses. The API keeps working, but rate limiting **fails open**: registrations are not limited until Valkey returns. Availability is chosen over the limit here; Milestone 6 alerts on these errors.

`Rails.error.report` reaches only its subscribers, and a new Rails app has none. [config/initializers/error_log_subscriber.rb](../config/initializers/error_log_subscriber.rb) writes every handled report to the log, tagged with the request id; an error-tracking service can subscribe alongside it.
- The connection pool reconnects by itself: when the database returns, requests succeed without restarting `web` (verified by stopping and starting the `db` container).

Monitoring in Milestone 6 alerts on the 5xx rate and on database metrics, which is where a database outage should be detected.

### Failure modes

Each row was tested in Docker Compose during Milestone 2. `SIMULATED_PROVIDER_LATENCY_MS` slows the simulated provider so a drill can catch a job mid-call.

| Failure | What happens | Recovery |
|---|---|---|
| Database unreachable | Requests that need it return JSON 503 with `Retry-After`; `/up` stays 200 | Automatic when it returns; connections reconnect without restarting `web` |
| Valkey unreachable | Cache reads miss; rate limiting fails open; the error is logged | Automatic when it returns |
| Provider timeout or outage | `ProcessPaymentJob` retries 5 times with growing waits | Automatic; if retries run out, the sweeper re-enqueues every 15 minutes and reports after 30 |
| Worker stopped gracefully (SIGTERM: deploy, scale-in, `docker compose down`) | Stops claiming, waits up to 5 s (`shutdown_timeout`), then **releases** unfinished jobs | Automatic: released jobs run again on the next worker; each payment is still charged once |
| Worker killed (SIGKILL, out of memory, lost host; exit code 137) | Its claimed jobs stay claimed by a dead process. About 5 minutes after the last heartbeat, a supervisor **marks them failed** (`ProcessPrunedError`); Solid Queue does **not** retry them | The sweeper re-enqueues the payment once it is overdue (15 minutes in `processing`). In the drill: killed 12:37, jobs failed 12:43, swept 12:55, succeeded 12:55, charged once: about **18 minutes** end to end |
| Two or more workers | Jobs are claimed with `FOR UPDATE SKIP LOCKED`, so each runs on one worker | Not a failure: 20 concurrent payments split 11 / 9 across two workers, each charged once |

## Code map

| Path | Contents |
|---|---|
| `app/controllers/application_controller.rb` | Includes authentication and error rendering for every endpoint |
| `app/controllers/concerns/authenticatable.rb` | Bearer key authentication, `allow_unauthenticated_access` |
| `app/controllers/concerns/error_rendering.rb` | JSON error shape and exception mapping, including 503 for database outages |
| `app/controllers/api/v1/` | `merchants`, `api_keys` and `payments` controllers |
| `app/models/` | `Merchant`, `ApiKey`, `Payment`, `Current`; `PaymentProvider` and its simulator, `SimulatedProviderCharge` |
| `app/jobs/process_payment_job.rb` | Charges a payment and records the outcome |
| `app/jobs/sweep_stuck_payments_job.rb`, `config/recurring.yml` | Re-enqueues and reports stuck payments every 5 minutes |
| `app/serializers/` | Response field allow-lists |
| `config/routes.rb` | The `/api/v1` namespace |
| `db/migrate/`, `db/schema.rb` | Tables, indexes and constraints |
| `spec/models/`, `spec/requests/`, `spec/jobs/` | 160 examples covering rules, HTTP behaviour, transactional enqueueing and payment processing |

## Known limitations and next steps

| Item | Plan |
|---|---|
| A worker crash delays its payments by up to about 20 minutes | Solid Queue fails, rather than retries, jobs claimed by a killed process; the sweeper recovers them. Shorter recovery would need retrying `ProcessPrunedError` failures, or a lower sweep threshold |
| Payments that exhaust their retries stay `processing` | The sweeper retries and reports them; the reconciliation module will resolve them against the provider's records ([ADR 0007](adr/0007-payment-processing.md)) |
| `request.remote_ip` behind a load balancer | Trusted proxy configuration with the ALB in Milestone 4 |
| Test-mode keys only (`pf_test_`) | Live mode deferred while all processing is simulated |
| Webhooks, ledger, reconciliation, audit logging | Later application modules from the project brief |
