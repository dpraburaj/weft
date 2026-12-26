[Table of Contents](README.md) · [Next: Chapter 02 →](02-just-enough-flix.md)

*Part 0 · Foundations · Chapter 01*

# One Truth, Small Effects, Real Tests

> *Simplicity is not the absence of capability. It is the absence of redundant representations of the same fact.*

Trace the life of a single four-field concept—say, a product with a URL slug, a title, a price in cents, and an inventory count—through a mature production web codebase.

Before a customer ever sees that product on a page, an engineer usually writes it down seven times:

1. **In a database migration**, as `CREATE TABLE products (...)` with column types and `NOT NULL` constraints.
2. **In an ORM entity or row mapper**, repeating every column name and nullability rule in host-language annotations.
3. **In a JSON request DTO**, adding deserialization tags and validation rules for API callers.
4. **In an HTML form handler**, parsing string inputs and assembling per-field error messages when a staff member leaves a box blank.
5. **In an OpenAPI specification**, maintaining YAML schemas so client teams know what the endpoint accepts and returns.
6. **In mock-based unit tests**, configuring stubbed repositories to return canned objects when `productRepo.save(...)` is called with expected arguments.
7. **In product and QA documentation**—a Confluence page, a ticket checklist, or a Gherkin `.feature` file describing what a merchant or shopper is supposed to experience.

None of these seven artifacts were invented by careless engineers. Each one was introduced to solve a real problem. Yet the moment a domain concept lives in $N$ separate representations, you pay an $\mathcal{O}(N^2)$ **synchronization tax**. Rename `price` to `price_cents` or tighten a minimum-price rule from zero to one dollar, and six other descriptions silently begin to drift.

Worst of all, the seams *between* those seven descriptions are exactly where production outages hide:
- The ORM entity expects a `BOOLEAN`, while an older SQLite migration created a nullable `TEXT` column.
- The HTML form enforces a minimum price of `100` cents, while the JSON API accepts `-500`.
- The mocked unit tests pass in twelve milliseconds because the mock happily returns `Ok(order)`, unaware that in real SQL a declined credit card leaves ten units of deducted inventory stranded in a committed row.
- The product specification says uninitialized stores lock `/setup` after the founder creates an account, while the route table quietly still accepts `POST /setup` from anyone who knows the URL.

This book is about building web software without that synchronization tax. We will use **Flix**—a functional and imperative programming language on the JVM with first-class **algebraic effects**—and **Weft**, a web framework built around two modern runtime realities: **compile-time effect rows** and **JDK 21 virtual threads**.

Even if your day job stays in Rust, Go, Kotlin, TypeScript, or Elixir, the architectural ideas in these fourteen chapters transfer directly. What Flix gives us is a type checker strict enough to turn good architectural intentions into mechanical guarantees.

---

## 1. Ambient Authority: Why Mainstream Codebases Drift Toward Mocks

Why do conventional web stacks require dependency-injection containers, reflection proxies, and elaborate mocking libraries in the first place?

The root cause is **ambient authority over side effects**. In Java, Go, Python, TypeScript, C#, and Rust, any ordinary function may read the system clock, generate random bytes, open a TCP socket, read environment variables, or query a global connection pool without declaring that fact in its type signature. Take a seemingly innocent function signature:

```text
computeTotals(cart: Cart, promoCode: String) -> PricingSummary
```

In almost every mainstream language, that signature makes a promise about *data* (`Cart` and `String` go in; `PricingSummary` comes out) and makes **zero promises about behavior**. Six months into a deadline crunch, nothing in the compiler stops a well-meaning developer from querying a promotional feature flag over HTTP or logging an analytics event inside `computeTotals`. Once one hidden side effect slips in, every caller of `computeTotals` transitively inherits a network or database dependency. Soon, testing a ten-line discount rule requires booting a test container or wiring three layers of mock interfaces.

### The Async Coloring Tax

Ambient I/O creates a second tax in high-concurrency servers. Because traditional OS threads consume ~1 MB of stack memory and block expensive kernel resources while waiting on sockets, languages without lightweight runtime fibers split the world into two incompatible colors of functions: synchronous (`T`) and asynchronous (`Promise<T>`, `Future<Output = T>`, `suspend`). One database read deep in a helper forces `async` and `await` up through thirty call sites, duplicating standard library combinators and complicating transaction boundaries.

### Changing Both Axes at Once

Flix and JDK 21 remove both taxes simultaneously:

