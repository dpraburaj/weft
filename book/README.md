# Zero to Production with Flix & Weft

**A First-Principles Engineering Book on Algebraic Effects, Virtual Threads & Living Specifications**

> *Complexity in web software rarely comes from the business domain itself. It comes from maintaining five drifted descriptions of the same boundary—and trusting tests that never touch the real seams.*

---

## Preface

Most web frameworks teach you new syntax for an architecture you already know. This book explores a genuinely different point in the software design space—one made possible by combining **Flix's compile-time algebraic effects** with **JDK 21 virtual threads**.

When every capability a function exercises—reading an HTTP request, querying a catalog, reserving inventory, charging a payment gateway, rotating a session, enqueueing an outbox job, or checking the wall clock—is tracked explicitly in its type signature, three long-standing compromises in web engineering disappear:

1. **Architecture stops relying on honour systems.** Your HTTP application (`App[AppEffects]`) never imports `Db`, `HttpClient`, or `IO`. If a route handler tries to sneak a raw SQL query or socket call past a domain boundary, the program does not compile.
2. **Fast tests and real tests become the same suite.** Because capabilities are handled at the outer edge via `run { ... } with ...`, the exact same multi-request HTTP user journey runs purely in memory in milliseconds *and* against real SQLite WAL or PostgreSQL savepoint rollback sessions.
3. **Code, API schemas, and product specifications stop drifting.** One `Codec` drives JSON APIs, HTML `FormView`s with inline `422` errors, OpenAPI 3.1 (`/_docs/swagger`), and generative `ContractFuzz` tests. One `TableCodec` drives SQL queries, portable migrations, `Weft.Admin` panels, and strict live schema checks. And every E2E test automatically publishes a human-readable product walkthrough at `/_behaviors`.

### Who Should Read This Book

This book is written for working backend and full-stack engineers coming from Rust, Go, Kotlin, Java, TypeScript, Elixir, Ruby, or Python. **No prior Flix experience is assumed**—Chapter 02 builds every language construct we use from first principles, including what happens under the hood with regions and delimited continuations.

Even if your weekday codebase stays in another language, the design patterns here—capability boundaries, parse-don't-validate codecs, integer-cent functional cores, savepoint-ordered checkout transactions, raw-byte constant-time webhook verification, SQL transactional outboxes, and dependency-ordered living specifications—apply anywhere serious web software is built.

### Two Real Codebases, Verified on Every Commit

Every chapter in this book is grounded in real, compiled Flix (`0.82.3`) and Weft (`v0.35.0`) code living right beside the prose:

- **Companion Spine — *Weft Desk* ([`book/app/`](app/)):** A ~1,100-line vertical-slice storefront, outbox worker, `Weft.Admin` console, and JWT REST API built chapter by chapter across Parts I–III and tested in CI by [`tools/verify-book.sh`](../tools/verify-book.sh).
- **Scale Reference — *Weft Electronics* ([`examples/ecommerce/`](../examples/ecommerce/)):** A 58-table, 24-effect production-grade commerce engine with five payment drivers and **139 living behaviors** organised into a 14-phase product journey (`01.01` through `14.13`), running 150 live PostgreSQL tests in ~6.7 seconds.

Looking for a quick single-file API recipe instead of a cover-to-cover book? See the **[9-Guide Handbook](../docs/guides.html)**.

---

## Table of Contents

### Part 0 · Foundations: The Case for Effect-Typed Web Systems
- **[01 · One Truth, Small Effects, Real Tests](01-one-truth-small-effects.md)** — Why software systems decay through duplicated representations, why ambient `IO` and `async`/`await` force mocks and ceremony, and how algebraic effects + virtual threads reshape web architecture.
- **[02 · Just Enough Flix for Systems & Web Engineers](02-just-enough-flix.md)** — Structural records, exhaustive sum types, curried arity-checked pipelines (`|>`), lexically scoped mutable regions (`region rc`), and demystifying algebraic effects (`eff`) and resumptions (`k`).

