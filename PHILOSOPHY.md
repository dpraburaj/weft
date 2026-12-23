# Weft Philosophy

**Pragmatic Subtraction with Formal Guarantees.**

Weft exists to test a simple thesis: *use strong static types and algebraic effects to eliminate whole classes of bugs and slow, flaky tests — then delete every layer of ceremony, duplicate spec, build-tool complexity, and boilerplate until only plain-English product behavior and clean domain boundaries remain.*

---

## 1. Single Source of Truth — Subtract Redundant Layers

Every duplicated artifact eventually drifts. When two mechanisms describe the same thing, one of them should not exist.

- **E2E tests *are* the specification (`Weft.Behavior` & `Weft.BehaviorUi`).** Instead of maintaining separate Gherkin files, spec DSLs, or Confluence docs alongside tests, normal end-to-end tests emit their own plain-English behavior catalog, live HTTP step traces, Markdown spec, JSON report, and `/_behaviors` portal.
- **Endpoints drive both runtime and API docs (`Weft.Endpoint`, `Weft.Router`, & `Weft.ContractFuzz`).** One typed endpoint declaration wires routing (`Router.implement`), validation, reverse URLs, boundary fuzzing (`ContractFuzz.assertContracts`), and OpenAPI 3.1 / Swagger UI (`Router.toOpenApi` / `/_docs/swagger`).
- **Tables drive both queries and drift checks (`Weft.Sql.TableCodec` & `Weft.Sql.Schema`).** One table definition powers typed SQL queries *and* dialect-aware live SQLite/PostgreSQL schema drift verification (`Schema.verifyAllStrict` / `DbTest.assertSchemaStrict`).

If an abstraction stops pulling its weight, delete it — regardless of sunk cost.

---

## 2. Test Behavior, Not Implementation — Fast *and* Real

Mock-heavy unit tests couple you to internal refactors and miss real wiring bugs. Traditional container-based E2E tests catch real bugs but take minutes to run.

Algebraic effects remove that tradeoff:

- Write **end-to-end HTTP journeys** that verify what users and API clients actually experience (routing, auth, CSRF, transactions, pricing, webhooks, HTML output).
- Run the **exact same E2E scenario** against:
  - **Pure in-memory handlers (`E2E_MODE=pure`)** — zero IO, zero database, deterministic clock & randomness, millisecond feedback.
  - **Real infrastructure handlers (`E2E_MODE=real`)** — real SQLite WAL / PostgreSQL, real migrations, real constraints, real transactions.
  - **Both (`E2E_MODE=both`)** — proving handler parity automatically.
- Because the Flix compiler tracks every effect (`Db`, `Clock`, `Random`, `HttpClient`, `Storage`, `PaymentGateway`), hidden side effects cannot silently leak into pure tests.

---

## 3. Shared Language Across Product, QA, and Engineering

Software fails most often at the handoff between Product Managers, QA, and Engineers — not because people don't care, but because each role looks at a different, out-of-sync artifact.

- **Product Managers** read plain-English behaviors grouped by business area and persona in `/_behaviors` (or exported as Markdown in PRs).
- **QA** sees dual-backend verification badges (`Pure ✓` / `Real ✓`), timings, and expandable *Verified User Journeys* showing every actual HTTP request, status code, and latency.
- **Engineering** owns the executable E2E tests and Swagger/OpenAPI contracts in the same codebase — zero extra docs to keep updated.

---

## 4. Clean Boundaries, Small Cohesive Effects

Keep domain logic independent of vendors, databases, and transport details:

- **Focused bounded-context effects.** Prefer small, single-responsibility domain effects (e.g., `CatalogStore`, `OrderStore`, `InventoryStore`, `PaymentGateway`) over monolithic "god services" or giant repository interfaces.
- **Vendor-agnostic ports with concrete edge adapters.** Core commerce or business logic should depend on canonical domain effects (like `PaymentGateway`), while Stripe, Razorpay, custom HTTP gateways, or sandbox drivers plug in cleanly at the composition edge (`Main.flix` via Flix's native `run { ... } with ...`).
- **Direct-style concurrency.** Lean on Java 21 virtual threads and algebraic effects instead of `async`/`await` function coloring or proxy-based magic annotations.

---

## 5. Zero Ceremony, Maximum Clarity

Optimize for the highest possible ratio of domain intent to mechanical boilerplate:

- **Push cross-cutting plumbing to the entrypoint once.** Backend switching (`pure` vs `real`), recording HTTP steps, CSRF verification, and error formatting belong in one harness or middleware layer — never copy-pasted inside every test or handler.
- **Self-evident naming.** Test names, module names, and routes should explain *what* they verify or do at a glance, without cryptic internal codes.
- **No unnecessary frontend build pipeline.** Prefer server-rendered, type-checked HTML (`Weft.View`) with progressive enhancement (`HTMX`) over duplicating state and types across a separate SPA stack when HTML over the wire is enough.

---

## 6. Prove It Against Real Complexity, Not Toy Demos

A framework's real ergonomics only appear when stressed against messy, production-shaped problems — multi-currency checkout, tax rules, atomic rollbacks, modifiers, RBAC/ACL, 2FA, webhooks, background jobs, and migrations.

Weft is shaped by building real applications first and refining the framework whenever real-world friction exposes a missing primitive or an unnecessary layer.