```mermaid
flowchart TD
    subgraph Traditional["Ambient IO + Colored Async"]
        A1["Unrestricted Side Effects in Any Function"] --> A2["Runtime DI Graphs & Reflection Mocks"]
        A1 --> A3["async / await Function Coloring"]
        A2 --> A4["Fast Fake Unit Tests OR Slow Container Suites"]
    end
    subgraph WeftStack["Algebraic Effects + Virtual Threads"]
        B1["Capabilities Tracked in Effect Rows"] --> B2["Compile-Time Handler Composition"]
        B3["JDK 21 Virtual Threads on Undertow"] --> B4["Direct-Style Code Without Blocking OS Threads"]
        B2 --> B5["Identical HTTP Suite Runs Pure (<5ms) & Real SQL"]
    end
```

1. **Direct-style concurrency via JDK 21 virtual threads.** Every HTTP request arriving at Weft's Undertow server executes on its own lightweight virtual thread. When a JDBC query or outbound HTTP call waits on network bytes, the JVM parks the virtual thread in a few hundred bytes of heap and frees the carrier OS thread automatically. You write ordinary, sequential functions—`let user = UserStore.findById(id)`—with high throughput and no `async`/`await` ceremony.
2. **Capabilities instead of ambient `IO`.** In Flix, a function with no effect annotation (`def computeTotals(...): PricingSummary`) is **mathematically pure**. The compiler forbids it from reading the clock, generating random numbers, or touching a database. If a function needs capabilities, it names them explicitly after a backslash:

```flix
def placeCheckoutHandler(): Response \ {Req, HttpError, Session, CatalogStore, OrderStore}
```

Read that signature as an architectural contract verified on every compile. `placeCheckoutHandler` can inspect the incoming HTTP request (`Req`), short-circuit with an HTTP error (`HttpError`), read or clear session keys (`Session`), look up products (`CatalogStore`), and place an order (`OrderStore`). It **cannot** touch raw SQL (`Db`), send emails directly (`Mailer`), open raw files (`IO`), or bypass `OrderStore` to talk to Stripe.

> [!NOTE]
> **Effects Are Not Monads in Disguise**
> If you have seen Haskell's monad transformers (`ReaderT Env (ExceptT AppErr (StateT s IO)) a`), algebraic effects solve the same problem without the rigid layer cake. Effect rows in Flix are **unordered sets** (`{Req, Session, CatalogStore}` equals `{CatalogStore, Req, Session}`). Two functions that use overlapping subsets of effects compose directly by ordinary function call; the compiler simply takes the set union of their effects.

---

## 2. Pragmatic Subtraction: Collapsing Seven Artifacts into Three

Once capabilities are explicit values and types, we can apply a ruthless design heuristic across the entire web stack:

**Whenever two artifacts in your repository describe the same boundary, delete one and derive it mechanically from the other.**

Look back at our seven product representations from the opening page. In a Weft application, four of them disappear completely, leaving three executable sources of truth:

| Boundary | Redundant Artifacts Deleted | Single Executable Truth in Weft |
|---|---|---|
| **1. Wire & Form Contracts** | Separate JSON DTOs, form parsers, hand-edited OpenAPI YAML, and manual fuzz inputs | **`Weft.Codec[a]`** + **`Weft.Endpoint[req, res]`** — one value decodes JSON, decodes/encodes HTML forms, renders `FormView` inputs with inline `422` errors, emits OpenAPI 3.1 (`/_docs/swagger`), and synthesizes valid/invalid `ContractFuzz` payloads. |
| **2. Relational Schema** | Separate ORM models, hand-written column mappers, dialect forks, and ad-hoc schema checks | **`Weft.Sql.TableCodec[row]`** — one value drives typed `Weft.Sql.*` queries, generates portable SQLite and PostgreSQL migrations, powers `Weft.Admin` panels, and verifies two-way live database parity (`DbTest.assertSchemaStrict`). |
| **3. Product Specification** | Separate Gherkin DSLs, outdated QA spreadsheets, and mocked controller tests | **`Weft.BehaviorRunner`** — standard `@Test` HTTP journeys run against pure and real backends and publish an interactive specification portal (`/_behaviors`), PR-diffable Markdown (`/_behaviors/spec.md`), and JSON reports. |

> [!IMPORTANT]
> **Why Not Collapse `Codec` and `TableCodec` into One Mega-Model?**
> Frameworks like Rails ActiveRecord or exposed ORM entities try to collapse wire contracts and database rows into a single class. Experience teaches that *that* subtraction goes one step too far: your public JSON/form contract (`ProductInput`) and your internal persistence row (`Product` with `id`, `active`, audit timestamps, or internal cost columns) evolve on different schedules. Exposing storage rows directly on the wire causes mass-assignment vulnerabilities and breaks API clients whenever you refactor a table. Keeping **wire codecs** (`Codec`) and **storage codecs** (`TableCodec`) distinct—while making each the *sole* authority for its own boundary—is the clean cut.

---

