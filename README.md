# Weft

<p align="left">
  <img src="docs/mascot.png" alt="Weft weaverbird mascot" width="128">
</p>

> [!WARNING]
> **Early Alpha / Experimental Playground:** Weft is an alpha framework for exploring web development with algebraic effects in Flix. APIs will break without notice and it is **not intended for production use**.

A **full-featured, batteries-included web framework** for **Flix (0.82.3+)** built around **algebraic effects**, **effect polymorphism**, and **Java 21 virtual threads**.

- **Website & Docs:** [dpraburaj.github.io/weft](https://dpraburaj.github.io/weft/)
- **The Weft Book (01–14):** [Zero to Production with Flix & Weft](https://dpraburaj.github.io/weft/book/) ([GitHub Markdown `book/`](book/) · [Runnable Companion App `book/app/`](book/app/))
- **Internals & Maintainer's Manual (01–20):** [Under the Loom: The Architecture & Internals of Weft](internals/README.md) ([Markdown `internals/`](internals/) · [Typeset PDF `weft-internals.pdf`](internals/weft-internals.pdf))
- **Guides (01–09):** [All Guides](https://dpraburaj.github.io/weft/guides.html) — Build ([01 Routing & Views](https://dpraburaj.github.io/weft/guide-routing-views.html) · [02 Database](https://dpraburaj.github.io/weft/guide-database.html) · [03 Auth](https://dpraburaj.github.io/weft/guide-auth.html)) · Verify ([04 Pure Tests](https://dpraburaj.github.io/weft/guide-testing-pure.html) · [05 DB E2E](https://dpraburaj.github.io/weft/guide-testing-db.html) · [06 Living Behaviors & Fuzzing](https://dpraburaj.github.io/weft/guide-testing-behaviors.html)) · Scale ([07 Jobs](https://dpraburaj.github.io/weft/guide-jobs.html) · [08 Admin](https://dpraburaj.github.io/weft/guide-admin.html) · [09 Production](https://dpraburaj.github.io/weft/guide-production.html))
- **Design Principles:** [PHILOSOPHY.md](PHILOSOPHY.md)
- **Living Behavior Testing Guide:** [BEHAVIOR_TESTING.md](BEHAVIOR_TESTING.md)

## Installation

```bash
flix install dpraburaj/weft
```

Or add it to `flix.toml` (`security = "unrestricted"` is required for Undertow, virtual threads, SQLite, and PostgreSQL):

```toml
[dependencies]
"github:dpraburaj/weft" = { version = "0.35.0", mount = "weft", security = "unrestricted" }
```

Requires **Flix 0.82.3+** and **JDK 21+**.

### Scaffold, Live-Reload & Verify (`bin/weft`)

```bash
./bin/weft new my-app                                              # interactive
./bin/weft new billing-api --arch hexagonal --db postgres --ui api # vertical | hexagonal | minimal
./bin/weft new notes-web   --arch vertical  --db sqlite   --ui ssr # sqlite | postgres | none; api | ssr
./bin/weft spec                                                    # run flix test & summarize build/behaviors/*.json
./bin/weft migrate status                                          # list Migration.make* versions & next version
./bin/weft migrate lint --strict                                   # check SQL migrations for zero-downtime hazards
./bin/weft dev                                                     # watch src/ & test/, re-verify behaviors, hot-restart flix run
```

## Quick Start

```flix
use Time.Clock
use Util.Json.Json
use Util.Json.Json.{JObject, JString}
use weft::Weft.App
use weft::Weft.HttpError
use weft::Weft.Middleware
use weft::Weft.Req
use weft::Weft.Router
use weft::Weft.Server
use weft::Weft.ServerConfig

def greet(): Json \ {Req, HttpError} = {
    let name = Req.requireParam("name");
    JObject(Map#{"message" => JString("Hello, ${name}!")})
}

def main(): Unit \ IO = {
    let app = Router.empty()
        |> Router.get("/health", () -> "ok")
        |> Router.get("/hello/:name", greet)
        |> Router.toApp
        |> Middleware.errorJson
        |> Middleware.timingHeader
        |> Middleware.requestLogger;

    let ioApp: App[IO] = req ->
        run { app(req) }
            with Logger.runWithIO
            with Clock.runWithIO;

    match Server.serve(ServerConfig.local(8080), ioApp) {
        case Ok(())   => ()
        case Err(msg) => println("Server error: ${msg}")
    }
}
```

## Core Ideas

### Effect-Accumulating Router & Middleware

Capabilities (`Req`, `Res`, `HttpError`, `Auth`, `Session`, `Db`, `JobQueue`, and your own domain effects) are modeled as Flix algebraic effects. `Router[ef]` tracks the union of every handler's effects and middleware (including feature-owned middlewares like `Auth.bearer`, `Cors.middleware`, `Session.middleware`, `Csrf.middleware`, `RateLimiter.middleware`, `Compression.middleware`, `Metrics.middleware`, and `Tracing.middleware`) discharges them incrementally — `Server.serve` won't compile until every custom effect is handled:

```flix
let protectedApi = Router.empty()
    |> Router.post("/items", createItem)         // {Req, HttpError, Auth, ItemStore}
    |> Router.delete("/items/:id", deleteItem)
    |> Router.withMiddleware(Auth.bearer(verifyToken)); // discharges Auth

let app: App[{ItemStore, Logger, Clock}] =
    Router.empty()
        |> Router.get("/health", () -> "ok")
        |> Router.scope("/api", protectedApi)
        |> Router.toApp                          // discharges Req & Res, adds HttpError
        |> Middleware.errorJson                  // discharges HttpError
        |> Middleware.recoverAbort               // discharges Abort
        |> Cors.middleware(Cors.permissive())
        |> Middleware.securityHeaders
        |> Middleware.requestLogger;             // adds Logger & Clock
```

### Dual-Mode E2E Testing & Living Behaviors (`/_behaviors`)

Because `app` tracks every capability in its Flix effect row, the **exact same E2E test** runs in-process against both **100% pure in-memory handlers** (`E2E_MODE=pure`, zero IO/DB) and **real SQLite WAL / PostgreSQL handlers** (`E2E_MODE=real` or `both`), while automatically publishing plain-English product stories, verified assertions, and HTTP traces to `/_behaviors` (via `BehaviorUi.withRouter` and optional `BehaviorUi.withStepHumanizer`). `Behavior.action` and `Behavior.noteAssertion` are 100% pure (`\ Assert`, zero JVM global state), `TestSession.withAutoCsrf` automates CSRF headers across browser journeys, and `Session.runPure` lets you unit-test `Session` handlers with zero IO (see [BEHAVIOR_TESTING.md](BEHAVIOR_TESTING.md) for authoring guidelines):

```flix
// Wire pure + real backends once with BehaviorRunner
let runner = BehaviorRunner.make(
    sc -> BehaviorRunner.bridgePureApp(
        serve -> TestEffects.runWebInfra(1735689600000i64, 42i64, Map.empty(), () -> serve(pureApp)),
        1735689600000i64,
        sc
    ),
    sc -> DbTest.withTempWalDb("my-app", 4, db -> sc(realCtx, wireRealApp(db)))
);

// Every E2E test is a living PM/QA/Eng spec (cookies, auto-CSRF, GraphQL, Bearer, JSON path)
runner |> BehaviorRunner.record("Checkout", "Shopper", "Applies promo code at checkout", (_ctx, app) -> region rc {
    let browser = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
    Behavior.action("Sign in and apply WELCOME10", () -> {
        let login = TestSession.submitLoginForm("/login", ("email", "ada@example.com") :: ("password", "secret") :: Nil, app, browser);
        TestAssert.redirectsTo("/", login);
        let page  = TestSession.get("/cart", app, browser);
        TestAssert.bodyContainsText("-$10.00", page)
    })
})
```

### Database, `Weft.Sql.*` & Migrations

`Weft.Db` is driver-agnostic across **SQLite** (WAL + concurrent read pool via `Sqlite.inMemoryConfig`/`fileConfig`) and **PostgreSQL** (pooled JDBC via `Postgres.config`/`fromDatabaseUrl` and `ConnectionPool.config`). `Db.dialect()` automatically selects SQLite vs PostgreSQL in `Migration.runAll`, `JobStore.initSchema`/`runWithDb`, `Schema.execCreateTable`/`execCreateIndex`/`execAlterTable`, and `Schema.verify`/`verifyAll`/`verifyAllStrict` (with `DbTest.withMigratedSqlite`, `DbTest.assertSchema`, and `DbTest.assertSchemaStrict`), paired with the composable `Weft.Sql.*` builder (CTEs, windows, `CASE`, subqueries, upserts, keyset pagination via `Page.KeysetPage`, typed `Col`/`Table`/`TableCodec`, and `Schema` DDL):

```flix
let createdId = Db.transactionHttp(() ->
    Table.insert(notesTable)
        |> Col.setInsert(colTitle, title)
        |> Col.setInsert(colAuthor, Auth.userName())
        |> Insert.insertAndGetId
);
```

## Features at a Glance

| Area | Key Modules | Highlights |
|---|---|---|
| **HTTP & Routing** | `Router`, `Req`, `Res`, `IntoResponse`, `HttpError`, `OpenApi`, `Multipart`, `StaticFiles`, `RequestStream` | O(depth) radix trie, unified `Router` + `Endpoint` contract metadata (`Router.implement`, `Router.endpoints`, `Router.schemas`, `Router.toOpenApi`), native `Util.Json` integration, `IntoResponse.withStatus`, binary/streaming/SSE bodies, `ETag`/Range static files (`StaticFiles.Config`/`File`), zero-buffering uploads (`Multipart.Form`/`UploadedFile`) |
| **Views, HTMX & Forms** | `View`, `Htmx`, `FormView`, `Validate`, `ValidationError`, `Accept`, `Compression` | Single pure XSS-safe HTML ADT `View` (`View.page`/`pageWithHead`/`document`/`render`/`toResponse`, `IntoResponse`), `Htmx` progressive-enhancement (`pageOrFragment`, `fragmentOrRedirect`, `oob`, `withTrigger`, `csrfHeadersAttr`), `Codec`-bound `FormView` (auto constraints, `aria-invalid`, CSRF & inline `422` `ValidationError.ValidationErrors`), `Accept` negotiation, `Compression.middleware` (`gzip`/`deflate`) |
| **Auth & Security** | `Auth`, `OptionalAuth`, `Session`, `Csrf`, `Jwt`, `OAuth2`, `Cors`, `Crypto`, `Middleware` | Feature-owned middlewares: `Auth.bearer`/`session`/`sessionOrRedirect`/`guardRole`/`fromOptional`, `OptionalAuth.bearer`/`session`, `Jwt.hs256Auth`/`jwksAuth` (HS256/RS256/EdDSA + JWKS), OAuth2/OIDC PKCE, `Session.middleware` + `Session.runPure`, `Csrf.middleware`/`protect` (`Cookie.SameSite`), `Cors.middleware`, PBKDF2, CIDR-aware `RateLimiter.middleware` |
| **Database & SQL** | `Db`, `Db.Sqlite`, `Db.Postgres`, `Db.ConnectionPool`, `Migration`, `Weft.Sql.*`, `TableCodec`, `Schema` | Dialect-aware `Db.dialect()` across SQLite WAL (`Sqlite.inMemoryConfig`/`fileConfig`) and pooled Postgres (`Postgres.config`/`fromDatabaseUrl`, `ConnectionPool.config`), nested savepoints, dialect-auto `Migration.runAll`, full `Weft.Sql.*` query/DML/DDL builder (`Query`/`Insert`/`Update`/`Delete`/`Expr`/`Table`/`Schema`, `Row.FromRow`), single-definition `TableCodec` (with constraints & indexes via `withUnique`/`withCheck`/`withForeignKey`/`withIndex`/`toTableSpec`), declarative schema diffing & reversible migration synthesis (`Schema.diff`/`diffSpecs`/`diffToMigration`/`renderDiffMigrationFlix`) with zero-downtime safety lints + `weft migrate`, and unified two-way SQLite & Postgres drift checks (`Schema.verifyAllStrict`, `DbTest.assertNoSpecDiff`) |
| **Jobs & Scheduling** | `Job`, `JobContract`, `JobQueue`, `JobStore`, `JobWorker`, `Schedule`, `Scheduler` | `Codec`-backed typed async `JobContract[p]` (`JobQueue.dispatchTyped`, `JobWorker.implement`, `JobWorker.verifyCoverage`/`assertCoverage`, `JobWorker.withMiddleware`), pure, `JobStore.runInMemory`, and dialect-aware `JobStore.runWithDb` (SQLite & Postgres `FOR UPDATE SKIP LOCKED`) wired directly via algebraic effects, transactional outbox with persisted W3C `traceparent` (`JobWorker.runNextTraced`/`drainTraced`), deduplication, retries, graceful draining (`JobWorker.Config`/`Registry`, `Job.Spec`/`Status`), interval & UTC cron (`Schedule.Task`) |
| **Infra & Backends** | `Cache`, `RateLimiter`, `Storage`, `S3Storage`, `StaticStore`, `Mailer`, `HttpClient`, `Env`, `Redis` | Pure/InMemory/SQL/Redis backends, standardized `runPure`/`runPureWith`/`runRecording`/`runWithDir` handlers (`Storage`, `StaticStore`, `Storage.StoredFile`), AWS SigV4 S3/R2/MinIO + presigned URLs, Resend/HTTP mailer, pooled JDK 21 `HttpClient` (`ClientRequest`/`ClientResponse` + non-blocking `sendAsync`/`await`/`sendAll`/`getAll` fan-out with auto-cancellation) |
| **Realtime & Server** | `Server`, `TlsConfig`, `WebSocket`, `PubSub`, `Metrics`, `Tracing`, `Health` | Undertow multi-event-loop HTTP/1.1 + HTTP/2 + hot-reloading TLS on virtual threads, WebSockets + `Codec`-typed `PubSub.Topic[m]` (`publishTyped`, `subscribeTyped`, `runRecordingTyped`), Prometheus `Metrics.middleware`/`middlewareWithPathLabel`, W3C `Tracing.middleware` + zero-touch effect-handler tracing interceptors (`Tracing.dbMiddleware`/`httpClientMiddleware`/`jobQueueMiddleware`, `Db.withTracing`, `HttpClient.withTracing`, `JobQueue.withTracing`), `/healthz`/`/readyz` (`Health.Report`) |
| **Admin Console** | `Admin`, `Admin.TableResource`, `Admin.Resource`, `Admin.Field`, `Admin.Filter`, `Admin.Action`, `Admin.Inline`, `Admin.Audit`, `Admin.Ops` | Effect-first, codec-driven resource console (`Admin.toRouter`): 5-line `TableCodec` + `Codec` auto-CRUD (`TableResource`) AND domain-effect resources (`Resource`) with whitelisted SQLite/PostgreSQL search, live facet counts, fieldsets, FK autocomplete (`Field.fkLookup`), HTMX `HasMany` inlines (`Inline.hasMany`), typed `Codec[input]` action modals (`Action.withForm`), optimistic locking (`409`), cascade delete impact previews, formula-safe CSV export, granular RBAC + row scoping, field-level diff audit trail (`_weft_admin_audit`), `Cmd+K` global search, and built-in Jobs/JobContracts (`Ops.jobsPanelWithContracts`/`jobContractsPanel`)/Schedules/Health/Audit `Ops` panels |
| **Contracts & Behaviors** | `Codec`, `Endpoint`, `JobContract`, `ContractFuzz`, `Behavior`, `BehaviorRunner`, `BehaviorUi` | Unified JSON + HTML-form + path/query `Codec`s & `Endpoint`s (`Endpoint.url`, `Router.implement`, `Router.toOpenApi`), generative boundary & codec-law fuzzing across HTTP endpoints, job contracts, and Pub/Sub topics (`ContractFuzz.assertContracts`/`assertCodecLawful`/`assertJobContract`/`assertJobRegistryContracts`/`assertTopicContract`), dual-mode E2E-as-Spec runner (`BehaviorRunner.make`/`bridgePureApp`/`record` with `E2E_MODE=pure\|real\|both` + failure snapshots), 100% pure (`\ Assert`) `Behavior.action` & `Behavior.noteAssertion`, zero-JS `/_behaviors` portal (`BehaviorUi.withRouter`, `BehaviorUi.withStepHumanizer`), Markdown/JSON exports, and `/_docs/swagger` |
| **Testing** | `TestClient`, `TestSession`, `TestAssert`, `TestEffects`, `DbTest` | Stateless & stateful cookie/`TestSession.withAutoCsrf`/HTMX/GraphQL/Bearer/HTML testing, `Session.runPure`, `bodyContainsText` & `jsonPath*` assertions, 1-call `TestEffects.runWebInfra`, `DbTest.withMigratedSqlite`/`withTempWalDb`/`withTemplatePostgres`/`withPostgresRollbackSession`/`assertSchema`/`assertSchemaStrict`, and outbox email/webhook recording (`DbTest.drainJobsRecording`/`drainJobsRecordingPostgres`) |

## Examples

Runnable projects live in [`examples/`](examples/README.md):

- [`hello-world`](examples/hello-world/) — Routing, JSON, ambient `Res`, middleware, pure `TestClient` + `TestAssert` tests
- [`custom-effects`](examples/custom-effects/) — Custom domain effects, Bearer auth + RBAC, zero-IO tests
- [`sqlite-notes`](examples/sqlite-notes/) — SQLite REST API with typed `Weft.Sql.*`, migrations, `Db.transactionHttp`, `409 Conflict` mapping
- [`background-jobs`](examples/background-jobs/) — Virtual-thread `JobWorker`, delayed jobs, backoff retries, clock-driven tests
- [`html-ssr`](examples/html-ssr/) — Pure `Weft.View` server-rendered HTML, forms, `Middleware.errorHtml`
- [`ecommerce`](examples/ecommerce/) — Full **Weft Electronics** commerce platform (inspired by Magento CE & Shopify, 24 algebraic-effect domain stores across 58 strictly verified PostgreSQL tables, Vertical Slices, SSR + HTMX, pooled PostgreSQL, `Weft.Admin` Resource Console at `/admin/console`, pluggable Stripe/Razorpay/Generic HTTP/Manual payment drivers, GraphQL, JWT Admin REST API, 150 live PostgreSQL E2E tests / 139 living behaviors via rollback sessions, and `/_behaviors` Living Behavior Portal)

```bash
cd examples/hello-world && flix test && flix run
```

## Development

```bash
flix check                  # typecheck
flix test                   # full test suite
flix doc                    # generate API docs
flix build-pkg              # build .fpkg
./tools/verify-scaffold.sh  # verify bin/weft templates (after flix build-pkg)
```

## License

Licensed under the [Apache License, Version 2.0](LICENSE.md).
