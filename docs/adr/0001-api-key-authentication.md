# 0001. API key authentication for merchants

- **Status:** Accepted
- **Date:** 2026-12-11

## Context

PayFlow's clients are merchants' backend servers calling a REST API, often from automated jobs with no human present. We need to identify the calling merchant on every request, restrict each merchant to its own data, and let merchants create, rotate and revoke credentials. A leaked credential must be stoppable immediately, because it can initiate payments.

The app runs in Rails API mode with no session or cookie middleware, and there is no merchant-facing dashboard.

## Decision

1. **Merchants authenticate with API keys** sent as `Authorization: Bearer <key>`, parsed with Rails' built-in `authenticate_with_http_token`.
2. **Key format:** `pf_test_` followed by 32 base58 characters from `SecureRandom.base58(32)` (about 187 bits of entropy). The prefix identifies the issuer and mode for humans and for secret scanners; base58 avoids ambiguous characters.
3. **Storage:** only the SHA-256 hex digest of a key is stored, in `api_keys.token_digest` with a unique index. A request's key is hashed and looked up in one indexed query. The full key is returned exactly once, at creation; afterwards only `token_hint` (the last 4 characters) is shown.
4. **Lifecycle:** a merchant may hold several keys, enabling zero-downtime rotation. Revocation sets `revoked_at`; keys are never deleted, preserving the audit trail. `last_used_at` is updated at most once per minute per key.
5. **API keys are the only merchant credential.** There are no merchant passwords.
6. **Authorization:** every merchant-owned record is fetched through the authenticated merchant (`Current.merchant.payments.find(id)`). Records belonging to other merchants return `404 Not Found`, not `403`, so their existence is not revealed.
7. **Registration:** `POST /api/v1/merchants` is the only unauthenticated endpoint. It creates the merchant and returns its first key. It is protected by Rails' built-in `rate_limit`.
8. **Failures** return `401 Unauthorized` with a JSON error body and a `WWW-Authenticate: Bearer` header. Revoked keys, unknown keys and suspended merchants are indistinguishable to the caller.
9. **Mode:** only test keys (`pf_test_`) exist for now, because all payment processing is simulated.

## Alternatives considered

- **JWT.** Stateless verification avoids a database lookup, but a signed token stays valid until expiry unless a denylist is added, which reintroduces the lookup. JWTs suit short-lived user sessions, not long-lived server integrations. Rejected: revocation matters more than saving one indexed query.
- **OAuth2 client credentials.** Short-lived access tokens limit exposure from a leak, and some payment providers (for example M-Pesa's Daraja API) use this flow. It needs a token endpoint plus expiry and refresh handling. Deferred: the client secret would be stored exactly like an API key, so migrating later is straightforward.
- **bcrypt for key storage.** Correct for low-entropy passwords, where slowness defeats guessing. A 187-bit random key cannot be guessed at any hash speed, and bcrypt's per-hash salt would prevent indexed lookup, forcing a scan of every key per request. Rejected.
- **HMAC-SHA256 with a server-side pepper.** Adds protection if the database leaks without the application's secrets, at the cost of another secret to manage and rotate. Deferred; can be adopted later by re-hashing on next use.
- **Email and password login for key management.** Would add a second authentication system to secure, with no dashboard to justify it. Rejected for now.

## Consequences

- **Positive:** simple integration for merchants; revocation takes effect on the next request; a database leak exposes no usable keys; IDOR is prevented structurally by scoped queries rather than by per-action checks.
- **Negative:** one database query per authenticated request, cacheable later if needed. A leaked key is valid until a merchant revokes it.
- **Infrastructure:** `rate_limit` stores counters in the Rails cache. With several ECS tasks, that cache must be shared (Redis/ElastiCache), or each task enforces its own separate limit. This ties into the open background-job and cache decision.
- **Out of scope:** email verification at registration, recovery for a merchant that has lost every key (a support process), and live-mode keys (`pf_live_`).
