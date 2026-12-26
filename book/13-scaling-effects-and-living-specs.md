[← Chapter 12](12-typed-apis-and-contract-fuzzing.md) · [Table of Contents](README.md) · [Next: Chapter 14 →](14-production-and-operations.md)

*Part IV · Architecture at Scale & Production · Chapter 13*

# Scaling to Twenty-Five Effects & Designing a Living Product Journey

> *Every architecture looks clean at three tables. You discover what an architecture is actually made of when you add the fiftieth table and the hundred-and-thirtieth user journey.*

A fair skeptic reading Chapters 03 through 12 might ask: *"Sure, algebraic effects, pure store fakes, and living behaviors feel effortless in a 1,100-line companion project with three domain tables. What breaks when a team builds a real enterprise system?"*

To answer that question with evidence rather than speculation, we built [`examples/ecommerce/`](../examples/ecommerce/) (**Weft Electronics**) inside the same repository: a 58-table, self-hostable commerce platform combining Magento-style catalog/pricing depth (configurable variants, EAV specification facets, paid modifier groups, bundles, grouped products, volume tiers, BOGO cart rules, multi-warehouse inventory transfers, numbered invoices, and credit memos) with Shopify-style merchant ergonomics (multi-currency store views, international duty markets, selling-plan subscriptions, abandoned-cart recovery, store credit, dynamic customer segments, blog/CMS, TOTP 2FA, module ACLs, GraphQL, JWT REST APIs, and `Weft.Admin`).

Pushing the architecture past fifty tables exposed **three concrete scaling thresholds**—and taught us the exact patterns that keep compilation instant, tests under seven seconds, and `/_behaviors` readable as a coherent product book.

---

## 1. Twenty-Four Cohesive Effects & Constant-Time Router Composition

When a codebase grows from three tables to fifty-eight, two opposite temptations appear:

1. **The "God Effect" Temptation:** Dumping 200 operations onto one `eff CommerceStore` so nobody has to think about boundaries. Within months, every route carries `\ CommerceStore`, destroying the principle of least privilege: a newsletter signup handler has the same static capabilities as a credit-memo refund handler.
2. **The Unbounded Pipeline Temptation:** Merging thirty feature routers and fifteen middlewares in one 90-line unannotated `|>` expression, forcing the compiler's Boolean effect-unification solver to juggle dozens of open row variables simultaneously.

Look at how [`examples/ecommerce/src/App.flix`](../examples/ecommerce/src/App.flix) avoids both extremes.

### Decompose Effects Along Bounded Contexts

Instead of one monolithic repository, `examples/ecommerce` defines **24 focused domain effects**, each owning 4–10 cohesive operations over a single bounded context (`CatalogStore`, `InventoryStore`, `CollectionStore`, `ReviewStore`, `ShippingTaxStore`, `StoreSettingsStore`, `CartStore`, `UserStore`, `OrderStore`, `ReturnStore`, `DraftOrderStore`, `AnalyticsStore`, `WebhookStore`, `PricingRuleStore`, `StoreViewStore`, `ProductExtrasStore`, `SalesDocStore`, `AdminSecurityStore`, `ModifierStore`, `StoreCreditAndSegmentStore`, `PostPurchaseStore`, `TransferAndMetaStore`, `SubscriptionStore`, `ContentAndAccessStore`), plus `PaymentGateway` at the payment adapter edge.

Any individual route handler still declares *only* the two or three effects it touches:

```flix
// A newsletter route cannot touch OrderStore, AdminSecurityStore, or PaymentGateway
def subscribeHandler(): Response \ {Req, HttpError, ContentAndAccessStore}
```

At the top of `App.flix`, a single `type alias DomainEffects = { ... }` names the union once for the outer composition root.

### Seal Intermediate Router Groups by Security Profile

In `ShopApp.buildWithBaseUrl`, thirty feature route sets do not merge into one giant unannotated pipe. They merge in **four concrete groups** organized by authentication and CSRF profile:

1. **`publicReadRouter`** — Public storefront, catalog, SEO, blog, CMS, and setup reads wrapped in `OptionalAuth.session(...)`.
2. **`storeMutRouter` & `authMutRouter`** — Browser HTMX and form mutations wrapped in `Csrf.routeMiddleware(...)` (plus `RateLimiter` on authentication and 2FA endpoints).
3. **`memberAndApiRouter`** — Signed-in customer account/subscription routes (`Auth.sessionOrRedirect`), checkout, and the JWT-authenticated Admin REST API.
4. **`fullRouter`** — Combines the concrete groups with `/healthz`, `/metrics`, `/graphql`, `/webhooks/payments/:provider`, `Weft.Admin` (`/admin/console`), and `/admin`:

```flix
let fullRouter: Router[{Req, HttpError, Session, Random, Clock, Cache, RateLimiter, Metrics, StaticStore} + DomainEffects] =
    Router.empty()
        |> Router.merge(infraAndPublicRouter)
        |> Router.merge(memberAndApiRouter)
        |> Router.merge(AdminFeature.consoleRoutes(csrfCfg))
        |> Router.scope("/admin", adminRouter);
```

