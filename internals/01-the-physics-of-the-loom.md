[Table of Contents](README.md) · [Next: Chapter 02 →](02-speaking-jvm-from-flix.md)

*Part I · Bedrock · Chapter 01*

# The Physics of the Loom: Capability Algebra & Virtual Threads

> *Most frameworks grow heavy because they try to patch over missing guarantees in their host language. When the language tracks side effects and the runtime parks threads for pennies, half the framework no longer needs to exist.*

Every web framework is downstream of two physical facts about its host runtime: **how a thread waits on a socket**, and **what a function is allowed to do behind its caller's back**.

Change neither of those facts, and you inherit the familiar industrial machinery of the last twenty years: dependency-injection containers that assemble object graphs by reflection at boot, dynamic proxies that intercept `@Transactional` annotations—unless you accidentally call `this.helper()` on the same class!—`async` and `await` keywords coloring every function in your codebase, mocking libraries that rewrite bytecode so unit tests don't touch a network card, and five separate representations of the same four-field HTTP payload. None of that machinery was invented by fools. In Java 8, Python, Ruby, C#, or Node.js, those layers were rational, hard-won adaptations to real runtime limits.

Weft occupies a markedly different corner of the software physics map. It targets **Flix `0.82.3+`**—a statically typed functional and region-imperative language on the JVM with Hindley-Milner type inference and **first-class Boolean algebraic effect rows**—paired with **JDK 21+** (**virtual threads** over **Undertow XNIO** non-blocking selectors).

Put those two pieces of bedrock together, and the forces acting on web architecture invert:
- Capabilities that normally require reflection-driven DI containers or five-layer monad-transformer cakes (`ReaderT Env (ExceptT HttpError (StateT Session IO))`) collapse into ordinary direct-style function calls whose effect sets union automatically (`{Req, Session, OrderStore}`).
- Concurrency patterns that normally split a language into incompatible synchronous and `async` worlds run sequentially on lightweight heap-allocated virtual stacks that unmount automatically whenever a JDBC socket or HTTP client waits on network bytes.
- Conversely, conveniences you might casually reach for in Java, Go, or Rust—a mutable module-level `static` cache, a `List<Box<dyn AdminResource>>` of heterogeneous trait objects, or a derive macro—do **not** exist in Flix, forcing clean, explicit value-oriented designs that turn out to be easier for a solo engineer to understand and maintain anyway.

This opening chapter takes you from the 23-line root file down into the exact mechanics of Flix's Boolean effect rows, the HTTP primitives (`Method`, `Status`, `Req`, `Res`), the boundary between happy-path typeclasses (`IntoResponse`) and zero-shot `Void` effects (`HttpError`, `ValidationError`, `DbError`), the nine-layer pure test harness (`TestEffects`), and the JVM physics of JDK 21 virtual threads.

---

## 1. Twenty-Three Lines at the Center of the Universe

Open [`src/Weft.flix`](../src/Weft.flix) (`lines 1-23`). The entire root file of the framework is twenty-three lines long. There is no `ApplicationContext`, no base `Controller` class, no `ServiceProvider` registry, and no macro prelude—just three type aliases:

```flix
pub mod Weft {
    use Weft.Job
    use Weft.Request
    use Weft.Response

    ///
    /// A route handler is an effectful thunk producing a `Response`.
    /// All capabilities it requires (`Req`, `Res`, `HttpError`, `Auth`, `Logger`,
    /// custom domain effects, etc.) live directly in its effect row `ef`.
    ///
    pub type alias Handler[ef: Eff] = Unit -> Response \ ef

    ///
    /// An HTTP application maps an incoming `Request` to a `Response` with effect `ef`.
    ///
    pub type alias App[ef: Eff] = Request -> Response \ ef

    ///
    /// A job handler consumes a `Job` with effect row `ef`.
    ///
    pub type alias JobHandler[ef: Eff] = Job -> Unit \ ef

}
```

Every architectural decision in the other 130 `.flix` files radiates outward from those three aliases. Pause and study **two deliberate asymmetries** between `Handler[ef]` and `App[ef]`.

### 1. Why `Handler[ef]` Is `Unit -> Response \ ef` Instead of `Request -> Response \ ef`

In Go (`func(w http.ResponseWriter, r *http.Request)`), Elixir (`Plug.Conn -> Plug.Conn`), or Express (`(req, res) => ...`), every route handler accepts the raw request and response objects as positional arguments. That looks explicit at depth zero, and immediately decays at depth two:
- When a route calls `checkoutCart()`, which calls `applyMerchantPromo()`, which needs the authenticated actor's user ID or wants to append an audit response header (`X-Promo-Applied`), you either **thread `req`/`conn` manually through every intermediate domain signature** (polluting domain logic with HTTP transport types) or **stash it secretly in a `ThreadLocal`** (hiding the dependency from the type checker and breaking the moment you spawn a child task).

In Weft, reading the current HTTP request is the algebraic effect `Req` ([`src/Weft/Req.flix`](../src/Weft/Req.flix), `lines 1-230`), mutating ambient response headers, cookies, or status is `Res` ([`src/Weft/Res.flix`](../src/Weft/Res.flix), `lines 1-67`), and reading the verified caller is `Auth` ([`src/Weft/Auth.flix`](../src/Weft/Auth.flix)):

```flix
def health(): String = "ok"   // Pure! Zero arguments, zero effects (`\ {}`).

def createNote(): IntoResponse.WithStatus[Json] \ {Req, Res, HttpError, Auth, NoteStore} = {
    let title = Req.requireNonEmptyFormField("title");
    let note  = NoteStore.create(Auth.userId(), title);
    Res.setHeader("X-Note-Created", "true");
    IntoResponse.withStatus(Status.created(), Note.toJson(note))
}
```

Open [`src/Weft/Req.flix`](../src/Weft/Req.flix) and look at how a single one-operation effect supports two distinct tiers of extractors:

