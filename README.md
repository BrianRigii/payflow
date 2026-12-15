# PayFlow

PayFlow is a payment processing API for merchants: they register, authenticate with API keys, create payments safely under retries, and track each payment's status. It is a portfolio project built to show production-style Rails development and, in later milestones, the Docker, AWS, Terraform and CI/CD work needed to run it reliably.

PayFlow is fictional. No real money moves; payment providers are simulated.

## Status

| Milestone | Scope | Status |
|---|---|---|
| 1. Rails application | Merchant authentication, payments API, tests, architecture docs | Complete |
| 2. Docker | Dockerfile, Docker Compose, Solid Queue worker, Valkey, payment processing | Built; in review |
| 3. AWS and Terraform | VPC, subnets, security groups, reusable modules, remote state | Planned |
| 4. Cloud deployment | ECR, ECS Fargate, ALB, RDS, ElastiCache, Secrets Manager | Planned |
| 5. CI/CD | GitHub Actions: test, build, push to ECR, deploy to ECS | Planned |
| 6. Production readiness | CloudWatch dashboards and alarms, autoscaling, IAM review, DR runbooks | Planned |

## Design highlights

Each decision is recorded as an [Architecture Decision Record](docs/adr/README.md).

- **API keys stored only as SHA-256 digests** ([ADR 0001](docs/adr/0001-api-key-authentication.md)). The raw key is shown once at creation; a database leak exposes no usable keys. Every endpoint requires a key unless it explicitly opts out.
- **Retries can never double-charge** ([ADR 0003](docs/adr/0003-payment-idempotency.md)). `POST /payments` requires an `Idempotency-Key`; a database unique index settles even simultaneous retries. A 10-thread race against PostgreSQL produced exactly one payment.
- **Money as integer minor units** ([ADR 0004](docs/adr/0004-money-representation.md)). `amount_minor: 150000` with `currency: "KES"` is KES 1,500.00. No floats anywhere.
- **Non-enumerable, index-friendly ids** ([ADR 0002](docs/adr/0002-uuidv7-primary-keys.md)). UUIDv7 primary keys from PostgreSQL 18's built-in `uuidv7()`, which also make cursor pagination a single index scan.
- **Rules enforced twice.** Model validations give clear API errors; database constraints (NOT NULL, unique indexes, check constraints, foreign keys) hold even under race conditions and bypassed validations.
- **Tenant isolation by construction.** Every lookup goes through the authenticated merchant, so another merchant's records return `404`, never `403`.

The full picture, with diagrams, is in [docs/architecture.md](docs/architecture.md).

## Tech stack

| Area | Now | Planned |
|---|---|---|
| Language and framework | Ruby 4.0.10, Rails 8.1.4.1 (API mode) | |
| Database | PostgreSQL 18 | Amazon RDS for PostgreSQL |
| Background jobs | | Solid Queue ([ADR 0005](docs/adr/0005-background-jobs-and-cache.md)) |
| Cache | | Valkey 9.1, Redis-compatible (Amazon ElastiCache for Valkey) |
| Tests and quality | RSpec, FactoryBot, RuboCop, Brakeman, bundler-audit | GitHub Actions |
| Infrastructure | | Docker, ECS Fargate, ALB, Terraform |

## Running locally

Ruby runs on your machine; PostgreSQL 18 and Valkey 9.1 run in Docker Compose. Configuration lives in a git-ignored `.env` file, which both Compose and mise read.

### Prerequisites

