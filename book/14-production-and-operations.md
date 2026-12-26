[← Chapter 13](13-scaling-effects-and-living-specs.md) · [Table of Contents](README.md)

*Part IV · Architecture at Scale & Production · Chapter 14*

# Production Readiness & Zero-Downtime Operations

> *Production is not a place where your code goes after engineering finishes. Production is the final handler stack—where every implicit assumption about configuration, memory, clocks, and shutdown order meets reality.*

Throughout this book, we have pushed `IO` relentlessly outward: out of financial math (`\ {}`), out of domain stores (`CatalogStore`, `OrderStore`), out of external vendor integrations (`PaymentGateway`, `Mailer`, `HttpClient`), and out of `DeskApp.build` (`App[AppEffects]`).

Now we arrive at [`src/Main.flix`](app/src/Main.flix)—the thin ~180-line outer shell where every abstract capability finally meets real operating-system resources. Because all side effects converge at this single file, operational hardening is not scattered across fifty classes; you can audit the entire production lifecycle of your server on two screens.

Let's walk through the five operational invariants that separate a weekend prototype from a resilient production service.

---

## 1. Accumulating Startup Guards (`Weft.Env` + `Weft.Validate`)

Few production postmortems are more preventable than the **half-configured boot**: a container starts up cleanly, passes `/healthz`, receives live traffic, and crashes twenty minutes later when the first checkout discovers `PAYMENT_WEBHOOK_SECRET` was misspelled—or worse, runs for months in production signed with `"dev-default-secret"`.

Look at `LiveEdge.loadConfig` in [`book/app/src/Main.flix`](app/src/Main.flix):

```flix
pub def loadConfig(): Result[String, BootConfig] \ Sys.Env = {
    let appEnv = Env.getOrDefault("APP_ENV", "development");
    let port = Env.getIntOrDefault("PORT", 8080);
    let dbPath = Env.getOrDefault("SQLITE_PATH", "data/weft_desk.db");
    let devSecret = "dev-only-weft-desk-session-secret-32b";
    let sessionSecret = Env.getOrDefault("SESSION_SECRET", devSecret);
    let webhookSecret = Env.getOrDefault("WEBHOOK_SECRET", "whsec_weft_desk_dev");
    let webhookTarget = Env.getOrDefault("OUTGOING_WEBHOOK_URL", "http://127.0.0.1:9999/hooks/orders");

    match Validate.toResult(() -> {
        Validate.check(port >= 1 and port <= 65535, "PORT", "must be between 1 and 65535");
        if (appEnv == "production") {
            Validate.check(sessionSecret != devSecret, "SESSION_SECRET", "must not use default dev secret in production");
            let _ = Validate.minLength("SESSION_SECRET", 24, sessionSecret);
            ()
        } else ()
    }) {
        case Err(errs) => Err(ValidationError.summary(errs))
        case Ok(()) =>
            Ok({
                appEnv        = appEnv,
                port          = port,
                dbPath        = dbPath,
                sessionSecret = sessionSecret,
                webhookSecret = webhookSecret,
                webhookTarget = webhookTarget
            })
    }
}
```

Two properties make this pattern worth copying into every service you ship:

1. **All missing variables surface in one deploy log:** `Validate.toResult` accumulates *every* failed check rather than crashing on the first missing variable, sparing operators four consecutive deploy-fail-fix cycles. In `examples/ecommerce/src/Shared/Config.flix`, `APP_ENV=production` simultaneously rejects default session secrets, secrets shorter than 24 characters, and the `sandbox` payment driver.
2. **Startup guards are unit-tested without touching `System.getenv`:** Because `Weft.Env` reads through Flix's `Sys.Env` effect, `Tests.flix` verifies both rejection and acceptance in one millisecond via `Env.runWithMap(Map#{"APP_ENV" => "production"}, LiveEdge.loadConfig)`.

Immediately after opening SQLite WAL or PostgreSQL—and **before** binding the HTTP port—run `Migration.runAll(Schema.migrations(Db.dialect()))` followed by `Schema.verifyAllStrict(Schema.allTableDefs(), Nil)`. If a manual hotfix left a production table out of sync with your `TableCodec`s, the new binary aborts startup cleanly while the previous healthy container keeps serving traffic.

---

## 2. Resource Lifetimes: Once-Per-Process vs. Once-Per-Request

When wiring `run { app(req) } with ...` inside `Main.flix`, draw a bright line between **stateful infrastructure handles** (allocated *once* when the process boots) and **stateless effect interpreters** (wrapped around each incoming `req`):

