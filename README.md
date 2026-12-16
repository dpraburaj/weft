# Weft

> [!WARNING]
> **Early Alpha / Experimental Playground:** Weft is an alpha framework for exploring web development with algebraic effects in Flix. APIs will break without notice and it is **not intended for production use**.

An idiomatic, lightweight web framework for **Flix (0.80.0)** built around **algebraic effects**, **effect polymorphism**, and **Java 21 virtual threads**.

## Installation

```bash
flix install dpraburaj/weft
```

Or add it to `flix.toml` (`security = "unrestricted"` is required for Undertow, virtual threads, SQLite, and PostgreSQL):

```toml
[dependencies]
"github:dpraburaj/weft" = { version = "0.22.0", mount = "weft", security = "unrestricted" }
```

Requires **Flix 0.80.0+** and **JDK 21+**.

### Scaffold, Live-Reload & Verify (`bin/weft`)

```bash
./bin/weft new my-app                                              # interactive
./bin/weft new billing-api --arch hexagonal --db postgres --ui api # vertical | hexagonal | minimal
./bin/weft new notes-web   --arch vertical  --db sqlite   --ui ssr # sqlite | postgres | none; api | ssr
./bin/weft spec                                                    # run flix test & summarize build/spec-report.html
./bin/weft dev                                                     # watch src/ & test/, re-verify specs, hot-restart flix run
```

## Quick Start

```flix
use Time.Clock
use weft::Weft.App
use weft::Weft.HttpError
use weft::Weft.Json
use weft::Weft.Layer
use weft::Weft.Middleware
use weft::Weft.Req
use weft::Weft.Router
use weft::Weft.Server
use weft::Weft.ServerConfig

def greet(): Json \ {Req, HttpError} = {
    let name = Req.requireParam("name");
    Json.obj(("message", Json.str("Hello, ${name}!")) :: Nil)
}

def main(): Unit \ IO = {
    let app = Router.empty()
        |> Router.get("/health", () -> "ok")
        |> Router.get("/hello/:name", greet)
        |> Router.toApp
        |> Middleware.errorJson
        |> Middleware.timingHeader
        |> Middleware.requestLogger;

    let ioApp: App[IO] = app
        |> Layer.provide(Logger.runWithIO)
        |> Layer.provide(Clock.runWithIO);

    match Server.serve(ServerConfig.local(8080), ioApp) {
        case Ok(())   => ()
        case Err(msg) => println("Server error: ${msg}")
    }
}
```

## Core Ideas

### Effect-Accumulating Router & Middleware

Capabilities (`Req`, `Res`, `HttpError`, `Auth`, `Session`, `Db`, `JobQueue`, and your own domain effects) are modeled as Flix algebraic effects. `Router[ef]` tracks the union of every handler's effects and middleware discharges them incrementally — `Server.serve` won't compile until every custom effect is handled:

```flix
let protectedApi = Router.empty()
    |> Router.post("/items", createItem)         // {Req, HttpError, Auth, ItemStore}
    |> Router.delete("/items/:id", deleteItem)
    |> Router.withMiddleware(Middleware.bearerAuth(verifyToken)); // discharges Auth

let app: App[{ItemStore, Logger, Clock}] =
    Router.empty()
        |> Router.get("/health", () -> "ok")
        |> Router.scope("/api", protectedApi)
        |> Router.toApp                          // discharges Req & Res, adds HttpError
        |> Middleware.errorJson                  // discharges HttpError
        |> Middleware.recoverAbort               // discharges Abort
        |> Middleware.securityHeaders
        |> Middleware.requestLogger;             // adds Logger & Clock
```

### Pure, Zero-IO Testing

Because `app` has no `IO` in its effect row, you can test routing, middleware, JSON/forms, sessions, CSRF, HTMX, and auth purely without sockets:

```flix
let (res, logs) = run {
    TestClient.get("/api/items", app)
} with TestEffects.runCollectingLogger
  with TestEffects.runSteppingClock(1000i64, 5i64)
  with ItemStore.runPure(seedItems);

TestAssert.ok(res);

// Stateful browser journeys with cookie jar, auto-CSRF, HTMX & redirects
region rc {
    let browser = TestSession.make(rc);
    let _       = TestSession.get("/login", app, browser);
    let login   = TestSession.postFormWithCsrf("/login", ("email", "ada@example.com") :: ("password", "secret") :: Nil, app, browser);
    TestAssert.redirectsTo("/", login)
}
```

### Database, `Weft.Sql.*` & Migrations