```flix
pub eff Req {
    def request(): Request
}

pub def runWith(req: Request, f: Unit -> a \ ef): a \ (ef - Req) =
    run {
        f()
    } with handler Req {
        def request(k) = k(req)
    }
```

1. **Pure ambient readers (`\ Req`, `Req.flix:23-58`):** `Req.method()`, `Req.path()`, `Req.header("Accept")`, `Req.queryParam("q")`, `Req.param("id")`, `Req.cookie("sid")`, `Req.signedCookieScoped(secret, name)`, `Req.bearerToken()`, and `Req.clientIp(trustedProxies)` simply project fields out of `Req.request()`. Notice `Req.signedCookie` (`lines 46-52`) tries purpose-scoped HMAC verification (`Cookie.verifySignedForName`) first and falls back to legacy unscoped `Cookie.verifySigned` for zero-downtime key migration, whereas `Req.signedCookieScoped` (`lines 53-54`) enforces strict cookie-name binding so an attacker can never copy a signed `"flash"` cookie value into the `"session_id"` cookie slot!
2. **Validating extractors (`\ {Req, HttpError}`, `Req.flix:62-216`):** Helpers like `Req.requireInt64Param("id")`, `Req.requireBearerToken()`, `Req.jsonBody()`, `Req.requireTypedJson()`, and `Req.optionalInt64FormField("limit")` compose `Req` with `HttpError`. Notice two subtle production details in the form extractors (`lines 137-216`):
   - `ensureUrlEncodedForm` (`lines 207-216`) allows `Content-Type` to be either `None` or `"application/x-www-form-urlencoded"`, raising `415 Unsupported Media Type` if a client accidentally sends `"application/json"` to a form endpoint.
   - `optionalIntFormField` and `optionalInt64FormField` (`lines 178-196`) explicitly match `case Some(raw) if String.isEmpty(String.trim(raw)) => None` because HTML `<input type="number" name="limit">` submits `limit=` (an empty string, not an omitted key!) when left blank by a user in a browser!

### 2. Why `Router.toApp` Flips from `Handler[ef]` to `App[(ef - Req - Res) + HttpError]`

Open [`src/Weft/Router.flix`](../src/Weft/Router.flix) (`lines 325-366`) and inspect the exact moment `Handler[ef]` becomes `App[...]`:

```flix
pub def toApp(router: Router[ef]): App[(ef - Req - Res) + HttpError] = {
    let Router.Router(revRoutes) = router;
    let compiledTrie = buildTrie(List.reverse(revRoutes));
    req -> {
        let reqMethod = Request.method(req);
        let reqSegs = Url.splitPath(Request.path(req));
        match lookupTrie(reqMethod, reqSegs, compiledTrie) {
            case MatchOutcome.ExactMatch(h, params) =>
                let matchedReq = Request.withParams(params, req);
                run {
                    checked_ecast(h())
                } with Res.runCollecting
                  with Req.runWith(matchedReq)
            case MatchOutcome.HeadFallback(h, params) =>
                let matchedReq = Request.withParams(params, req);
                let res = run {
                    checked_ecast(h())
                } with Res.runCollecting
                  with Req.runWith(matchedReq);
                let withLen =
                    if (Option.isEmpty(Response.header("Content-Length", res)) and not Response.isStream(res))
                        Response.withHeader("Content-Length", "${Body.byteLength(Response.bodyValue(res))}", res)
                    else
                        res;
                Response.withBodyValue(Body.empty(), withLen)
            case MatchOutcome.WrongMethod(allowed) =>
                let withHead = if (List.memberOf(Method.Get, allowed) and not List.memberOf(Method.Head, allowed))
                    List.append(allowed, Method.Head :: Nil)
                else
                    allowed;
                let allowHeader = withHead
                    |> List.distinct
                    |> List.map(m -> "${m}")
                    |> String.intercalate(", ");
                Response.text("Method ${reqMethod} not allowed for ${Request.path(req)}")
                    |> Response.withStatus(Status.methodNotAllowed())
                    |> Response.withHeader("Allow", allowHeader)
            case MatchOutcome.NoMatch =>
                HttpError.notFound("Route not found: ${reqMethod} ${Request.path(req)}")
        }
    }
}
```

```mermaid
flowchart LR
    H["Handler[ef]\nUnit -> Response \ ef"] -->|"Router.toApp\n-(Req, Res) +HttpError"| A["App[ef2]\n(ef - Req - Res) + HttpError"]
    A -->|"Middleware pipeline\n-(Auth, Session, Csrf,\nValidationError, HttpError...)"| P["App[DomainEffects]\nZero IO in type!"]
    P -->|"Main.flix: run { ... } with ...\nor TestEffects.runWebInfra"| IOApp["App[IO] or App[{}]\nAll capabilities discharged"]
    IOApp -->|"Server.serve"| U["Undertow + Virtual Threads"]
```

Every piece of `Router.toApp`'s signature `(ef - Req - Res) + HttpError` tells the truth about what happened at the routing boundary:
- **`- Req - Res`:** Only *after* `lookupTrie` matches a route do `:id` and `*path` parameters exist (`Request.withParams(params, req)`). `Router.toApp` binds `matchedReq` into `Req.runWith` and collects ambient `Res` mutations via `Res.runCollecting`, subtracting both effects from `ef`.
- **`+ HttpError`:** Why does `toApp` *add* `HttpError` instead of returning a hardcoded plain-text `404`? Look at `case MatchOutcome.NoMatch` on lines 362–363: it raises `HttpError.notFound(...)`! That ensures an unmatched URL flows through the *exact same* `Middleware.errorJson`, `Middleware.errorHtml`, or `Middleware.errorNegotiated` boundary as a handler raising `HttpError.notFound("Order 42 not found")`—giving API clients JSON `404`s and browser users styled HTML `404` pages from a single source of truth.
- **Why outer middlewares use `App[ef]`:** Outer middlewares—`Cors.middleware`, `Compression.middleware`, `RateLimiter.middleware`, `Middleware.requestLoggerJson`, `Tracing.middleware`, and `TestClient.get("/notes", app)`—operate on the **entire HTTP exchange**, including `OPTIONS` preflights, `405 Method Not Allowed` responses (where `toApp` automatically advertises `HEAD` in `Allow` whenever `GET` is registered!), and `404` misses that never entered a `Handler`.