- [mise](https://mise.jdx.dev/) to install the Ruby version pinned in `.ruby-version`, with `mise activate` set up in your shell
- Docker Engine with the Compose plugin
- The `libpq-dev` and `libyaml-dev` headers for native gems

On Ubuntu:

```bash
sudo apt install libpq-dev libyaml-dev
```

If PostgreSQL is installed natively, stop it so the container can use port 5432: `sudo systemctl disable --now postgresql`.

### Setup

```bash
git clone <repository-url> payflow && cd payflow

# Create .env and replace each "change-me" with a generated password
# (openssl rand -hex 24). .env is git-ignored; never commit it.
cp .env.example .env

# Install Ruby 4.0.10 from .ruby-version. mise asks you to trust the
# project's mise.toml before applying its settings (including loading .env).
mise trust
mise install

# Start PostgreSQL and Valkey and wait until both pass their health checks.
docker compose up -d --wait

# Install gems and create the development and test databases.
bin/setup --skip-server
```

`docker compose down` stops the containers and keeps the database volume. `docker compose down -v` also **deletes all local data**.

### Run the server

```bash
bin/rails server
curl -i http://localhost:3000/up      # 200 OK when the app has booted
```

### Run the production image

The `app` profile builds the production image and runs it the way ECS will: a one-off `migrate` container, then `web` and the Solid Queue `worker`, configured only by environment variables. Stop `bin/rails server` first; both use port 3000.

```bash
docker compose --profile app up -d --build --wait
docker compose --profile app ps -a    # migrate: Exited (0); web: healthy; worker: Up
curl -i http://localhost:3000/up
docker compose --profile app down     # keeps the database volume
```

### Run the checks

```bash
bin/ci                                # everything below, in order
bundle exec rspec                     # 160 examples
bin/rubocop                           # style
bin/brakeman                          # static security analysis
bin/bundler-audit                     # gems with known vulnerabilities
```

## API

Base path: `/api/v1`. Requests and responses are JSON. Authenticate with `Authorization: Bearer <api key>`.

| Method and path | Auth | Purpose |
|---|---|---|
| `POST /merchants` | None (rate-limited, 10/hour/IP) | Register; returns the first API key once |
| `GET /merchant` | API key | Your merchant profile |
| `GET /api_keys` | API key | List your keys (last 4 characters only) |
| `POST /api_keys` | API key | Create a key; the raw key is returned once |
| `DELETE /api_keys/:id` | API key | Revoke a key (refused for your last active key) |
| `POST /payments` | API key + `Idempotency-Key` | Create a payment |
| `GET /payments/:id` | API key | One of your payments |
| `GET /payments` | API key | Your payments, newest first, cursor-paginated |

### Walkthrough

```bash
API=http://localhost:3000/api/v1

# 1. Register. Save the token from the response: it is never shown again.
curl -s -X POST $API/merchants -H 'Content-Type: application/json' \
  -d '{"name": "Duka Supplies", "email": "ops@duka.example"}'

KEY=pf_test_...   # data.api_key.token from the response above

# 2. Create a payment of KES 1,500.00. Generate one Idempotency-Key per
#    payment and reuse it on every retry of that payment.
IDEM=$(uuidgen)
curl -s -X POST $API/payments -H "Authorization: Bearer $KEY" \
  -H 'Content-Type: application/json' -H "Idempotency-Key: $IDEM" \
  -d '{"amount_minor": 150000, "currency": "KES", "merchant_reference": "ORDER-42"}'
# -> 201 Created, status "pending". A worker processes it within seconds
#    (needs the worker running: docker compose --profile app up).

# 3. Retry with the same key (as after a timeout): no second payment.
#    -> 200 OK, header Idempotent-Replayed: true, the same payment

# 4. List payments. Pass meta.next_cursor as starting_after for the next page.
curl -s "$API/payments?limit=25" -H "Authorization: Bearer $KEY"
```

The simulated provider decides by the amount's last two digits: `…51` and `…52` are declined (`insufficient_funds`, `do_not_honor`), `…53` loses the first response and succeeds on retry, `…54` is unavailable twice and then succeeds, `…55` stays unavailable, and any other amount is approved. See [ADR 0007](docs/adr/0007-payment-processing.md).

### Responses

Success responses wrap the resource in `data`; lists add `meta`:

```json
{ "data": [ ... ], "meta": { "has_more": true, "next_cursor": "01a2655f-..." } }
```

Every error has the same shape. Branch on `code`, which is stable; `message` is for humans and may change:

```json
{ "error": { "code": "validation_failed", "message": "The request could not be processed.",
             "details": { "currency": ["is not supported"] } } }
```

| Status | `code` | When |
|---|---|---|
| 400 | `bad_request`, `idempotency_key_missing` | Missing body or `Idempotency-Key` |
| 401 | `unauthorized` | Missing, unknown or revoked key, or suspended merchant (all identical) |
| 404 | `not_found` | Unknown id, or a record belonging to another merchant |
| 422 | `validation_failed`, `idempotency_key_reused`, `last_active_key` | Invalid input or a refused operation |
| 429 | `rate_limited` | Too many registrations from one IP |
| 503 | `service_unavailable` | The database is unreachable; retry after the `Retry-After` seconds |

## Repository guide

| Path | Contents |
|---|---|
| `app/controllers/api/v1/` | Versioned API endpoints |
| `app/controllers/concerns/` | Authentication and error rendering shared by all controllers |
| `app/models/` | Merchants, API keys, payments, and their business rules |
| `app/serializers/` | Explicit allow-lists of the fields each response exposes |
| `spec/` | Model and request specs, FactoryBot factories |
| `docs/architecture.md` | Application architecture, diagrams, data model |
| `docs/adr/` | Architecture Decision Records |
| `Dockerfile` | Multi-stage production image, run as a non-root user |
| `compose.yaml` | Local stack: PostgreSQL and Valkey; the `app` profile adds `migrate`, `web` and `worker` |
| `docker/postgres/init/` | Creates the app's non-superuser database role on first start |
| `.env.example` | Every configuration variable; copy to the git-ignored `.env` |