## 3. Dissolving the Speed-vs-Fidelity Testing Dilemma

Every engineering team eventually confronts the testing triangle:

- **Mocked unit tests** are fast (milliseconds) and deterministic, so developers run them constantly. Unfortunately, mocks encode *your assumptions* about how collaborators behave. If your mock `OrderRepo` doesn't enforce a `UNIQUE` index on `order_number`, or your mock `Session` doesn't rotate its CSRF token on login, your unit tests pass while production breaks.
- **Real-infrastructure end-to-end tests** test the true seams—routing, middleware order, cookie signing, CSRF headers, SQL migrations, transactions, and HTML escaping. Traditionally, they require booting HTTP servers, Docker containers, and table-truncation scripts, slowing a 150-test suite to several minutes. Once a suite crosses thirty seconds, engineers stop running it before every commit.

Algebraic effects dissolve that dilemma because **an entire Weft web application (`App[AppEffects]`) is a pure value of type `Request -> Response \ AppEffects`**.

There is no hidden singleton state, no port binding inside `DeskApp.build`, and no `IO` effect anywhere in your routes or middlewares. That gives you two complementary execution modes for the **exact same multi-request HTTP test**:

1. **Pure In-Memory Mode (`E2E_MODE=pure`):** We peel off domain effects (`Catalog.runPure`, `Checkout.runPure`) with region-scoped in-memory `Ref`s and peel off web infrastructure (`SessionStore`, `RateLimiter`, `Metrics`, `Tracing`, `Random`, `Clock`) in a single call to `TestEffects.runWebInfra`. The entire HTTP router, cookie signer, CSRF middleware, form decoder, and HTML renderer run in memory in **fractions of a millisecond per request**.
2. **Real Database Mode (`E2E_MODE=real`):** We peel off the exact same `App[AppEffects]` against a real SQLite WAL pool (`DbTest.withTempWalDb`) or a real PostgreSQL connection wrapped in a nested-savepoint rollback session (`DbTest.withPostgresRollbackSession`). Every migration, foreign key, unique index, and transaction rollback executes against the real database engine—and cleans up in **under two milliseconds**.

In **Weft Desk** ([`book/app/`](app/)), our entire nine-test suite—running every user journey across *both* Pure and Real SQLite WAL backends, verifying strict two-way schema parity, draining the transactional outbox, and generatively fuzzing every REST endpoint—completes in **~0.8 seconds**. In **Weft Electronics** ([`examples/ecommerce/`](../examples/ecommerce/)), 150 tests (139 living behaviors) execute against live PostgreSQL across 58 tables in **~6.7 seconds**.

---

## 4. How This Book Works: Two Real Codebases, One Arc

Ideas in software architecture only prove their worth against stateful, messy details: partial form failures, CSRF token rotation across login redirects, concurrent stock depletion, declined credit cards mid-transaction, tampered webhook signatures, dual-write race conditions, and zero-downtime process draining.

Throughout Chapters 03 to 14, we follow two real, compiled codebases in this repository:

- **Primary Spine — *Weft Desk* ([`book/app/`](app/)):** A ~1,100-line multi-slice hardware storefront and backoffice built specifically for this book. It is small enough to read cover-to-cover in an afternoon, yet complete enough to run a self-locking `/setup` wizard, HTMX catalog filtering, inline `422` form validation, volume + coupon pricing, atomic checkout with idempotency and declined-card rollbacks, HMAC-verified webhooks, a transactional outbox worker, a `Weft.Admin` console, a JWT REST API with Swagger UI, and a five-phase Living Behavior specification. Every code anchor in `book/app/` is compiled and tested in CI on every commit.
- **Scale Reference — *Weft Electronics* ([`examples/ecommerce/`](../examples/ecommerce/)):** When a chapter introduces a pattern in miniature—such as `PaymentGateway`, `Weft.Admin` action modals, router grouping, or living behavior organisation—we also inspect how that exact pattern scales to 58 PostgreSQL tables, five payment drivers (`Stripe`, `Razorpay`, `Generic HTTP`, `Manual`, `Sandbox`), and 139 living behaviors (`01.01` through `14.13`).

### What We Subtracted
- **Ambient `IO`** in domain and HTTP handlers, replaced by explicit capability sets.
- **`async`/`await` coloring**, replaced by direct-style functions running on JDK 21 virtual threads.
- **Duplicate wire, schema, and specification artifacts**, replaced by `Codec`, `TableCodec`, and `BehaviorRunner`.

Before we design our first vertical slice in Chapter 03, Chapter 02 will give you complete fluency in the six Flix language constructs that make all of this tick.

---

[Table of Contents](README.md) · [Next: Chapter 02 →](02-just-enough-flix.md)