> [!NOTE]
> **Why `Server.start` and `Server.serve` Demand `App[IO]`**
> Check [`src/Weft/Server.flix:109`](../src/Weft/Server.flix): `pub def start(cfg: ServerConfig, app: App[IO])`. `App[IO]` expands to `Request -> Response \ IO`—meaning **every single algebraic effect except `IO` must have been subtracted (`-`) to `{}` before `app` touches a socket.** Forgot `Middleware.errorJson`? `HttpError` remains in `ef`—compile error. Added `Mailer` to a password-reset slice three directories away and forgot `Mailer.runWithResend` in `Main.flix`? `Mailer` bubbles through `Router.scope` into `App[{Mailer, IO}]`—compile error. Your `Main.flix` composition root is a mechanically checked proof that zero runtime dependencies were forgotten.

---

## 2. How Flix's Boolean Effect Algebra Typechecks Your App Step by Step

Many engineers hear "algebraic effects" and picture esoteric category theory. In Flix, effect rows are literally **Boolean algebra (sets of capabilities with union `+`, set difference `-`, and empty set `{}`)** solved by Boolean unification during Hindley-Milner type inference.

Because effect sets obey standard Boolean set laws, the compiler knows automatically that:
- **Commutativity:** `{Req, Db, Auth}` ≡ `{Auth, Req, Db}` (order in the type never matters).
- **Idempotence:** `{HttpError} + {HttpError}` ≡ `{HttpError}` (ten helpers raising `HttpError` produce one `HttpError` in the signature).
- **Identity & Annihilation:** `ef + {}` ≡ `ef`, and `(ef + {Req}) - Req` ≡ `ef - Req` (if `ef` did not contain `Req`, subtracting `Req` is a harmless no-op!).

Watch an actual vertical slice evolve through seven pipeline stages so you can read complex Flix effect signatures at a glance:

```text
Stage 1: Leaf route handlers
  listOrders : Unit -> Json \ {Req, Auth, Db, DbError}
  createOrder: Unit -> WithStatus[Json] \ {Req, Res, Auth, ValidationError, HttpError, Db, DbError}
  health     : Unit -> String \ {}

Stage 2: Router union (`Router.get` / `Router.post` compute `ef1 + ef2`)
  authedRouter = Router.empty()                         // Router[{}]
      |> Router.get("/orders", listOrders)              // Router[{Req, Auth, Db, DbError}]
      |> Router.post("/orders", createOrder)            // Router[{Req, Res, Auth, ValidationError, HttpError, Db, DbError}]

Stage 3: Scoped route middleware (`Router.withMiddleware(Auth.session(loadUser))`)
  // Auth.session(loadUser) : Handler[ef1] -> Handler[(ef1 - Auth) + {Session, HttpError} + ef2]
  // (where `loadUser` has effect `ef2`, e.g. `\ {Db, DbError}` or `\ {}`)
  scopedOrders : Router[{Req, Res, Session, ValidationError, HttpError, Db, DbError}]

Stage 4: Merge public routes & compile trie (`Router.toApp`)
  // Router.get("/health", health) adds `{}` (identity!)
  // Router.toApp subtracts `Req` & `Res` and unions `HttpError`:
  rawApp : App[{Session, ValidationError, HttpError, Db, DbError}]

Stage 5: Domain & protocol middleware ring (`src/Weft/Middleware.flix`)
  |> Middleware.dbErrorToHttpSafe      // -DbError +{HttpError, Logger}
                                       // -> App[{Session, ValidationError, HttpError, Db, Logger}]
  |> Session.middleware(cookieCfg)     // -Session +{SessionStore, Clock, Random}
                                       // -> App[{ValidationError, HttpError, Db, Logger, SessionStore, Clock, Random}]
  |> Middleware.validationErrorJson    // -ValidationError
                                       // -> App[{HttpError, Db, Logger, SessionStore, Clock, Random}]
  |> Middleware.errorNegotiated        // -HttpError
                                       // -> App[{Db, Logger, SessionStore, Clock, Random}]
  |> Middleware.requestLoggerJson      // +{Logger, Clock} (idempotent—already present!)
                                       // -> App[{Db, Logger, SessionStore, Clock, Random}]

Stage 6A: Production wiring (`Main.flix`)
  // Postgres.runWith(pool)         : -Db -DbError +IO
  // SessionStore.runWithDb         : -SessionStore +{Db, DbError} (installed inside Postgres.runWith!)
  // Random.runWithSecure(sr)       : -Random +IO
  // Clock / Logger stdlib handlers : -Clock -Logger +IO
  prodApp : App[IO]   // Ready for `Server.serve(cfg, prodApp)`!

Stage 6B: Pure zero-IO test wiring (`TestEffects.runWebInfra` + pure `Db` interpreter)
  testApp : App[{}]   // Runs in < 1ms with zero sockets, zero files, deterministic clock & PRNG!
```

Look closely at **Stage 5** above and notice why ordering middleware pipes in `Middleware.flix` (`src/Weft/Middleware.flix:25-108`) matters semantically even though effect sets are unordered:
- `Middleware.dbErrorToHttpSafe` (`lines 99-100`) subtracts `DbError` and *adds* `{HttpError, Logger}`. Therefore, `Middleware.errorNegotiated` (`lines 45-49`, which subtracts `HttpError`) **must wrap outside** `dbErrorToHttpSafe`! If you invert them—putting `errorNegotiated` inside `dbErrorToHttpSafe`—Flix's type checker immediately catches the bug: `(ef - HttpError - DbError) + {HttpError, Logger}` **re-introduces `HttpError`** into the outer type, refusing to unify with `App[IO]`! The algebra prevents misordered error handlers at compile time.

