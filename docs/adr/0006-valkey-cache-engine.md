# 0006. Valkey 9.1 as the cache engine

- **Status:** Accepted
- **Date:** 2026-12-15
- **Refines:** [0005](0005-background-jobs-and-cache.md), decision 4, which left the engine open

## Context

ADR 0005 gives the shared Rails cache (rate-limit counters across every app container) to a Redis-protocol server: a container in Docker Compose, Amazon ElastiCache in AWS. It deliberately left the engine open: Redis OSS or Valkey.

In 2024 Redis moved from the BSD licence to source-available licences. The Linux Foundation forked the last BSD release as **Valkey**, which keeps the Redis protocol and commands and is backed by AWS, Google and others.

Facts checked on 2026-12-14 against AWS documentation and Docker Hub:

- ElastiCache supports Redis OSS **up to 7.1** and adds no newer Redis versions.
- ElastiCache supports Valkey **9.1**, 9.0, 8.2, 8.1, 8.0 and 7.2.6. Upstream Valkey is at 9.2, which ElastiCache does not offer yet.
- ElastiCache prices Valkey **20% below** Redis OSS for node-based clusters. ElastiCache Serverless prices Valkey 33% below other engines, with a 90% lower minimum storage.
- The official image `valkey/valkey` publishes `9.1` and `9.1-alpine` tags (newest patch 9.1.5).
- Rails' `:redis_cache_store` uses the `redis` gem, which speaks the Redis protocol. No official Rails statement names Valkey, so compatibility is ours to verify.

## Decision

1. **The cache engine is Valkey**, locally and in AWS.
2. **Version 9.1 everywhere:** `valkey/valkey:9.1-alpine` in Docker Compose, ElastiCache for Valkey 9.1 in Milestone 4. We pin the major.minor that ElastiCache supports, not upstream's newest, so local development can't come to rely on features AWS cannot run. This is the same rule as PostgreSQL 18 across native, Compose and RDS.
3. **Rails is unchanged:** the `redis` gem, `:redis_cache_store`, and an environment variable named `REDIS_URL`. The name describes the protocol, not the product.
4. **Compatibility is tested, not assumed:** the rate-limit request specs run against the Valkey container, and Milestone 4 verifies the same against ElastiCache.

## Alternatives considered

- **ElastiCache for Redis OSS 7.1.** Works, and matches the brief's wording literally. Rejected: the engine is frozen on ElastiCache, costs about 20% more, and starts a new project on a version AWS no longer develops.
- **Redis 8 in Compose, Valkey in AWS.** Rejected: running different engines in development and production is exactly the drift version pinning exists to prevent.
- **Redis 8 self-managed on EC2 or ECS in AWS.** Rejected: gives up managed patching, failover and backups to keep a product name, and adds operational work the brief's architecture assigns to a managed service.
- **No separate cache (Solid Cache in PostgreSQL).** Already rejected in ADR 0005.

## Consequences

- **Positive:** the cheaper ElastiCache engine, an actively developed open-source licence, and the same engine and version in every environment. No application code changes.
- **Negative:** the brief and some tutorials say "Redis", so documentation must explain the substitution. Rails does not officially test against Valkey, so a future protocol divergence would surface first in our own specs.
- **Operational:** when ElastiCache adds Valkey 9.2 or later, upgrade the Compose image and the ElastiCache engine together, in one reviewed change.
- **Interview-relevant:** a licence change upstream can change infrastructure choices. Distinguish a component's **role** (shared cache, unchanged) from its **implementation** (engine, swappable because the protocol is stable).