`Weft.Db` is driver-agnostic across **SQLite** (WAL + concurrent read pool) and **PostgreSQL** (pooled JDBC), paired with reversible migrations (`Migration`) and the composable `Weft.Sql.*` builder (CTEs, windows, `CASE`, subqueries, upserts, keyset pagination, typed `Col`/`Table`, and `Schema` DDL):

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
| **HTTP & Routing** | `Router`, `Layer`, `Req`, `Res`, `HttpError`, `Json`, `ToJson`/`FromJson`, `OpenApi`, `Multipart`, `StaticFiles`, `RequestStream` | O(depth) radix trie, unified `Router` + `Endpoint` contract metadata (`Router.implement`, `Router.endpoints`, `Router.toOpenApi`), `Layer.provide` 1-step effect wiring (no 11-effect unification limit), binary/streaming/SSE bodies, `ETag`/Range static files, zero-buffering uploads |
| **Views, HTMX & Forms** | `View`, `HtmlDoc`, `Htmx`, `FormView`, `Validate`, `ValidationErrors`, `Accept`, `Compression` | Pure XSS-safe single-pass HTML ADT (`IntoResponse`), `Htmx` progressive-enhancement (`pageOrFragment`, `fragmentOrRedirect`, `oob`, `withTrigger`, `csrfHeadersAttr`), `Codec`-bound `FormView` (auto constraints, `aria-invalid`, CSRF & inline `422` errors), `Accept` negotiation, `gzip`/`deflate` |
| **Auth & Security** | `Auth`, `OptionalAuth`, `Session`, `Csrf`, `Jwt`, `OAuth2`, `Crypto`, `Middleware` | Bearer, HS256/RS256/EdDSA JWT + JWKS, OAuth2/OIDC PKCE, signed rotating sessions, CSRF, PBKDF2, CORS, CIDR-aware throttling |
| **Database & SQL** | `Db`, `Db.Sqlite`, `Db.Postgres`, `Migration`, `Weft.Sql.*`, `TableCodec` | SQLite WAL read pool, pooled Postgres, nested savepoints, reversible/advisory-locked migrations, full SQL query/DML/DDL builder, single-definition `TableCodec` + live SQLite/Postgres schema drift verification |
| **Jobs & Scheduling** | `JobQueue`, `JobStore`, `JobBackend`, `JobWorker`, `Scheduler` | Pure/InMemory/SQLite/Postgres (`SKIP LOCKED`) backends, outbox, deduplication, retries, graceful draining, interval & UTC cron |
| **Infra & Backends** | `Cache`, `RateLimiter`, `Storage`, `S3Storage`, `Mailer`, `HttpClient`, `Env`, `Redis` | Pure/InMemory/SQL/Redis backends, AWS SigV4 S3/R2/MinIO + presigned URLs, Resend/HTTP mailer, pooled JDK 21 HTTP client |
| **Realtime & Server** | `Server`, `TlsConfig`, `WebSocket`, `PubSub`, `Metrics`, `Tracing`, `Health` | Undertow multi-event-loop HTTP/1.1 + HTTP/2 + hot-reloading TLS on virtual threads, WebSockets + PubSub, Prometheus, W3C tracing, `/healthz`/`/readyz` |
| **Specs in Code** | `Codec`, `Endpoint`, `ContractRouter`, `Spec`, `SpecUi` | Unified JSON + HTML-form + path/query `Codec`s & `Endpoint`s with compile-time reverse URLs (`Endpoint.url`), decision tables (`Spec.table`), state lifecycles + native SVG state diagrams (`Spec.transitions`), self-describing fact sheets (`Spec.expect*`), generative contract fuzzing (`Spec.fuzzContracts`), runtime domain invariants (`Spec.withInvariants`), stateful property specs (`Spec.stateMachine`), 100% status-branch coverage, Editorial Monograph HTML (`SpecUi.writeArtifacts`, `SpecUi.serveDevAt`) & diffable `SPEC.md` |
| **Testing** | `TestClient`, `TestSession`, `TestAssert`, `TestEffects` | Stateless & stateful cookie/CSRF/HTMX testing, diagnostic assertions, `runStandard`/`runManualClock`, `Sqlite.withInMemory` |

## Examples

Runnable projects live in [`examples/`](examples/README.md):

- [`hello-world`](examples/hello-world/) — Routing, JSON, ambient `Res`, middleware, pure `TestClient` + `TestAssert` tests
- [`custom-effects`](examples/custom-effects/) — Custom domain effects, Bearer auth + RBAC, zero-IO tests
- [`sqlite-notes`](examples/sqlite-notes/) — SQLite REST API with typed `Weft.Sql.*`, migrations, `Db.transactionHttp`, `409 Conflict` mapping
- [`background-jobs`](examples/background-jobs/) — Virtual-thread `JobWorker`, delayed jobs, backoff retries, clock-driven tests
- [`html-ssr`](examples/html-ssr/) — Pure `Weft.View` server-rendered HTML, forms, `Middleware.errorHtml`
- [`spec-driven`](examples/spec-driven/) — Specifications in code: decision tables (`Spec.tableUnder`), state lifecycles (`Spec.transitionsUnder`), self-describing fact sheets (`Spec.expect*`), generative `Codec`/`ContractRouter` fuzzing, runtime domain invariants, state-machine property specs, 100% status-branch coverage, and `SpecUi.writeHtml` + `Spec.writeMarkdown` exports
- [`ecommerce`](examples/ecommerce/) — Full **Weft Roasters** store (Vertical Slices, SSR + HTMX, SQLite WAL, `Weft.Sql.*`, sessions/CSRF/PBKDF2, multipart uploads, outbox jobs, mailer, scheduler, plus domain decision tables, fulfillment state machine, checkout/rollback fact sheets, and 100% status-branch coverage)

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