---

## 3. HTTP Primitives (`Method`, `Status`), `IntoResponse` & `Res.runCollecting` Replay

Before examining failures, inspect the four small files that define how happy-path values become HTTP responses: [`Method.flix`](../src/Weft/Method.flix), [`Status.flix`](../src/Weft/Status.flix), [`IntoResponse.flix`](../src/Weft/IntoResponse.flix), and [`Res.flix`](../src/Weft/Res.flix).

### Open-World Verbs & Ordered Statuses (`Method.flix` & `Status.flix`)

Open [`src/Weft/Method.flix`](../src/Weft/Method.flix) (`lines 1-45`):

```flix
pub enum Method with Eq, Order {
    case Get
    case Post
    case Put
    case Patch
    case Delete
    case Head
    case Options
    case Custom(String)
}
```

Why include `case Custom(String)` instead of returning `Option[Method]` from `Method.parse`? Because real HTTP traffic includes WebDAV verbs (`PROPFIND`, `MKCOL`), Varnish/CDN `PURGE` requests, and arbitrary tokens probed by security scanners. `Method.parse` (`lines 32-43`) trims and uppercases the incoming token (`String.toUpperCase(String.trim(s))`), mapping the seven standard verbs to zero-allocation singleton tags and preserving anything else in `Method.Custom(other)` so `Server.flix` never crashes at the parsing boundary and `Router.toApp` can still reject unregistered custom methods cleanly with `405 Method Not Allowed` (or match them via `Router.route(Method.Custom("PURGE"), ...)`).

Similarly, [`src/Weft/Status.flix`](../src/Weft/Status.flix) (`lines 1-68`) represents status codes as `pub enum Status with Eq, Order { case Status(Int32, String) }`—pairing numeric code and RFC reason phrase (`200` / `"OK"` through `504` / `"Gateway Timeout"`, plus `Status.custom(code, reason)`) and providing category predicates `isSuccess` (`200..299`), `isClientError` (`400..499`), and `isServerError` (`500..599`). Middlewares like `Middleware.requestLogger` (`Middleware.flix:155-168`) branch directly on `isServerError` (`Logger.fatal`), `isClientError` (`Logger.warn`), and `else` (`Logger.info`).

### Happy-Path Polymorphism (`IntoResponse.flix`) + Chronological `Res.runCollecting`

Open [`src/Weft/IntoResponse.flix`](../src/Weft/IntoResponse.flix) (`lines 1-50`):

```flix
pub trait IntoResponse[a] {
    pub def intoResponse(x: a): Response
}

pub enum WithStatus[a] {
    case WithStatus(Status, a)
}

pub def withStatus(st: Status, payload: a): WithStatus[a] =
    WithStatus.WithStatus(st, payload)

instance IntoResponse[Response] {
    pub def intoResponse(r: Response): Response = r
}
instance IntoResponse[String] {
    pub def intoResponse(s: String): Response = Response.text(s)
}
instance IntoResponse[Unit] {
    pub def intoResponse(_: Unit): Response = Response.noContent()
}
instance IntoResponse[Json] {
    pub def intoResponse(j: Json): Response = Response.encodeJson(j)
}
instance IntoResponse[WithStatus[a]] with IntoResponse[a] {
    pub def intoResponse(ws: WithStatus[a]): Response =
        let WithStatus.WithStatus(st, payload) = ws;
        Response.withStatus(st, IntoResponse.intoResponse(payload))
}
```

(Alongside `instance IntoResponse[View]` in [`src/Weft/View.flix:44-47`](../src/Weft/View.flix), which renders `Response.html(Weft.View.render(v))`.)

Now trace **how `IntoResponse` interacts with `Res.runCollecting`** ([`src/Weft/Res.flix:35-65`](../src/Weft/Res.flix)) when `Router.route` (`Router.flix:63-68`) wraps a handler `h: Unit -> a \ ef1` as `() -> IntoResponse.intoResponse(h())`:

```flix
pub def runCollecting(f: Unit -> Response \ ef): Response \ (ef - Res) =
    region rc {
        let ops: Ref[List[ResOp], rc] = Ref.fresh(rc, Nil);
        let res = run {
            f()
        } with handler Res {
            def setHeader(name, value, k) = {
                Ref.transform(xs -> ResOp.SetHeader(name, value) :: xs, ops);
                k()
            }
            def addHeader(name, value, k) = {
                Ref.transform(xs -> ResOp.AddHeader(name, value) :: xs, ops);
                k()
            }
            def setCookie(c, k) = {
                Ref.transform(xs -> ResOp.SetCookie(c) :: xs, ops);
                k()
            }
            def setStatus(st, k) = {
                Ref.transform(xs -> ResOp.SetStatus(st) :: xs, ops);
                k()
            }
        };
        let ordered = List.reverse(Ref.get(ops));
        List.foldLeft((acc, op) -> match op {
            case ResOp.SetHeader(k, v) => Response.withHeader(k, v, acc)
            case ResOp.AddHeader(k, v) => Response.addHeader(k, v, acc)
            case ResOp.SetCookie(c)    => Response.withCookie(c, acc)
            case ResOp.SetStatus(st)   => Response.withStatus(st, acc)
        }, res, ordered)
    }
```