```flix
// 1. Allocated ONCE per process boot (outside `req -> ...`)
let metricsStore = Metrics.makeInMemory();
let drainState   = Health.makeDrainState();
let jdkHttp      = HttpClient.makeJdk();
let readiness    = Health.empty() |> Health.checkSqlite("sqlite", db);

// 2. Executed per virtual-thread HTTP request, sharing the long-lived handles above
let coreIo: App[IO] = req ->
    if (Request.method(req) == Method.Get and Request.path(req) == "/readyz") {
        if (Health.isDraining(drainState))
            Health.makeReport(false, true, Nil) |> Health.reportToResponse
        else
            Clock.runWithIO(() -> Health.evaluate(readiness)) |> Health.reportToResponse
    } else {
        run { app(req) }
            with Checkout.runWithDb
            with Catalog.runWithDb
            with Accounts.runWithDb
            with Checkout.runSandboxGateway(webhookSecret)
            with SessionStore.runWithDb
            with JobQueue.runWithDb
            with JobStore.runWithDb
            with RateLimiter.runWithDb
            with Metrics.runInMemory(metricsStore)
            with Tracing.runLogging
            with Sqlite.runWith(db)
            with DbError.runToHttpErrorSafe
            with HttpError.runAsHtml
            with Random.runWithSecureRandom
            with Clock.runWithIO
            with Logger.runWithIO
    };
```

> [!WARNING]
> **Never Allocate Pools or Metrics Registries Inside `req -> ...`**
> Every statement inside `req -> { ... }` runs on *every single HTTP request*. Allocating `Postgres.open(...)`, `HttpClient.makeJdk()`, or `Metrics.makeInMemory()` inside that lambda would open a brand-new connection pool per request, exhaust file descriptors under load, and reset your Prometheus counters on every scrape. Allocate pools and stores once in `main()`, pass their handles in, and close them in your shutdown hooks.

---

## 3. Liveness (`/healthz`) vs. Draining Readiness (`/readyz`)

Orchestrators (Kubernetes, Nomad, Fly.io, AWS ALB, systemd wrappers) probe two endpoints with fundamentally different consequences. Confusing them turns minor database blips into full-fleet outages:

| Probe | Question Answered | Orchestrator Action on `503` | What It Must Check |
|---|---|---|---|
| **`GET /healthz`** (Liveness) | *"Is this JVM process alive and responsive?"* | **`SIGKILL` & restart container** | **Nothing external.** `Health.livenessRoute("/healthz")` returns `200 OK` from memory immediately. |
| **`GET /readyz`** (Readiness) | *"Should the load balancer route new requests to this replica right now?"* | **Stop sending new requests** (leave container alive to finish work or recover) | **`Health.isDraining(drainState)`** *and* live `Health.checkPostgres` / `Health.checkSqlite` ping. |

Why must `/healthz` never ping PostgreSQL? Imagine PostgreSQL undergoes a 4-second primary failover. If `/healthz` pings PostgreSQL, every application container fails liveness simultaneously and Kubernetes restarts your entire fleet at once—turning a 4-second pause into a 60-second cold-boot stampede. Keeping `/healthz` local and `/readyz` dependency-aware pauses traffic cleanly during the 4-second failover and resumes the instant `Postgres.ping` recovers.

---

## 4. Reverse-Dependency Graceful Shutdown

What happens to an in-flight `POST /checkout` and an active background `JobWorker` when you deploy a new release and your container receives `SIGTERM`?

If you close the SQLite or PostgreSQL pool first, every in-flight HTTP request and mid-flight outbox job crashes with `Connection pool closed`. Look at the exact five-step shutdown sequence in `Main.flix`:

```mermaid
flowchart TD
    S1["1. Health.markDraining(drainState) -> /readyz returns 503"] --> S2["2. Undertow drains in-flight HTTP requests (grace window)"]
    S2 --> S3["3. WorkerHandle.stop(schedHandle) & stop(workerHandle)"]
    S3 --> S4["4. HttpClient.closeJdk(jdkHttp)"]
    S4 --> S5["5. Sqlite.close(db) / Postgres.close(db) LAST"]
```

```flix
let srvCfg = ServerConfig.local(cfg#port)
    |> ServerConfig.withReadTimeoutMs(15000i64)
    |> ServerConfig.withHandlerTimeoutMs(30000i64)
    |> ServerConfig.withShutdownGraceSeconds(5);

let hooks =
    (() -> Health.markDraining(drainState)) ::
    (() -> WorkerHandle.stop(schedHandle)) ::
    (() -> WorkerHandle.stop(workerHandle)) ::
    (() -> HttpClient.closeJdk(jdkHttp)) ::
    (() -> Sqlite.close(db)) ::
    Nil;

let _ = Server.serveWithShutdown(srvCfg, hooks, ioApp);
```

Trace the choreography when `SIGTERM` arrives:
1. **`Health.markDraining(drainState)`** immediately flips `/readyz` to `503 Service Unavailable` (`{"ok": false, "draining": true}`), telling your load balancer or reverse proxy to stop sending new connections to this replica.
2. **Undertow stops accepting new requests** and waits up to `withShutdownGraceSeconds(5)` for active virtual-thread HTTP handlers (such as an in-flight checkout) to finish and return their responses.
3. **`WorkerHandle.stop(schedHandle)` and `WorkerHandle.stop(workerHandle)`** signal background loops to stop claiming new jobs while allowing any currently executing job to finish its transaction cleanly.
4. **`HttpClient.closeJdk(jdkHttp)`** releases outbound HTTP keep-alive sockets.
5. **`Sqlite.close(db)` / `Postgres.close(db)`** closes database connections **last**, after every HTTP handler, scheduler tick, and background worker has stopped touching SQL.

