[← Chapter 02](02-just-enough-flix.md) · [Table of Contents](README.md) · [Next: Chapter 04 →](04-views-htmx-and-forms.md)

*Part I · The First Vertical Slice · Chapter 03*

# Vertical Slices, Capability Boundaries & Zero-IO Tests

> *Organise software around the things that change together, and draw module boundaries around capabilities rather than storage engines.*

When an engineer scaffolds a new web project, muscle memory usually creates four folders: `controllers/`, `services/`, `repositories/`, and `models/`.

For the first weekend, horizontal layering feels orderly. By month six, you discover a quiet pathology: **almost no product change is horizontal**. Adding product stock reservation touches `models/Product`, `repositories/ProductRepository`, `services/ProductService`, `controllers/ProductController`, and three parallel test directories. Worse, because every layer imports the types of the layer directly beneath it, SQL exceptions, JDBC connection lifecycles, and ORM quirks slowly seep upward until "business logic" is just glue code shuffling DTOs between HTTP and SQL.

In **Weft Desk** ([`book/app/`](app/))—and at ten times the scale in **Weft Electronics** ([`examples/ecommerce/`](../examples/ecommerce/))—we invert both habits:

1. **We group code into Vertical Feature Slices** (`Features.Catalog`, `Features.Accounts`, `Features.Checkout`, `Features.AdminAndApi`) over a compact, pure **Shared Kernel** (`Shared.Domain`, `Shared.Schema`).
2. **Each slice defines its own domain effect first (`eff CatalogStore`)**, keeping the entire HTTP application (`DeskApp.build`) decoupled from `Db`, `DbError`, SQLite, PostgreSQL, and `IO`.

---

## 1. Anatomy of an Effect-First Codebase

Let's examine the full directory layout of [`book/app/`](app/):

```text
book/app/
├── flix.toml                        # Flix 0.82.3 + Weft v0.34.0 dependency
├── src/
│   ├── Shared.flix                  # pub mod Shared {}
│   ├── Shared/
│   │   ├── Domain.flix              # Pure domain records, pricing math & wire Codecs
│   │   └── Schema.flix              # Single-definition TableCodecs & migrations
│   ├── Features.flix                # pub mod Features {}
│   ├── Features/
│   │   ├── Catalog.flix             # CatalogStore eff, pure/DB handlers, HTMX UI & routes
│   │   ├── Accounts.flix            # UserStore eff, /setup wizard & session sign-in
│   │   ├── Checkout.flix            # PaymentGateway, OrderStore, cart, webhooks & jobs
│   │   └── AdminAndApi.flix         # Weft.Admin console & typed JWT REST API
│   ├── App.flix                     # Composition root -> App[AppEffects] (zero Db / IO)
│   └── Main.flix                    # Production edge -> SQLite/Postgres, workers, Undertow
└── test/
    └── Tests.flix                   # Dual-mode Pure <-> Real living behaviors & fuzzing
```

Follow the dependency arrows across those files:

```mermaid
flowchart TD
    Main["Main.flix (IO Edge: Pools, Workers, Undertow)"] --> App["App.flix (DeskApp.build: App[AppEffects])"]
    App --> Cat["Features.Catalog (CatalogStore)"]
    App --> Acc["Features.Accounts (UserStore)"]
    App --> Chk["Features.Checkout (OrderStore, PaymentGateway)"]
    App --> Adm["Features.AdminAndApi (Console + REST API)"]
    Cat --> Sh["Shared.Domain & Shared.Schema"]
    Acc --> Sh
    Chk --> Sh
    Adm --> Sh
```

Look closely at the boundary between `App.flix` and `Main.flix`:

```flix
/// Focused domain effects — zero coupling to SQLite, PostgreSQL, Db, or IO.
pub type alias DomainEffects = {
    CatalogStore, UserStore, OrderStore, PaymentGateway
}

pub type alias AppEffects = DomainEffects + {
    SessionStore, JobStore, RateLimiter, Metrics, Tracing, Random, Clock, Logger
}

pub def build(sessionSecret: String, pbkdf2Iterations: Int32): App[AppEffects]
```

`DeskApp.build` constructs the **entire** web application—public HTML pages, HTMX fragments, session cookies, CSRF verification, login rate limiting, checkout, HMAC payment webhooks, the `Weft.Admin` console, Prometheus `/metrics`, W3C tracing, and JWT REST endpoints—and its return type `App[AppEffects]` does not contain `Db`, `DbError`, `HttpClient`, or `IO`.

That single type signature enforces hexagonal architecture across every teammate and future pull request. If someone tries to slip a raw `Db.query(...)` or `File.read(...)` inside a route handler in `Catalog.flix`, `App.flix` refuses to compile.

---

## 2. Designing a Good Domain Effect (`eff CatalogStore`)

Not all effect interfaces are equal. A common beginner mistake when moving from OOP repositories to algebraic effects is creating a leaky "CRUD wrapper" that mirrors SQL mechanics (`beginTx()`, `selectWhere(sqlClause)`, `updateColumn(id, col, val)`). That gives you the ceremony of an abstraction with none of the architectural leverage.