Three subtle invariants live in those thirty lines:
1. **Why `ops` prepends (`op :: xs`) and reverses once (`List.reverse`):** Appending to the tail of a singly linked `List` on every `Res.addHeader` call would be *O*(*N*²). Prepending to a region-local `Ref[List[ResOp], rc]` is *O*(1), and `List.reverse` restores **exact chronological call order** in *O*(*N*) before folding. Without `List.reverse`, calling `Res.setHeader("Cache-Control", "private")` followed by `Res.setHeader("Cache-Control", "no-store")` would replay backward and leave `"private"` as the winner!
2. **Why `Res` replays *after* `IntoResponse.intoResponse(h())`:** Inside `f()`, `h()` runs first (emitting `ResOp` entries into `ops`), then `IntoResponse.intoResponse` constructs the base `200 OK` `Response` (with its default `Content-Type: application/json; charset=utf-8` or `text/html; charset=utf-8`), and *then* `List.foldLeft` applies `ordered` onto `res`. That means calling `Res.setHeader("Content-Type", "application/problem+json")` or `Res.setStatus(Status.accepted())` inside a handler returning `Json` overrides the default `IntoResponse` status/header cleanly, rather than being clobbered by `Response.encodeJson`!
3. **What happens to `Res` operations if `h()` aborts via `HttpError`?** Look at `Router.toApp`: `Res.runCollecting` sits *inside* `App`, whereas `Middleware.errorJson` sits *outside* `App`. If `h()` calls `Res.setCookie(authCookie)` and then hits `HttpError.forbidden("Account suspended")`, the zero-shot `HttpError` unwind jumps straight out past `Res.runCollecting`'s `List.foldLeft`, **discarding uncommitted `Res` cookies and headers automatically** so half-constructed state never leaks onto an error response!

---

## 4. Zero-Shot `Void` Polymorphism: `HttpError`, `ValidationError`, and `DbError`

Why does Weft model happy-path return conversion with a **typeclass** (`IntoResponse`), while modeling errors with **granular algebraic effects** (`HttpError`, `ValidationError`, `DbError`)?

In Rust's Axum or Haskell's Servant, handlers return `Result<T, AppError>`. Across twenty vertical slices, `Result<T, AppError>` forces an unpleasant choice: every slice fails in different ways (`HttpError`, `ValidationErrors`, `DbError`, `MailError`, `StorageError`), so teams inevitably create one giant kitchen-sink `enum AppError` coupling every domain module together—claiming every route can fail with every error in the company.

Open [`src/Weft/HttpError.flix`](../src/Weft/HttpError.flix) (`lines 14-48`) and see how Flix's uninhabited **`Void`** type eliminates `Result` plumbing completely:

```flix
pub eff HttpError {
    def raise(status: Status, message: String): Void
}

pub def notFound(msg: String): a \ HttpError =
    HttpError.raise(Status.notFound(), msg)

pub def unwrapOr(status: Status, msg: String, opt: Option[a]): a \ HttpError =
    match opt {
        case Some(v) => v
        case None    => HttpError.raise(status, msg)
    }
```

In Flix's type system, **`Void` is the uninhabited bottom type** (not C/Java's `void`, which Flix calls `Unit`!). Because no runtime value of type `Void` can ever exist, an expression of type `Void` statically coerces to **any type variable `a`**.
- Inside `unwrapOr`, the `Some(v)` branch has type `a`, and `HttpError.raise(status, msg)` has type `Void`, which unifies seamlessly with `a`!
- Inside `HttpError.runWith` (`HttpError.flix:88-93`):
  ```flix
  pub def runWith(render: (Status, String) -> Response \ ef2, f: Unit -> Response \ ef1): Response \ (ef1 - HttpError) + ef2 =
      run {
          f()
      } with handler HttpError {
          def raise(st, msg, _k) = render(st, msg)
      }
  ```
  Notice the continuation parameter `_k: Void -> Response` is **never called** (and *cannot* be called, because you can never construct a `Void` argument to pass to `_k`!). Calling `HttpError.raise` is statically guaranteed to be a **zero-shot abortive jump** straight to the enclosing `handler HttpError`, which renders JSON (`{"status": 404, "reason": "Not Found", "error": "..."}`), plain text, XSS-safe HTML (`View.page`), or `Accept`-negotiated output (`renderNegotiated`, `lines 55-84`).

### Why `ValidationError` and `DbError` Stay Separate Effects

Now compare [`src/Weft/ValidationError.flix`](../src/Weft/ValidationError.flix) (`lines 1-159`) and [`src/Weft/DbError.flix`](../src/Weft/DbError.flix) (`lines 1-81`):

1. **`ValidationError` carries a multi-field error map (`Map[String, List[String]]`):**
   `HttpError` carries a single `(Status, String)` pair. When a user submits a 6-field checkout form with three invalid inputs, failing on field #1 and forcing three round-trips is terrible UX. `ValidationErrors` accumulates *all* field errors (`ValidationError.add`, `ValidationError.merge` via `Map.unionWith(List.append, ...)`, with `fromMap` stripping empty `Nil` lists so `isEmpty` is exact), and renders two first-class representations:
   - **API Wire JSON (`ValidationError.toJsonResponse`, `lines 104-112`):**
     ```json
     {
       "status": 422,
       "reason": "Unprocessable Entity",
       "error": "Validation failed",
       "errors": {
         "email": ["Must be a valid email address"],
         "qty": ["Must be at least 1"]
       }
     }
     ```
   - **Hypermedia Accessibility (`ValidationError.fieldError`, `lines 118-125`):** Emits `<p class="field-error" role="alert">...</p>` (or `View.Empty` when clean). Because `ValidationError` is distinct from `HttpError`, an HTML/HTMX form route can catch `ValidationError.runWith(errs -> renderCheckoutForm(errs), () -> ...)` *locally* to re-render the form with `422` inline red errors while letting `401 Unauthorized` or `404 Not Found` `HttpError`s bubble untouched to top-level middleware!