---

## 5. Observability, Network Hardening & Single-Artifact Packaging

Before opening production traffic, verify four final edges in your composition pipeline:

### 1. Bounded-Cardinality Metrics & Distributed Tracing
Notice how `DeskApp.build` layers `Metrics.middleware` and `Tracing.middleware`:
- **Cardinality safety:** If a Prometheus middleware naively used raw request paths (`/orders/1`, `/orders/2`, …, `/orders/500000`) as a `path` label, unique time-series labels would grow without bound until Prometheus OOM-crashed. Weft's `Metrics.middleware` bounds label cardinality safely by default (or groups by matched route template via `Metrics.middlewareWithPathLabel`), exporting latency histograms and status counters at `GET /metrics`.
- **End-to-end W3C `traceparent` continuity:** `Tracing.middleware` extracts incoming W3C `traceparent` headers (or mints a fresh 128-bit `trace_id`), while zero-touch effect interceptors (`Tracing.dbMiddleware`, `Tracing.jobQueueMiddleware`, `Tracing.httpClientMiddleware`, and `JobWorker.runNextTraced` + `JobWorker.withMiddleware`) automatically link HTTP requests → SQL queries → persisted `_weft_jobs` outbox rows → background worker spans → outbound webhooks under one trace ID, emitting structured JSON spans via `Tracing.runLogging`.

### 2. Guarding `/_behaviors` & `/_docs/swagger` in Production
Serving your Living Behavior specification and Swagger UI directly from the running binary guarantees documentation can never lag behind deployed code. On public consumer storefronts where internal admin workflows should remain private to staff and CI, attach a constant-time Bearer token guard in `Main.flix`:

```flix
DeskApp.behaviorPortal()
    |> BehaviorUi.withBearerToken(cfg#opsDocsToken)
```

Empty tokens fail closed (`401 Unauthorized`), while authorized engineers and CI pipelines can still fetch `/_behaviors` and `/_behaviors/report.json` against staging or production.

### 3. Reverse Proxies, Trusted CIDRs & Hot-Reloading TLS
- **Behind Caddy, Nginx, Cloudflare, Fly.io, or AWS ALB:** Bind `ServerConfig.host("0.0.0.0", cfg#port)`, ensure `Session.withSecure(true)` is enabled so session cookies travel exclusively over HTTPS, and pass your proxy subnet CIDRs to `Req.clientIp(trustedProxies)` so `RateLimiter` throttles real client IPs rather than trusting spoofable `X-Forwarded-For` headers from the open internet.
- **Direct TLS termination on Undertow:** Attach `ServerConfig.withTls(TlsConfig.pem(certPath, keyPath) |> TlsConfig.withHotReload)` to serve HTTP/2 + TLS 1.3 directly from the JVM, reloading renewed Let's Encrypt PEM certificates without restarting the process.

### 4. Packaging & Shipping a Self-Contained JAR

Building and launching your verified application requires no container-specific magic—just JDK 21+:

```bash
# 1. Run pure tests, real DB E2E living behaviors, schema drift & ContractFuzz
flix test

# 2. Bundle Flix bytecode, Weft, Undertow, and JDBC drivers into one fat JAR
flix build-fatjar

# 3. Boot in production
APP_ENV=production \
PORT=8080 \
SESSION_SECRET="$(openssl rand -hex 32)" \
WEBHOOK_SECRET="$(openssl rand -hex 32)" \
java -jar artifact/*.jar
```

---

## Closing Reflections: The Discipline of Subtraction

Look back at what we built across these fourteen chapters—and, just as importantly, at what we *never had to build*:

- We never configured a reflection-based dependency injection container; **Flix's effect rows wired every capability at compile time**.
- We never colored our codebase with `async` and `await`; **JDK 21 virtual threads gave sequential code non-blocking concurrency**.
- We never maintained parallel JSON DTOs, form validators, OpenAPI YAML files, and fuzz generators; **one `Codec` drove all four**.
- We never let SQL tables drift silently from application types; **one `TableCodec` drove queries, portable migrations, admin panels, and `assertSchemaStrict`**.
- We never accepted slow mocked tests or stale Confluence specs; **our fast Pure and Real E2E tests wrote `/_behaviors` themselves**.

Great software engineering is rarely about adding one more framework layer to manage the mess created by the previous three. It is about choosing primitives strong enough that redundant layers can be deleted altogether—leaving behind small, honest functions whose types say everything they do, and tests fast and real enough to prove it on every save.

Now open [`book/app/`](app/) or [`examples/ecommerce/`](../examples/ecommerce/), run `flix test`, and build something worth reading.

---

[← Chapter 13](13-scaling-effects-and-living-specs.md) · [Table of Contents](README.md)