A well-designed domain effect follows John Ousterhout's rule for **deep modules**: *a small, intent-revealing surface hiding rich internal invariants*. Compare how we define `CatalogStore` in [`book/app/src/Features/Catalog.flix`](app/src/Features/Catalog.flix):

```flix
pub eff CatalogStore {
    def listActive(searchQuery: String): List[Product]
    def findBySlug(slug: String): Option[Product]
    def findById(productId: Int64): Option[Product]
    def create(input: ProductInput): Result[String, Product]
    def deductStock(productId: Int64, qty: Int32): Bool
}
```

Every operation states **business intent**, not storage plumbing:

1. **`listActive(searchQuery)`** encapsulates what "visible on the storefront" means (`active == true`, ordered deterministically, filtered case-insensitively across title and slug). Callers cannot forget the `active` predicate on one screen and leak draft products.
2. **`create(input): Result[String, Product]`** turns a domain-level uniqueness violation (duplicate `slug`) into an explicit `Err(msg)` value that HTTP handlers map cleanly to `409 Conflict`, while unexpected infrastructure crashes (a dropped TCP socket to PostgreSQL) remain in `DbError` inside `runWithDb` and map automatically to a safe `500` at the outer edge.
3. **`deductStock(productId, qty): Bool`** expresses an **atomic reservation invariant**: *"Decrement stock by `qty` if and only if `qty > 0` and at least `qty` units remain; tell me whether the reservation succeeded."* Callers never read `p#stock`, subtract in application memory, and write back a stale number.

---

## 3. Writing the Pure Handler (`Catalog.runPure`)

Before we touch SQLite or migrations, we implement `Catalog.runPure` using a region-scoped `Ref`:

```flix
pub def runPure(seedProducts: List[Product], f: Unit -> a \ ef): a \ (ef - CatalogStore) =
    region rc {
        let nextId = Ref.fresh(rc, Int32.toInt64(List.length(seedProducts)) + 1i64);
        let itemsRef = Ref.fresh(rc, seedProducts);
        run {
            f()
        } with handler CatalogStore {
            def listActive(qRaw, k) = {
                let q = String.toLowerCase(String.trim(qRaw));
                let matches = Ref.get(itemsRef) |> List.filter(p ->
                    p#active and (
                        String.isEmpty(q) or
                        String.contains({substr = q}, String.toLowerCase(p#title)) or
                        String.contains({substr = q}, String.toLowerCase(p#slug))
                    )
                );
                k(matches)
            }
            def findBySlug(sl, k) =
                k(Ref.get(itemsRef) |> List.find(p -> p#slug == sl))
            def findById(pid, k) =
                k(Ref.get(itemsRef) |> List.find(p -> p#id == pid))
            def create(inp, k) = {
                let existing = Ref.get(itemsRef);
                if (List.exists(p -> p#slug == inp#slug, existing))
                    k(Err("Slug '${inp#slug}' already exists"))
                else {
                    let pid = Ref.get(nextId);
                    Ref.put(pid + 1i64, nextId);
                    let created: Product = {
                        id         = pid,
                        slug       = inp#slug,
                        title      = inp#title,
                        priceCents = inp#priceCents,
                        stock      = inp#stock,
                        active     = true
                    };
                    Ref.put(List.append(existing, created :: Nil), itemsRef);
                    k(Ok(created))
                }
            }
            def deductStock(pid, qty, k) = {
                let cur = Ref.get(itemsRef);
                match List.find(p -> p#id == pid, cur) {
                    case Some(p) if qty > 0 and p#stock >= qty =>
                        let updated = List.map(x ->
                            if (x#id == pid) { stock = x#stock - qty | x } else x
                        , cur);
                        Ref.put(updated, itemsRef);
                        k(true)
                    case _ => k(false)
                }
            }
        }
    }
```

> [!WARNING]
> **Fake Fidelity Rule: Mirror Relational Constraints in `runPure`**
> Notice two small choices in `runPure`:
> 1. `create` checks `List.exists(p -> p#slug == inp#slug, existing)`—mirroring the `UNIQUE(slug)` constraint we will put on the SQL table in Chapter 05.
> 2. `nextId` starts at `List.length(seedProducts) + 1i64`—mirroring `1`-based SQL auto-increment sequences.
>
> A pure handler is a **reference specification** of your store's observable semantics. Keep its invariants identical to your SQL handler so dual-mode tests (`E2E_MODE=both`) never need `if (ctx#backend == Backend.Pure)` branches.

---

## 4. Ambient `Req`, `HttpError` & Effect-Accumulating Routers

Now look at how HTTP routes consume `CatalogStore`. In many web frameworks, every controller function accepts `(req: Request, ctx: AppContext)` and threads `ctx` manually down into every helper that needs a header, a path parameter, or a user ID.

In Weft, a route handler is a zero-argument thunk `Unit -> a \ ef` where `a` implements the `IntoResponse` trait (`View`, `Json`, `String`, `Response`, or `IntoResponse.WithStatus[a]`):