> [!TIP]
> **Why Concrete Group Boundaries Keep Effect Inference $\mathcal{O}(1)$**
> Boolean unification over open polymorphic effect rows (`ef1 + ef2 - Auth + Session ...`) can grow super-linearly if dozens of polymorphic middleware transformations remain unresolved inside a single expression.
>
> Giving your 3–4 middleware-profile groups concrete `Router[{...}]` annotations acts as a **firewall for type inference**: Flix solves each 6-route group to a closed set of effects in microseconds, and merging four closed sets into `fullRouter` is simple set union. Even with 24 domain effects and 58 table codecs, `examples/ecommerce` type-checks from scratch in a few seconds.

---

## 2. When to Retire Pure Store Fakes for `<2ms` PostgreSQL Rollback Sessions

In **Weft Desk** (`book/app/`), maintaining `Catalog.runPure`, `Accounts.runPure`, and `Checkout.runPure` took ~140 lines of code and gave us `Pure ✓` + `Real ✓` dual-mode execution with zero external processes.

Should you write 24 `runPure` handlers for a 58-table PostgreSQL commerce platform?

> [!IMPORTANT]
> **The Engineering Crossover Point: Dual-Mode vs. `BehaviorRunner.makeReal`**
> Always judge an abstraction by whether it **subtracts** maintenance or **multiplies** it:
>
> - **Keep Dual-Mode (`BehaviorRunner.make(runPure, runReal)`)** when your domain stores have simple collection semantics (1–8 tables, key/slug lookups, state machines) or when your primary logic lives in HTTP orchestration, codecs, and external API adapters. Pure mode runs hundreds of scenarios in milliseconds with zero disk I/O.
> - **Switch to Real-Database Rollback Sessions (`BehaviorRunner.makeReal` + `DbTest.withPostgresRollbackSession`)** once your domain queries lean heavily on **relational engine semantics**: PostgreSQL CTEs, `RANK() OVER (...)` window analytics, hierarchical category rollups, EAV facet intersections, and 15-table transactional joins. Re-implementing SQL window functions and complex joins by hand in Flix `List` pipelines violates Single Source of Truth—you end up debugging discrepancies in your test fake rather than bugs in your product.

How does `examples/ecommerce` run **150 full-stack tests (139 living behaviors) against real PostgreSQL in 6.7 seconds** without pure store fakes?

Open [`examples/ecommerce/test/Support/DbHarness.flix`](../examples/ecommerce/test/Support/DbHarness.flix):

```flix
pub def withTestEnvDrain(f: (PostgresDb, DrainState, App[IO]) -> Unit \ {IO, Assert}): Unit \ {IO, Assert} =
    DbTest.withPostgresRollbackSession("ecommerce-seeded", setupSeededTemplate, (db, session) -> {
        let drainState = Health.makeDrainState();
        let app = ShopApp.buildWithBaseUrl(Fixtures.testSecret(), 1000, Fixtures.testBaseUrl());
        let wired = wireRollbackTestApp(db, session, drainState, Fixtures.defaultStaticAssets(), app);
        f(db, drainState, wired)
    })
```

Look at the three pieces working together in `wireRollbackTestApp`:

1. **One-time template initialization, zero Docker mandatory:** `Weft.DbTest` connects to `TEST_DATABASE_URL` if set (0 ms startup in CI), or automatically boots an ephemeral local PostgreSQL server tuned with `fsync=off`. It runs all 58 table migrations and demo seed data **once** into a template database.
2. **Sub-2ms cleanup via `Postgres.runOnRollbackSession(session)`:** Instead of cloning databases or running `TRUNCATE` across 58 tables after every test, each test checks out a pooled connection inside an uncommitted outer transaction. Every application call to `Db.transactionHttp` inside `OrderStore` becomes a nested SQL `SAVEPOINT` (Chapter 08). When the test finishes, a single `ROLLBACK` discards every inserted order, adjusted stock count, and mutated setting in **under two milliseconds**.
3. **Pure mocks strictly at external I/O edges:** Notice algebraic effects are *still* doing heavy lifting. `SandboxDriver.runGateway` mocks Stripe/Razorpay, `Storage.runInMemory` mocks S3 object uploads, `StaticStore.runPureWith` serves static assets from memory, and `DbTest.drainJobsRecordingPostgresWith` captures emails and outbound webhooks without opening external sockets. **100% of internal domain logic and PostgreSQL SQL runs for real; 0% of external network flakiness enters the suite.**

---

## 3. Information Architecture for Living Specifications: From Test Dump to Product Walkthrough

Here is a lesson we learned the hard way when `examples/ecommerce` crossed one hundred living behaviors.

If thirty test files name their `area` strings casually after technical folders—`"Admin Console"`, `"Admin Security, Ops & REST API"`, `"Cart, Pricing & Promotions"`, `"Customer Accounts & Downloads"`—what happens when a new product manager or engineer opens `/_behaviors`?