### Part I · The First Vertical Slice: Boundaries, Hypermedia & Persistence
- **[03 · Vertical Slices, Capability Boundaries & Zero-IO Tests](03-vertical-slices-and-domain-effects.md)** — Organising by feature slice rather than technical layer, designing deep domain effects (`CatalogStore`) before touching SQL, and running full HTTP pipelines in memory in under five milliseconds.
- **[04 · Hypermedia Without Ceremony: Views, HTMX & Unified Codecs](04-views-htmx-and-forms.md)** — HTML as an XSS-safe algebraic data type (`Weft.View`), progressive fragment swaps (`Htmx.pageOrFragment`), and how one `Codec` drives forms, inline `422` `FormView` recovery, JSON, and OpenAPI.
- **[05 · Single-Truth Persistence & Living Specifications](05-persistence-and-living-behaviors.md)** — Eliminating schema drift with `TableCodec` and `DbTest.assertSchemaStrict`, dialect-portable SQLite WAL and PostgreSQL migrations, virtual-thread `bridgePureApp` parity, and authoring `/_behaviors`.

### Part II · Identity, State & Money: Security, Invariants & Transactional Integrity
- **[06 · Day-Zero Bootstrap, Sessions, Auth & Fixation Defense](06-setup-sessions-and-auth.md)** — Self-locking `/setup` state machines, adaptive PBKDF2 cost tuning, why login must rotate both session IDs and CSRF tokens, and encoding `OptionalAuth` vs. `Auth` in types.
- **[07 · Functional Core, Effectful Shell: Pricing & HTTP Guards](07-carts-pricing-and-guards.md)** — Keeping financial arithmetic pure (`\ {}`) in integer cents and basis points, untrusted client inputs, and exact `400` / `401` / `403` / `404` / `409` / `422` boundary semantics.
- **[08 · Atomic Checkout, Idempotency & Pluggable Payment Effects](08-atomic-checkout-and-payments.md)** — Hexagonal ports without DI boilerplate (`eff PaymentGateway`), ordering stock reservation before gateway charges inside savepoint-backed `Db.transactionHttp`, idempotency keys, and declined-card rollbacks.
- **[09 · Asynchronous Truth: Signed Webhooks & Reconciliation](09-webhooks-and-reconciliation.md)** — Constant-time HMAC verification over raw wire bytes, why stateless endpoints belong outside cookie CSRF, timestamped replay windows, and idempotent multi-provider reconciliation.

### Part III · Async Work, Backoffice & Contracts: Outbox Reliability, Operator Tooling & Fuzzing
- **[10 · The Dual-Write Fallacy & the Transactional Outbox](10-outbox-workers-and-cron.md)** — Why external queues lose or race messages across commits, enqueueing jobs atomically in SQL (`JobQueue.dispatchUnique`), `SKIP LOCKED` worker leases, `Scheduler` cron tasks, and `<50ms` deterministic outbox tests.
- **[11 · Operator Tooling Without Backdoors: `Weft.Admin`](11-admin-console.md)** — Why raw database GUIs corrupt domain invariants, choosing `TableResource` vs. domain-effect `Resource`, typed `Action.withForm` fulfillment modals, formula-safe CSVs, and `Ops` panels.
- **[12 · Executable API Contracts, OpenAPI 3.1 & Generative Fuzzing](12-typed-apis-and-contract-fuzzing.md)** — Serving Bearer-JWT REST APIs over the same domain effects as HTML, deriving `/_docs/swagger` without YAML drift, and property-testing codec laws and endpoints with `ContractFuzz`.

### Part IV · Architecture at Scale & Production: Scaling Laws & Operational Craft
- **[13 · Scaling to Twenty-Five Effects & Designing a Living Product Journey](13-scaling-effects-and-living-specs.md)** — Keeping Flix effect inference *O*(1) across 24+ bounded-context stores, when to trade pure fakes for `<2ms` PostgreSQL savepoint rollback sessions, and organising 139 behaviors into a 14-phase dependency DAG.
- **[14 · Production Readiness & Zero-Downtime Operations](14-production-and-operations.md)** — Accumulating `Env` + `Validate` startup guards, pool lifetime discipline, `/healthz` liveness vs. draining `/readyz` readiness, bounded Prometheus cardinality, W3C tracing, and reverse-dependency shutdown.

---

## Verifying Everything Locally

Every Markdown chapter in [`book/`](./) and every line of Flix in [`book/app/`](app/) can be verified in one command from the repository root (plus an optional local HTML preview in `build/book-html/`):

```bash
./tools/verify-book.sh
python3 tools/build-book.py   # optional local HTML preview in build/book-html/
```