2. **`DbError` separates internal SQL diagnostics from public wire messages (`DbError.flix:9-79`):**
   `DbError` classifies failures into a 6-case `Kind` enum (`ConnectionFailed`, `QueryFailed`, `ConstraintViolation`, `ColumnDecodeError`, `MigrationFailed`, `TransactionFailed`). In local tests, `DbError.runToResult` captures `Result[(Kind, String), a]` for assertions; in dev, `DbError.runToHttpError` maps `ConstraintViolation` → `409 Conflict` and others → `500` with full SQL messages; in production, `DbError.runToHttpErrorSafe` (`lines 67-79`) logs the full SQL table/constraint details via `Logger.warn` / `Logger.fatal` and sends **redacted** `"A resource conflict occurred"` / `"Internal database error"` messages to the client so schema internals never leak over HTTP!

---

## 5. Dissecting `TestEffects.flix` & Virtual-Thread Physics on JDK 21

### Inside `TestEffects.flix`: Determinism Without Mocks

Open [`src/Weft/TestEffects.flix`](../src/Weft/TestEffects.flix) (`lines 1-149`). In mainstream frameworks, testing time-sensitive expiry, request duration headers, structured logs, or random tokens requires dependency-injected `IClock` interfaces or flaky `Thread.sleep(1100)` waits. Look at how Weft handles Flix's stdlib `Logger` and `Time.Clock` plus seven framework effects purely in memory:

- **Capturing vs. silencing `Logger` (`lines 17-39`):** Flix's stdlib `Logger` effect passes a `RichString` message (`def log(sev, msg, k)`). `runSilentLogger` resumes `k()` immediately; `runCollectingLogger` opens `region rc`, prepends `(sev, RichString.toString(msg))` into `Ref[List[(Severity, String)], rc]`, and returns `(result, List.reverse(Ref.get(logs)))` so tests can assert exact audit/error logs!
- **Three pure `Clock` interpreters (`lines 45-99`):**
  1. `runFixedClock(millis, f)`: Every `Clock.currentTime(unit)` returns `convertFromMillis(millis, unit)` (converting milliseconds cleanly across `Nanoseconds`, `Microseconds`, `Milliseconds`, `Seconds`, `Minutes`, `Hours`, and `Days` at `lines 139-147`).
  2. `runSteppingClock(startMillis, stepMillis, f)` (`lines 57-69`): Backed by a local `Ref[Int64, rc]`, **every call to `Clock.currentTime` advances the clock by `stepMillis`!** Wrap `Middleware.timingHeader` (which calls `Clock.now()` before and after `app(req)`) inside `runSteppingClock(1_000_000i64, 17i64, ...)`, and `X-Response-Time: 17ms` becomes 100% deterministic across every machine on earth!
  3. `runManualClock(nowMsRef, f)` (`lines 76-99`): Reads from a caller-owned `Ref[Int64, r]` (contributing `+ Read[r]` to the effect row!), letting a single test mint a JWT or session at `t = 0`, call `TestEffects.advanceMinutes(31i64, nowRef)`, and assert instant `401` expiry in `< 0.1ms`!
- **The 9-effect pure infrastructure stack (`runWebInfra`, `lines 119-137`):**
  ```flix
  pub def runWebInfra(
      nowMs: Int64,
      seed: Int64,
      staticAssets: Map[String, Vector[Int8]],
      f: Unit -> a \ ef
  ): (a, List[Span]) \ (ef - Logger - Clock - Random - Tracing - Metrics - SessionStore - Cache - RateLimiter - StaticStore)
  ```
  In one call, `runWebInfra` layers `runStandard(nowMs, seed, ...)` (`Logger` + `Clock` + SplitMix64 `Random.runDeterministic`) around `Tracing.runRecording`, `Metrics.runPure`, `SessionStore.runPure`, `Cache.runPure`, `RateLimiter.runPure`, and `StaticStore.runPureWith`—subtracting **nine** capabilities to `{}` and returning `(result, recordedSpans)` with zero sockets and zero disk I/O!

### Why Algebraic Effects + JDK 21 Virtual Threads Are Multiplicative

Why didn't algebraic effects reshape JVM web frameworks a decade ago? Because **direct-style effects live on the JVM call stack**, and before JDK 21, JVM call stacks were welded 1:1 to OS kernel threads:

```mermaid
flowchart TD
    subgraph OldJVM["Pre-JDK 21 / Node / Rust Async"]
        O1["OS Thread = 1 MiB Kernel Stack"] --> O2["Cannot Block on JDBC / HTTP"]
        O2 --> O3["Reactive Monads (Mono) or async/await Coloring"]
        O3 --> O4["Broken Stack Traces & Contagious Function Signatures"]
    end
    subgraph LoomFlix["Flix 0.82.3 + JDK 21 Virtual Threads"]
        N1["Virtual Thread = ~400 B Heap Continuation"] --> N2["Direct-Style Socket/Lock Wait Unmounts Carrier"]
        N3["Boolean Algebraic Effect Rows {Req, Db, Auth}"] --> N4["Zero Monad Transformers · Compile-Time Wiring"]
        N2 --> N5["Same Direct-Style App Runs Pure (<1ms) & Pooled JDBC"]
    end
```

