# 0005. Solid Queue for background jobs, Redis for the shared cache

- **Status:** Accepted
- **Date:** 2026-12-13

## Context

Payment processing (calling the simulated provider, retrying failures, moving payments to `succeeded` or `failed`) must run outside the HTTP request: provider calls are slow and fail, and failures need retries with backoff.

The app currently uses Rails' default `async` adapter, which runs jobs in threads inside the web process with an in-memory queue. A restart or deploy loses every queued job. `ActiveJob::Base.enqueue_after_transaction_commit` is `false` in this app (verified), so `perform_later` enqueues immediately, even inside a transaction.

Two failure modes decide the choice for a payment system:

1. **The dual write.** Creating a payment writes the payment row and the job that processes it. If they live in different systems (Postgres and Redis), no transaction spans both: a rollback can leave a job for a payment that never existed, a worker can pick up a job before the payment's COMMIT is visible, and a crash between COMMIT and enqueue leaves a payment `pending` forever.
2. **A worker killed mid-job.** ECS stops tasks during deploys, scale-in and out-of-memory events. Sidekiq's open-source version removes a job from Redis when a worker fetches it, so a hard-killed worker loses that job; crash-safe fetching (super_fetch) is a paid Sidekiq Pro feature.

Separately, ADR 0001's rate limiting needs a cache shared by every ECS task. Production has no cache store configured, so Rails would fall back to each container's local disk and each task would count requests separately.

Versions checked on 2026-12-11: Solid Queue 1.7.2 (MIT), Sidekiq 8.1.8 (LGPL-3.0, with commercial Pro/Enterprise tiers), Mission Control Jobs 1.3.1 (MIT).

## Decision

1. **Active Job uses Solid Queue** in development and production. Jobs are rows in PostgreSQL, claimed with `SELECT ... FOR UPDATE SKIP LOCKED`.
2. **Solid Queue's tables live in the main application database**, not in a separate `queue` database (Rails' default Solid Queue setup). A payment and its processing job are inserted in one transaction and commit atomically.
3. **`enqueue_after_transaction_commit` stays `false`** for jobs that must commit atomically with their records. Setting it to `true` would postpone the enqueue until after COMMIT and reopen the crash window in failure mode 1.
4. **Redis is the shared Rails cache** (`:redis_cache_store`), used for rate-limit counters across all app containers. In AWS this is ElastiCache; the engine (Redis OSS or Valkey, a protocol-compatible open-source fork) is chosen in Milestone 3.
5. **Jobs are safe to run more than once.** Solid Queue delivers at least once, not exactly once. Processing relies on the payment's row-locked state machine, which refuses repeated or out-of-order transitions.
6. **A sweeper job finds payments stuck in `pending` or `processing`** beyond a threshold and re-enqueues or flags them. This is the safety net for anything the above misses and feeds the reconciliation module.
7. **Web and worker are separate processes from one image:** Puma serves HTTP, `bin/jobs` runs Solid Queue's workers and dispatchers. They scale independently (two Compose services in Milestone 2, two ECS services in Milestone 4).
8. **Timing:** Solid Queue, Redis and payment processing are implemented in Milestone 2, together with Docker Compose. Redis is never installed natively.

## Alternatives considered

- **Sidekiq with Redis for jobs and cache.** Highest throughput, mature tooling, and matches the brief's Redis-centred stack most literally. Rejected for payment jobs: closing the dual-write gap needs a transactional outbox (a Postgres table plus a relay process), and the free version loses in-flight jobs when a worker is hard-killed.
- **Solid Queue in a separate `queue` database** (Rails' default). Keeps queue polling off the main database's connections and tables, but jobs and payments could no longer commit in one transaction. Rejected; revisit if queue load measurably affects payment queries.
- **All PostgreSQL: Solid Queue plus Solid Cache, no Redis.** Cheapest and simplest, with one fewer service to run, secure and pay for. Rejected because it removes ElastiCache from the brief's target architecture, and Redis is a better fit for high-frequency, short-lived rate-limit counters than database rows.
- **Keep the `async` adapter.** Loses queued jobs on every restart and runs jobs inside web processes. Rejected for anything beyond local experiments.

## Consequences

- **Positive:** a payment and its processing job exist together or not at all; jobs claimed by a dead worker are released and retried; no outbox relay to build or operate; rate limits are enforced consistently across containers.
- **Negative:** queue polling and job writes add load to the main database, competing with payment queries. Throughput is lower than Sidekiq's, which is acceptable at PayFlow's scale. Running Redis still costs an always-on ElastiCache node.
- **Operational:** the database connection pool must account for worker threads as well as Puma threads. Mission Control Jobs can provide a dashboard later if needed.
- **Interview-relevant trade-off:** this design deliberately chooses correctness (transactional enqueue) over raw throughput for money-moving work, and uses each datastore for what it does best.
- **Correction (2026-12-15):** "jobs claimed by a dead worker are released and retried" holds only for a graceful stop (SIGTERM). After a hard kill (SIGKILL, out of memory), Solid Queue 1.7 marks the dead process's claimed jobs as failed (`ProcessPrunedError`) about 5 minutes after its last heartbeat, and does not retry them. Payments still recover through the sweeper from [ADR 0007](0007-payment-processing.md); the Milestone 2 failure drills in [docs/architecture.md](../architecture.md) show both paths. The decision itself is unchanged.
- **Revisit when:** job volume makes database polling a measurable bottleneck, or a non-payment workload needs Sidekiq-level throughput (it could then run on Sidekiq alongside Solid Queue).
