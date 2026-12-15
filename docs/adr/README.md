# Architecture Decision Records

An ADR records one significant decision: the problem, what we chose, what we rejected, and what it costs us. ADRs are never edited after acceptance; a changed decision gets a new ADR that supersedes the old one, so the history of our reasoning stays intact.

| # | Title | Status |
|---|---|---|
| [0001](0001-api-key-authentication.md) | API key authentication for merchants | Accepted |
| [0002](0002-uuidv7-primary-keys.md) | UUIDv7 primary keys | Accepted |
| [0003](0003-payment-idempotency.md) | Payment idempotency and references | Accepted |
| [0004](0004-money-representation.md) | Money as integer minor units | Accepted |
| [0005](0005-background-jobs-and-cache.md) | Solid Queue for background jobs, Redis for the shared cache | Accepted (engine set by 0006; corrected 2026-12-15) |
| [0006](0006-valkey-cache-engine.md) | Valkey 9.1 as the cache engine | Accepted |
| [0007](0007-payment-processing.md) | Payment processing and the simulated provider | Accepted |

## Format

Each record uses these sections: **Status** (Proposed, Accepted, Superseded by NNNN), **Context**, **Decision**, **Alternatives considered**, **Consequences**. File names are `NNNN-short-title.md`, numbered in order of decision.