```flix
def productDetailHandler(): View \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore} = {
    let sl = Req.requireParam("slug");
    match CatalogStore.findBySlug(sl) {
        case None    => HttpError.notFound("Product '${sl}' not found")
        case Some(p) => renderProductPage(p, OptionalAuth.userName())
    }
}
```

Follow how each capability enters and leaves the type signature as a request travels through Weft's router pipeline:

| Stage | Signature / Transformation | What Happens |
|---|---|---|
| **1. Handler** | `Unit -> View \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore}` | Reads `:slug` via `Req`, queries `CatalogStore`, renders `View` (or aborts via `HttpError.notFound`). |
| **2. Route Middleware** | `|> Router.withMiddleware(OptionalAuth.session(Accounts.loadPrincipal))` | Peels off `OptionalAuth` by inspecting the session cookie and calling `UserStore`. |
| **3. Radix-Trie Compilation** | `|> Router.toApp` | Compiles all route patterns into an $\mathcal{O}(\text{path depth})$ trie and binds `Req` + `Res` per incoming `Request`, returning `App[ef + HttpError]`. |
| **4. Error Negotiation** | `|> Middleware.errorNegotiated` | Catches any unhandled `HttpError` (`400`, `401`, `403`, `404`, `409`, `422`) and renders XSS-safe HTML for browsers or structured JSON for API clients, **eliminating `HttpError` from `App`**. |
| **5. Session Layer** | `|> Session.middleware(sessionCfg)` | Verifies HMAC-signed session cookies against `SessionStore`, **eliminating `Session`**. |

At every step, **middleware is not an untyped runtime interceptor chain hoping `req.locals["user"]` was populated earlier**. Middleware in Weft is an effect transformer whose before-and-after capability sets are proved by the Flix compiler.

---

## 5. Five-Millisecond Full-Stack HTTP Tests (`TestEffects.runWebInfra`)

Because `DeskApp.build` produces an `App[AppEffects]` with zero `IO`, we don't need to wait until the whole database and server exist to test real HTTP behavior—including cookies, redirects, CSRF tokens, rate limiters, tracing spans, and error formatting.

`Weft.TestEffects.runWebInfra(fixedNowMs, randomSeed, staticFiles, thunk)` installs deterministic, pure in-memory handlers for **all eight web infrastructure effects** (`SessionStore`, `Cache`, `RateLimiter`, `Metrics`, `Tracing`, `StaticStore`, `Random`, `Clock`, `Logger`) in a single call:

```flix
let app = DeskApp.build("test-secret-32-bytes-minimum!!!!", 1000);

let _ = TestEffects.runWebInfra(1735689600000i64, 42i64, Map.empty(), () ->
    run {
        let okRes = TestClient.get("/products/cnc-macropad", app);
        TestAssert.ok(okRes);
        TestAssert.bodyContainsText("CNC Rotary Macropad", okRes);

        let missing = TestClient.get("/products/does-not-exist", app);
        TestAssert.status(404, missing)
    } with Checkout.runPure
      with Catalog.runPure(seedProducts())
      with Accounts.runPure(seededOwner() :: Nil)
      with Checkout.runSandboxGateway("whsec_test")
      with JobQueue.runWithStore
      with JobStore.runPure
);
```

Notice what ran during those two `TestClient.get` calls:
- The compiled radix-trie router matched `/products/:slug` and bound `slug = "cnc-macropad"`.
- `Session.middleware`, `OptionalAuth.session`, `Compression.middleware`, `Middleware.securityHeaders`, `Metrics.middleware`, and `Tracing.middleware` all executed in their exact production order.
- `Catalog.runPure` served the seeded product on the first request and returned `None` on the second, triggering `HttpError.notFound` → `Middleware.errorNegotiated` → `404 Not Found`.
- Total elapsed wall-clock time: **~1.5 milliseconds**, with zero sockets, zero files, and zero flakiness.

> [!IMPORTANT]
> **When to Use `TestClient` vs. `TestSession`**
> - **`TestClient`** is stateless: each `TestClient.get` / `TestClient.postJson` sends a single standalone `Request` without storing cookies. Reach for it when testing stateless JSON endpoints, health probes, or one-shot reads.
> - **`TestSession`** (`TestSession.make(rc) |> TestSession.withAutoCsrf(true)`) acts like a lightweight in-memory browser tab: it persists `Set-Cookie` headers across calls, harvests CSRF tokens from rendered HTML forms/meta tags, and automatically attaches `X-CSRF-Token` on subsequent `POST`/`PUT`/`DELETE` requests. Reach for it whenever a scenario spans multiple user actions.

### What We Proved
- Grouping by **vertical feature slice** keeps domain effects, handlers, views, and routes cohesive in one file or folder.
- Keeping `Db` and `IO` out of `App.flix` lets the compiler police architectural boundaries automatically.
- Full-pipeline HTTP tests run in ~1–2 ms before a single database driver is even opened.

Now let's look inside the browser UI of our catalog slice—and see how `Weft.View`, HTMX, `Codec`, and `FormView` give us rich, interactive hypermedia without a JavaScript build toolchain.

---

[← Chapter 02](02-just-enough-flix.md) · [Table of Contents](README.md) · [Next: Chapter 04 →](04-views-htmx-and-forms.md)