Because `Weft.Behavior.loadAll` sorts records deterministically by `(area, title)`, **"Admin Console"** and **"Admin Security"** land at the very top of the page. Before the reader even knows how a blank store is initialized, how a product is published, or how a cart works, they are reading about TOTP 2FA challenges and catalog-manager `403` guards. Meanwhile, *"Fresh store runs first-time setup wizard"* sits buried halfway down the page under *"Customer Accounts & Downloads"*.

**An executable specification only doubles as an onboarding guide when it is organised by the natural dependency DAG of the product domain.**

Look at the 14-phase product journey in `examples/ecommerce`:

```mermaid
flowchart LR
    P01["01 Store Launch & Setup"] --> P02["02 Catalog & Inventory"]
    P02 --> P03["03 Content, Search & SEO"]
    P02 --> P04["04 Discovery & Browsing"]
    P04 --> P05["05 Cart & Configuration"]
    P05 --> P06["06 Customer Accounts"]
    P06 --> P07["07 Pricing & Promotions"]
    P07 --> P08["08 Shipping & Tax"]
    P08 --> P09["09 Checkout & Payments"]
    P09 --> P10["10 Fulfillment & Returns"]
    P10 --> P11["11 Subscriptions & CRM"]
    P10 --> P12["12 Analytics & Operations"]
    P12 --> P13["13 Admin Access & Console"]
    P12 --> P14["14 APIs & Webhooks"]
```

Follow five product-design principles whenever your behavior suite grows beyond a dozen scenarios:

### 1. Zero-Padded Hierarchical Numbering (`01`, `01.01`, …, `14.13`)
Prefix every phase (`"01 Store Launch & Setup"`) and every behavior title (`"01.01 Initialize a blank store via the setup wizard and lock /setup"`) with two-digit zero-padded numbers. Lexicographical sorting by `(area, title)` then produces the **exact** intended reading sequence across `/_behaviors`, the left navigation sidebar, area/persona/search filters, `/_behaviors/spec.md`, and `/_behaviors/report.json`. Keep phase names concise (`<= 25` characters) so they fit cleanly in the 252px portal sidebar without ellipsis truncation.

### 2. Foundations Before Dependents, With Explicit Cross-References
Never reference a concept before introducing it. In `examples/ecommerce`:
- Store views and FX rates appear in `01.05` *before* multi-currency EUR checkout in `09.04 (builds on 01.05, 09.01)`.
- Store credit grants and checkout redemption appear in `07.12` *before* return refunds to store credit in `10.13 (builds on 07.12, 10.12)` and variant exchange credits in `10.14 (builds on 07.12, 10.12)`.

Adding concise parenthetical edges—`(builds on 07.12)`, `(extends 09.01)`, `(validates 05.01)`, `(protects 06.01)`—turns the portal's search box into a live dependency explorer: searching `?q=07.12` surfaces `07.12` alongside every downstream workflow that depends on store credit.

### 3. Within Every Phase: Happy Path → Alternatives → Guards & Failures
Within `09 Checkout & Payments`, a reader first encounters standard guest card checkout and order tracking (`09.01`), then distinct billing/shipping addresses, digital shipping waivers, EUR conversion, cross-border import duty, tipping, abandoned-cart recovery, B2B draft orders, and async capture/webhooks (`09.02`–`09.11`), and finally idempotency protection (`09.12`), declined-card atomic rollback (`09.13`), and concurrent stock depletion `409` (`09.14`). Primary intent always comes before boundary pathology.

### 4. Maintain a Crisp Persona Vocabulary
Avoid accidental persona drift (`"Admin"` in one file, `"Merchant Admin"` in another, `"Store Owner"` in a third), which fragments the portal's **Personas** filter. Standardize on the true actors of your domain—for example: `Admin`, `Shopper`, `Customer`, `Guest`, `API Client`, `Crawler`, and `Operator`.

### 5. Reading Order Must Never Become Execution Coupling
Numbering `01.01` before `02.01` is purely for **human comprehension**. In code, `testAdminCreatesProductCategory` (`02.01`) and `testGuestCompletesCheckout` (`09.01`) remain 100% independent `@Test` functions that run in any order (or in parallel) inside their own isolated rollback sessions. Never pass mutable state from test `01.01` into test `01.02`.

---

### What We Learned at Scale
- **24 small bounded-context effects** + **3–4 concrete router groups** scale compile-time capability safety to 58+ tables without slowing type inference.
- **`DbTest.withPostgresRollbackSession`** + pure external edge handlers run 150 real PostgreSQL E2E tests in ~6.7 seconds without hand-maintaining SQL window-query fakes.
- **Hierarchical lifecycle numbering + DAG cross-references** turn 139 tests into a self-verifying product onboarding manual.

One final step remains: taking our verified application into production and operating it with zero dropped requests.

---

[← Chapter 12](12-typed-apis-and-contract-fuzzing.md) · [Table of Contents](README.md) · [Next: Chapter 14 →](14-production-and-operations.md)