To maintain Weft confidently on JDK 21, keep the exact **mounting / unmounting vs. carrier-pinning** rules in your head:
1. **What unmounts cleanly:** A JDK 21 virtual thread is a heap-allocated `jdk.internal.vm.Continuation` scheduled onto a small `ForkJoinPool` of OS carrier threads (roughly one per CPU core). Whenever a virtual thread hits a Loom-aware blocking point in the JDK—reading/writing TCP sockets (such as `org.postgresql:postgresql`'s pure-Java Type-4 JDBC socket reads or `java.net.http.HttpClient`), acquiring a `java.util.concurrent.locks.ReentrantLock`, waiting on a `Semaphore.tryAcquire`, `CountDownLatch.await`, `ArrayBlockingQueue.poll`, or `Thread.sleep`—the JVM copies the active stack frames onto the heap and **unmounts** the virtual thread in nanoseconds, freeing the OS carrier thread for other requests.
2. **What pins the carrier thread on JDK 21:** Two things prevent unmounting on JDK 21 (prior to JDK 24's JEP 491):
   - **Blocking inside a `synchronized` block or method:** The JVM tracks `synchronized` object monitors on the OS carrier thread rather than the virtual continuation. That is why **Weft contains zero `synchronized` blocks**—every lock in `SyncCell`, `ConnectionPool`, `TlsLoader`, `UndertowWs`, and `PgTestServer` uses `ReentrantLock`!
   - **Native JNI stack frames:** Calling across a C JNI boundary (like `org.xerial:sqlite-jdbc`'s native libsqlite C frames) pins the carrier for the duration of the C call. For embedded local SQLite WAL (`busy_timeout = 5000ms`, microsecond local page-cache reads), microsecond JNI calls are fast and harmless; for network-bound multi-millisecond database waits across thousands of concurrent requests, `org.postgresql:postgresql` is 100% pure Java over NIO sockets and unmounts cleanly on every network packet wait!

---

## 6. Honest Comparison, Six-Layer Architecture & The Three Golden Laws

### Honest Comparison Against Six Mainstream Web Stacks

| Dimension | Spring Boot (Java/Kotlin) | Axum + Tower (Rust) | Rails / Django (Ruby/Python) | Phoenix + Plug (Elixir) | Fastify + Zod / tRPC (TS) | Servant / MTL (Haskell) | **Weft (Flix + JDK 21)** |
|---|---|---|---|---|---|---|---|
| **Capability Wiring** | Runtime DI graph + classpath scan + CGLIB proxies | `State<S>` / `Extension<T>` extractors + Tower `Service` traits | Global singletons, `CurrentAttributes`, monkey-patching | Explicit `conn` pipe + named OTP processes | Module imports, plugin decorators (`decorateRequest`) | `ReaderT` + `Monad*` typeclasses | **Compile-time Boolean effect rows (`run { ... } with ...`)** — zero DI container, zero reflection |
| **Concurrency Model** | Thread pool or JDK 21 virtual threads | `async`/`await` Tokio state machines (`Send + Sync + 'static`) | OS threads / forked workers (GVL / GIL) | Preemptive BEAM lightweight processes | Single-threaded V8 event loop (`async`/`await`) | GHC green threads (`IO`) | **JDK 21 virtual threads over Undertow XNIO** (direct-style sequential code) |
| **Contracts, Forms & OpenAPI** | Jackson DTOs + Jakarta Validation + SpringDoc + jqwik (4 layers) | `serde` + `validator` + `utoipa` proc-macros + `proptest` (4 layers) | Strong params + form helpers + RSpec OpenAPI gems | `Ecto.Changeset` + `Phoenix.Component.form` + `open_api_spex` | Zod unifies JSON + TS types; HTML forms & `422` SSR need separate wiring | Type-level `:>` DSL + separate `FromJSON`/`ToSchema`/`Arbitrary` | **One reified `Codec[a]` value** drives JSON, URL-encoded forms, `FormView` `422` HTML, OpenAPI 3.1, and `ContractFuzz` |
| **SQL & Schema Parity** | Hibernate/JPA or jOOQ codegen + Flyway | `sqlx` compile-time query check or SeaORM + migrations | ActiveRecord / Django ORM auto-migrations | `Ecto.Query` + `Ecto.Migration` (gold standard) | Prisma / Drizzle codegen + push/migrate | Persistent / Beam / Opaleye | **Composable `Weft.Sql.*` AST + `TableCodec` + two-way live `Schema.verifyAllStrict` & zero-downtime diff linter** |
| **Fast vs. Real E2E Tests** | Fast Mockito mocks *or* slow `@SpringBootTest` + Docker | Fast mocks *or* `#[sqlx::test]` per-test DB | Factory specs against real DB (slow past 200 specs) | `Ecto.Adapters.SQL.Sandbox` (~ms rollback tests!) | Supertest + mocked DB *or* slow truncation | `IO` specs or custom MTL interpreters | **Identical HTTP E2E test runs Pure in-memory (<1ms) *and* Real SQLite WAL / <2ms PG savepoint rollback** |
| **Product Spec Drift** | Separate Gherkin / Jira / Confluence | Rustdoc / separate QA docs | Cucumber / RSpec | ExUnit docs | Playwright / Storybook | Hspec | **Zero-JS `/_behaviors` Living Portal + PR Markdown emitted directly by `@Test`** |
| **Honest Costs & Limits** | Slow boot, hidden proxy traps (`this.` bypasses `@Transactional`) | Steep `Service`/`Handler` trait-bound errors, long compile times | Runtime `NoMethodError`, untyped refactors, ambient side effects | Dynamic typing misses structural field renames | Weak 64-bit integer/decimal discipline, npm churn | Steep type-level error diagnostics | **Small Flix ecosystem, explicit Java FFI casts, no macros or existentials, 64 KiB JVM `applyFrame` closure limit** |

> [!IMPORTANT]
> **What Weft Deliberately Borrows—and Rejects**
> Weft's closest spiritual cousins are **Elixir's Phoenix/Ecto** (hypermedia productivity, composable query builders, millisecond SQL sandboxed tests) and **Zod / Servant** (single-source-of-truth contracts). What Flix adds to Phoenix is **sound static typing + compile-time capability tracking**; what Weft subtracts from Servant and Rust is **type-level operator gymnastics and opaque proc-macros**, implementing `Codec`, `TableCodec`, `Endpoint`, and `Admin` as ordinary inspectable runtime values so compiler errors stay readable by human beings.

### Tracing One Request Through the Six Dependency Strata

With 130 `.flix` modules under `src/Weft/` (131 `.flix` files in `src/` including [`src/Weft.flix`](../src/Weft.flix)), never view the codebase as a flat directory. Every file belongs to one of **six strict dependency strata** where lower layers never import higher ones:

```mermaid
flowchart TD
    L5["Layer 5: Verification, Admin & Developer Portals\nBehavior, BehaviorRunner, BehaviorUi, ContractFuzz, Admin.*, TestClient, TestSession, DbTest"] --> L4
    L4["Layer 4: Runtime Engines & Observability\nServer, WebSocket, JobWorker, Scheduler, S3Storage, OAuth2, Tracing, Metrics, Health"] --> L3
    L3["Layer 3: Persistence, Wire Protocols & Security Middlewares\nDb.*, Sql.*, Migration, Redis.*, HttpClient, Auth, Session, Csrf, Jwt, RateLimiter, StaticFiles"] --> L2
    L2["Layer 2: Unified Contracts, Hypermedia & Routing\nCodec, Codec.Form, Codec.Gen, Endpoint, OpenApi, View, Htmx, FormView, Router, Middleware"] --> L1
    L1["Layer 1: Pure HTTP & Cryptographic Value Primitives\nMethod, Status, Headers, Cookie, Body, Request, Response, Url, Mime, IpAddr, Crypto, Validate"] --> L0
    L0["Layer 0: Quarantined JVM Interop Escape Hatches\nWeft.Internal (SyncCell, SafeFs, TlsLoader, UndertowWs, PgTestServer)"]
```

Trace a live `POST /orders` request from top to bottom:
1. **Layer 4 (`Server.flix`):** Undertow's XNIO selector reads headers, verifies `Content-Length <= maxBodyBytes`, and dispatches onto a JDK 21 virtual thread. `readBoundedChannel` reads the form body against a 15-second monotonic `nanoTime()` deadline into an immutable **Layer 1** `Request`.
2. **Layer 4 (`Tracing` & `Metrics`):** `Tracing.middleware` parses W3C `traceparent` (or mints a 128-bit `traceId`) and installs a lexical `Tracing` handler; `Metrics.middleware` increments `weft_http_requests_in_flight`.
3. **Layer 3 (`Session` & `Csrf`):** `Session.middleware` verifies the purpose-scoped HMAC cookie (`Crypto`, `Cookie`) and loads session keys lazily from `SessionStore`; `Csrf.middleware` verifies `Sec-Fetch-Site` / `Origin` and constant-time matches `_csrf`.
4. **Layer 2 (`Router` & `Codec`):** `Router.toApp` walks the compiled `TrieNode` in *O*(path depth), discharges `Req` and `Res`, and invokes your handler. `Codec.decodeFormMap` pivots form fields through `Json` (`Codec/Form.flix`) and accumulates any field errors via `Validate`.
5. **Layer 3 (`Db`, `Sql`, `JobStore`):** Inside `Db.transactionHttp`, `Postgres.runWith` pins one pooled connection (`ConnectionPool`), runs typed `Weft.Sql.*` queries, and enqueues an outbox job (`JobQueue.dispatchTyped`) inside a nested `SAVEPOINT` on that **same** JDBC transaction—while `Tracing.dbMiddleware` and `Tracing.jobQueueMiddleware` record SQL spans and stamp `traceparent` onto `_weft_jobs`!
6. **Layer 2 → Layer 4 (`View` / `Htmx` → `Server`):** `Htmx.fragmentOrRedirect` renders XSS-safe HTML via `View.render` (appending `Vary: HX-Request`), `Session.middleware` persists dirty session keys, `Compression.middleware` gzips bodies ≥ 256 bytes, and the virtual thread writes the response back to Undertow.

### The Three Golden Laws of Weft Maintenance

Tape these three rules above your workbench before editing any module in `src/Weft/`:

1. **One Pure State Machine, Three Effect Handlers (`runPure`, `runInMemory`, `runWith<Driver>`).**
   Every stateful capability (`Cache`, `SessionStore`, `RateLimiter`, `JobStore`, `ScheduleStore`, `Storage`, `PubSub`) expresses its core transition logic as pure functions `s -> (a, s)`, then mounts that *exact* logic inside `region rc { Ref.fresh(rc, ...) }` for `runPure` (deterministic zero-IO tests), `SyncCell[s]` (or `ConcurrentHashMap` + `ReentrantLock`) for `runInMemory` (single-node virtual threads), and SQL/Redis/S3 for multi-node clusters.
2. **Outer Resource Drivers Return `Result` Across the `eff` Boundary; Public Call-Site Wrappers Raise Abortive Effects.**
   Never call `DbError.raise` or `HttpError.payloadTooLarge` *inside* an outer `Postgres.runWith` or `RequestStream.runFromInputStream` handler! Raising an effect inside an outer handler unwinds *outward* from where that outer handler was installed in `Main.flix`, **jumping right past** inner `Db.transaction` rollbacks and `.tmp` file cleanups. Always resume `k(Err(...))` across the driver effect and unwrap into `DbError.raise` or `HttpError.raise` at the caller's lexical site.
3. **Three Maven Jars—No More.**

> [!WARNING]
> **Guard `flix.toml` Like a Hawk**
> Open [`flix.toml`](../flix.toml) (`lines 1-9`): Weft's entire external dependency tree is **`org.xerial:sqlite-jdbc:3.47.1.0`**, **`org.postgresql:postgresql:42.7.4`**, and **`io.undertow:undertow-core:2.3.18.Final`**. Every Java jar you resist adding is a dependency that can never trigger `NoSuchMethodError` diamond conflicts in downstream Flix apps, never hide `synchronized` carrier-pinning monitors on virtual threads, and never smuggle `ThreadLocal` assumptions that break algebraic effect composition.

Now let's drop down to Layer 0 and Layer 1 in Chapter 02 and examine every representation invariant, cast tier, region lifetime rule, and JVM bytecode state machine that lets Flix command the JVM cleanly.

---

[Table of Contents](README.md) · [Next: Chapter 02 →](02-speaking-jvm-from-flix.md)
