[← Previous: Chapter 05](05-realtime-websockets-pubsub-and-sse.md) · [Table of Contents](README.md) · [Next: Chapter 07 →](07-inside-codec-and-gen.md)

*Part II · Request Flow, Unified Wire Contracts & Hypermedia · Chapter 06*

# The Effect-Accumulating Radix Router, `Accept` Negotiation & Scoped Middleware

> *In most routers, registering a route adds an entry to a lookup table. In Weft, registering a route also updates a compile-time proof of every capability your server must provide before it is allowed to bind a port.*

Open [`src/Weft/Router.flix`](../src/Weft/Router.flix) (`547` lines) alongside [`src/Weft/Req.flix`](../src/Weft/Req.flix) (`230` lines), [`src/Weft/Res.flix`](../src/Weft/Res.flix) (`67` lines), [`src/Weft/Accept.flix`](../src/Weft/Accept.flix) (`158` lines), [`src/Weft/Cors.flix`](../src/Weft/Cors.flix) (`170` lines), and [`src/Weft/Middleware.flix`](../src/Weft/Middleware.flix) (`309` lines).

Together, these six modules form the central switchboard of every Weft application. They look compact—1,481 lines across all six files—yet they quietly solve six subtle engineering problems that trip up handwritten and mainstream routers alike:

1. **Compile-time capability accounting:** Unioning the Boolean algebraic effect rows (`ef1 + ef2`) of heterogeneous routes and subtracting effects (`Router.withMiddleware`) on scoped sub-trees before mounting.
2. **Keeping Boolean effect unification *O*(1) at scale:** Preventing nested closure towers and exponential Boolean constraint trees when an application grows past 130 routes and 25 domain effects.
3. **Zero-drift contract retention:** Preserving and prefixing `EndpointMeta` across `Router.prefix` and `Router.scope` so `Router.toOpenApi` and `ContractFuzz` always reflect the exact live dispatch table.
4. **Conflict-free trie compilation:** Supporting multiple distinct `:param` names at the same path depth *and* suffix patterns after `*wildcard`s (`/repos/*repoPath/blob/:sha`).
5. **Backtracking without losing `405 Allow` headers:** Merging overlapping literal, `:param`, and `*wildcard` branches through a 4-state `MatchOutcome` lattice while auto-synthesizing `HEAD` from `GET` with exact `Content-Length` headers.
6. **RFC-accurate content negotiation, CORS preflights, and correlation hygiene:** Handling `q=0` exclusions, `curl`'s `Accept: */*` quirk, strict 3-way `OPTIONS` preflight checks, and `X-Request-Id` header/log-injection guards.

Let's walk through every module from top to bottom.

---

## 1. Two-Phase Router Construction: Reversed Build List → Immutable Radix Trie

Why doesn't `Router.get("/users/:id", showUser, r)` insert directly into a radix trie on every `|>` call?

Trace everything that happens to a sub-router *before* `Router.toApp` is ever called:
- `Router.withMiddleware(Auth.session(loadUser), adminSub)` (`Router.flix:199-205`) maps over every handler in `adminSub`, transforming its static type from `Router[ef1]` to `Router[(ef1 - Auth) + {Session, HttpError} + ef2]` (where `ef2` is any effect used by `loadUser`, or `{}` when pure).
- `Router.prefix("/api/v1", apiSub)` (`Router.flix:170-178`) prepends `"/api/v1"` onto every route pattern, recompiles its path segments, *and* updates every embedded `EndpointMeta` via `Endpoint.prefixMeta`.
- `Router.endpoints(fullRouter)` and `Router.describe(fullRouter)` (`Router.flix:211-233`) inspect routes in **exact registration order** for Swagger UI and startup banners.

Mutating or rebuilding a multi-way prefix tree on every `prefix`, `scope`, and `withMiddleware` call would scramble registration order and allocate throwaway maps. Instead, `Router[ef]` cleanly separates **declaration** from **compilation** (`Router.flix:28-47`):

```flix
pub enum Router[ef: Eff] {
    case Router(List[Route[ef]])    // Stored in REVERSE registration order!
}

enum PathSegment {
    case Literal(String)
    case Param(String)
    case Wildcard(String)
}

enum Route[ef: Eff] {
    case Route(Option[Method], String, List[PathSegment], Option[EndpointMeta], Handler[ef])
}
```

Inspect the core construction and scoping functions (`Router.flix:63-68, 141-191, 370-391`) verbatim:

```flix
pub def route(method: Method, pattern: String, h: Unit -> a \ ef1, router: Router[ef2]): Router[ef1 + ef2] with IntoResponse[a] = {
    let normalized = Url.normalizePath(pattern);
    let autoMeta = if (String.contains({substr = "*"}, normalized)) None
                   else Some(Endpoint.meta(Endpoint.make(method, normalized) |> Endpoint.rawResponse(Status.ok())));
    addEntry(Some(method), normalized, autoMeta, () -> IntoResponse.intoResponse(h()), router)
}

pub def merge(other: Router[ef2], base: Router[ef1]): Router[ef1 + ef2] =
    let Router.Router(revBase) = base;
    let Router.Router(revOther) = other;
    let wBase: List[Route[ef1 + ef2]] = unchecked_cast(revBase as List[Route[ef1 + ef2]]);
    let wOther: List[Route[ef1 + ef2]] = unchecked_cast(revOther as List[Route[ef1 + ef2]]);
    Router.Router(List.append(wOther, wBase))

pub def prefix(p: String, sub: Router[ef]): Router[ef] =
    let Router.Router(rs) = sub;
    let prefixed = List.map(r -> {
        let Route.Route(m, pat, _, metaOpt, h) = r;
        let full = Url.joinPaths(p, pat);
        let nextMeta = Option.map(Endpoint.prefixMeta(p), metaOpt);
        Route.Route(m, full, compilePattern(full), nextMeta, h)
    }, rs);
    Router.Router(prefixed)

pub def scope(p: String, sub: Router[ef2], base: Router[ef1]): Router[ef1 + ef2] =
    merge(prefix(p, sub), base)
```

Three invariant details stand out immediately:
1. ***O*(1) registration & priority-preserving `merge`:** `addEntry` (`lines 370-381`) prepends `newRoute :: widened` in *O*(1). Because both `revBase` and `revOther` are stored in reverse registration order, `List.append(wOther, wBase)` places `wOther` at the front of the reversed list—so when `List.reverse` runs once inside `Router.toApp` (`line 327`), all routes in `base` appear strictly ahead of `other`!
2. **Prefix propagation to both segments and `EndpointMeta`:** Notice `prefix` calls `Url.joinPaths(p, pat)`, re-runs `compilePattern(full)` (`lines 383-391`, turning `":id"` into `PathSegment.Param("id")`, `"*rest"` into `PathSegment.Wildcard("rest")`, and everything else into `PathSegment.Literal`), *and* maps `Endpoint.prefixMeta(p)` over `metaOpt`. You can nest `scope("/v1", ... |> scope("/admin", adminSub))` three levels deep, and `Router.toOpenApi` plus `ContractFuzz` sample URLs automatically reflect `"/v1/admin/..."`!
3. **No dark routes in OpenAPI (`autoMeta`):** Even when a developer registers a quick `Router.get("/healthz", () -> "ok")` without building an explicit `Endpoint[inp, out]`, `Router.route` synthesizes a baseline `EndpointMeta` (unless the path contains a `*` wildcard, since `Router.any("/static/*file", ...)` mounts directory catch-alls).

---

## 2. Scoped Capability Discharge & The *O*(1) Boolean Unification Law

Watch the static type of a router evolve as routes and scoped middlewares compose:

```flix
// 1. Pure empty router: Router[{}]
let staffRoutes = Router.empty()
    |> Router.get("/orders", listOrders)          // Router[{Req, Auth, OrderStore}]
    |> Router.post("/orders/:id/refund", refund)  // Router[{Req, Auth, OrderStore, PaymentGateway, HttpError}]
    |> Router.withMiddleware(                     // Discharges `Auth`, introduces `Session` + `HttpError`!
        Auth.session(resolveStaffPrincipal)
    );
// Type of staffRoutes: Router[{Req, Session, OrderStore, PaymentGateway, HttpError}]
// Notice `Auth` has vanished from the type!

let appRouter = Router.empty()
    |> Router.get("/healthz", () -> "ok")         // Router[{}]
    |> Router.scope("/staff", staffRoutes);       // Router[{Req, Session, OrderStore, PaymentGateway, HttpError}]
```

Compare this against mainstream routing & middleware architectures:

| Framework | How Scoped Route Guards Work | What Goes Wrong in Practice |
|---|---|---|
| **Axum + Tower (Rust)** | `Router::new().route(...).route_layer(from_fn(auth_mw))` inserts `Extension<User>` into untyped `http::Extensions` map | Mounting a handler taking `Extension<User>` onto a router *without* `auth_mw` **compiles cleanly** and fails with `500 Missing request extension` at runtime! |
| **Phoenix (`Plug.Router`)** | `scope "/staff" do pipe_through [:browser, :require_staff] ... end` mutates `conn.assigns` | Omitting `:require_staff` on a new `scope` block compiles cleanly; caught only if QA writes an unauthenticated test for that exact route. |
| **Spring Security** | Centralized `SecurityFilterChain` Ant/regex matcher (`requestMatchers("/staff/**").hasRole(...)`) lives in a separate config file | Renaming `/staff/orders` to `/backoffice/orders` in a controller silently drops it out of the `/staff/**` matcher unless the separate security config is updated in lockstep! |
| **Weft (`Router[ef]`)** | `Auth.userId()` requires `\ Auth`; `Auth.session(...)` subtracts `- Auth` via `Router.withMiddleware` | **Compile-time impossibility:** Any route calling `Auth.*` carries `Auth` in its effect row; `Server.serve` rejects the program at compile time until an `Auth` middleware wraps that route. |

### Why Naive `checked_ecast` Wrapping Blows Up at 130 Routes—and How `widen` + `concat` Cure It

When we scaled **Weft Electronics** (`examples/ecommerce/`) past 130 routes across **25 distinct bounded-context effects**, we uncovered a deep compiler & runtime lesson that every Weft maintainer should know by heart.

Suppose `addEntry` widened existing routes without `unchecked_cast` by wrapping every previously registered handler in a new closure:

```flix
// NEVER DO THIS IN Router.flix!
let widened = List.map(match Route.Route(m, p, s, meta, oldH) ->
    Route.Route(m, p, s, meta, () -> checked_ecast(oldH())), existing);
```

At 10 routes, everything feels instant. At 130 routes across 25 effects, two things explode:
1. **Quadratic closure wrapping (`1 + 2 + ... + 129 = 8,385` wrapper allocations at boot, 129-deep call stack on route #1):** Every `|>` allocates a brand-new `List` and wraps route #1 in yet another `() -> checked_ecast(...)` thunk!
2. **NP-hard Boolean algebra unification:** Chaining 130 heterogeneous `|> Router.get(...)` calls forces Flix's type checker to construct and unify a 130-variable symbolic Boolean set equation `ef1 + (ef2 + (ef3 + ... + ef130))`. Unlike structural Hindley-Milner type unification (near-linear via Union-Find), **Boolean ring unification is NP-hard** because `+` is associative, commutative, and idempotent!

Look at `addEntry` (`Router.flix:370-381`) alongside `widen` and `concat` (`Router.flix:152-165`):

```flix
pub def widen(router: Router[ef1]): Router[ef1 + ef2] =
    unchecked_cast(router as Router[ef1 + ef2])

pub def concat(routers: List[Router[ef]]): Router[ef] = {
    let revCombined = List.foldLeft((acc, router) -> {
        let Router.Router(revRs) = router;
        List.append(revRs, acc)
    }, Nil, routers);
    Router.Router(revCombined)
}
```

- Because Flix erases effect rows completely at JVM bytecode generation (`Handler[ef1]` and `Handler[ef1 + ef2]` are the exact same JVM function interface), `unchecked_cast` in `addEntry`, `merge`, and `widen` widens a `Route` or `Router` in ***O*(1) time with zero wrapper closures** (while preserving 100% static soundness, since `ef1 <= ef1 + ef2` is a Boolean tautology!).
- Better still, in large multi-module apps, giving your application effect row a `type alias AppEffects = { ... }` and assembling sub-routers via `Router.concat((CatalogRoutes.routes() |> Router.widen) :: (CartRoutes.routes() |> Router.widen) :: Nil)` lets Flix check each slice (`SliceEffects <= AppEffects`) independently in *O*(1) and concatenate homogeneous `List[Router[AppEffects]]` with **zero cross-slice Boolean equations**!

---

## 3. Verbatim Walkthrough: `TrieNode[ef]`, `insertIntoTrie` & Multi-Name `:param`s

Now let's read the compiled trie machinery in `Router.flix:249-302` line by line:

```flix
enum TrieNode[ef: Eff] {
    case TrieNode({
        literals  = Map[String, TrieNode[ef]],
        params    = List[(String, TrieNode[ef])],
        wildcards = List[(String, List[PathSegment], Option[Method], Handler[ef])],
        handlers  = List[(Option[Method], Handler[ef])]
    })
}

def insertIntoTrie(
    segs: List[PathSegment],
    mOpt: Option[Method],
    h: Handler[ef],
    node: TrieNode[ef]
): TrieNode[ef] = {
    let TrieNode.TrieNode(n) = node;
    match segs {
        case Nil =>
            TrieNode.TrieNode({ handlers = List.append(n#handlers, (mOpt, h) :: Nil) | n })
        case PathSegment.Wildcard(name) :: suffixSegs =>
            TrieNode.TrieNode({ wildcards = List.append(n#wildcards, (name, suffixSegs, mOpt, h) :: Nil) | n })
        case PathSegment.Literal(lit) :: rest =>
            let child = Map.getWithDefault(lit, emptyNode(), n#literals);
            let updated = insertIntoTrie(rest, mOpt, h, child);
            TrieNode.TrieNode({ literals = Map.insert(lit, updated, n#literals) | n })
        case PathSegment.Param(pName) :: rest =>
            def updateParam(ps: List[(String, TrieNode[ef])], found: Bool, acc: List[(String, TrieNode[ef])]): List[(String, TrieNode[ef])] =
                match ps {
                    case Nil =>
                        if (found) List.reverse(acc)
                        else List.reverse((pName, insertIntoTrie(rest, mOpt, h, emptyNode())) :: acc)
                    case (k, child) :: tail =>
                        if (k == pName and not found)
                            updateParam(tail, true, (k, insertIntoTrie(rest, mOpt, h, child)) :: acc)
                        else
                            updateParam(tail, found, (k, child) :: acc)
                };
            TrieNode.TrieNode({ params = updateParam(n#params, false, Nil) | n })
    }
}
```

Study how each of the four `TrieNode` fields earns its keep:
1. **`literals: Map[String, TrieNode[ef]]`:** Balanced persistent tree map keyed by exact path segment (`"users"`, `"orders"`), giving *O*(log *k*) lookup at each depth regardless of whether a node has 3 or 300 literal children.
2. **`params: List[(String, TrieNode[ef])]` (`updateParam`):**
   In Go's `httprouter` and Rust's `matchit` (used by Axum), mounting `GET /orgs/:orgSlug/repos` in one module and `GET /orgs/:orgId/billing` in another **panics at startup** (`conflict: :orgId conflicts with :orgSlug`) because each tree node allows only *one* parameter child name.
   In Weft, `updateParam` merges routes that share the same parameter name (`k == pName`) into a single shared child `TrieNode` (so `GET /orgs/:orgId/profile` and `GET /orgs/:orgId/billing` still dispatch `"profile"` vs `"billing"` in *O*(log *k*) via the child's `literals` map!), while preserving distinct parameter names (`"orgSlug"` vs `"orgId"`) as separate ordered entries in `params`.
3. **`wildcards: List[(String, List[PathSegment], Option[Method], Handler[ef])]`:**
   Instead of throwing an error if segments appear *after* `*wildcard`, `case PathSegment.Wildcard(name) :: suffixSegs` captures the entire remaining pattern `suffixSegs` alongside `name`! That enables expressive GitHub/S3-style routes like `GET /repos/*repoPath/blob/:sha` where `*repoPath` greedily absorbs `"team/monorepo"` while `:sha` still captures `"a1b2c3d"`.
4. **`handlers: List[(Option[Method], Handler[ef])]`:**
   Appends `(mOpt, h)` in exact registration order (`mOpt == None` represents `Router.any`).

---

## 4. Dissecting `lookupTrie`, `evalWildcards` & A Concrete Backtracking Trace

Read `evalHandlers`, `matchSuffixSegments`, `evalWildcards`, and `lookupTrie` (`Router.flix:411-545`) alongside `mergeOutcome` (`Router.flix:393-409`):

```flix
enum MatchOutcome[ef: Eff] {
    case ExactMatch(Handler[ef], Map[String, String])
    case HeadFallback(Handler[ef], Map[String, String])
    case WrongMethod(List[Method])
    case NoMatch
}
```

```mermaid
flowchart TD
    E["1. ExactMatch(handler, params) — Short-Circuits Immediately"] --> H["2. HeadFallback(getHandler, params) — Runs GET, sets Content-Length, strips Body"]
    H --> W["3. WrongMethod(allowedMethods) — Unions methods across ALL matching path branches"]
    W --> N["4. NoMatch — Raises HttpError.notFound"]
```

Let's inspect the three core dispatch engines inside `Router.flix`:

1. **`evalHandlers` (`lines 411-442`):**
   Walks `node#handlers` for a path-matched node:
   - If `mOpt == None` (`Router.any`) or `mOpt == Some(reqMethod)`, it returns `MatchOutcome.ExactMatch(h, params)` immediately.
   - If `mOpt == Some(Method.Get)` and `reqMethod == Method.Head`, it records the *first* `GET` handler as `headCand = Some((h, params))` **and continues scanning `rest`!** Why keep scanning instead of returning `HeadFallback` immediately? Because the user might have registered an explicit `Router.head("/files/:id", customHead)` *after* `Router.get("/files/:id", fullDownload)`—and if an explicit `HEAD` route exists in `rest`, it must win as `ExactMatch` over `HeadFallback`!
   - Otherwise, it prepends `m :: allowed` so `WrongMethod(List.reverse(ms))` preserves registration order.
2. **`evalWildcards` + `matchSuffixSegments` (`lines 444-499`):**
   For each `(wName, suffixSegs, mOpt, h)` on `node#wildcards`:
   - When `suffixSegs == Nil` (standard trailing `/static/*filepath`), `String.intercalate("/", restSegs)` joins all remaining segments (binding `""` when `restSegs == Nil`, note that `lookupTrie` at `lines 511-515` checks `evalWildcards(reqMethod, Nil, params, n#wildcards)` even at `segs == Nil` so `/static/*filepath` also matches `/static`!).
   - When `suffixSegs` is non-empty (length `sufLen`), `evalWildcards` verifies `restLen >= sufLen`, computes `wildCount = restLen - sufLen`, binds `List.take(wildCount, restSegs)` joined by `"/"` to `wName`, and matches `List.drop(wildCount, restSegs)` against `suffixSegs` via `matchSuffixSegments` (which supports `Literal`, `Param`, and even a final nested `Wildcard`!).
3. **`HEAD` Content-Length Preservation in `Router.toApp` (`lines 336-348`):**
   Look at what happens when `lookupTrie` returns `MatchOutcome.HeadFallback(h, params)`:

```flix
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
```

   Per RFC 9110 §9.3.2, a `HEAD` response should send the **exact `Content-Length` that `GET` would have sent**, with zero body bytes on the wire. If you stripped `Body.empty()` *before* measuring `Body.byteLength`, Undertow would see an empty body and emit `Content-Length: 0`—breaking HTTP download managers and CDN pre-checks! Weft computes `Body.byteLength(Response.bodyValue(res))` first (skipping `Response.isStream(res)` where length is chunked/unknown) and replaces the body with `Body.empty()` last.

### Concrete Step-by-Step Trace Through `lookupTrie`

Suppose a router compiles these four overlapping routes:
1. `POST /repos/import` (`Literal("repos") :: Literal("import")`)
2. `GET /repos/:slug` (`Literal("repos") :: Param("slug")`)
3. `DELETE /repos/:repoId` (`Literal("repos") :: Param("repoId")`)
4. `PATCH /repos/*repoPath/acl` (`Literal("repos") :: Wildcard("repoPath") :: Literal("acl")`)

Trace two tricky requests through `lookupTrie` (`Router.flix:501-545`):

- **Trace A: `GET /repos/import`**
  1. Depth 0 (`seg = "repos"`): `Map.get("repos", root#literals)` hits the `"repos"` `TrieNode`.
  2. Depth 1 (`seg = "import"`):
     - **Step 1 (`literals`):** `Map.get("import", node#literals)` hits route #1's leaf node! `walk(Nil, importChild, Map#{})` calls `evalHandlers(Get, Map#{}, (Some(Post), h1) :: Nil)` → returns `WrongMethod(Post :: Nil)`.
     - Because `litOut` is **not** `ExactMatch`, `lookupTrie` does **not** fail with `405` yet—it backtracks into `tryParams(node#params, WrongMethod(Post :: Nil))`!
     - **Step 2 (`params`):** First entry in `node#params` is `("slug", slugChild)`. `walk(Nil, slugChild, Map#{"slug" => "import"})` calls `evalHandlers(Get, ...)` → returns `ExactMatch(h2, Map#{"slug" => "import"})`!
     - `mergeOutcome(WrongMethod(Post :: Nil), ExactMatch(h2, ...))` evaluates to `ExactMatch(h2, Map#{"slug" => "import"})` and **short-circuits immediately** without touching `("repoId", ...)` or `wildcards`!
- **Trace B: `PUT /repos/import`**
  1. Depth 1 `literals` (`"import"`) yields `WrongMethod(Post :: Nil)`.
  2. Depth 1 `params` entry 1 (`:slug`) yields `WrongMethod(Get :: Nil)` → `mergeOutcome` unions them into `WrongMethod(Post :: Get :: Nil)`.
  3. Depth 1 `params` entry 2 (`:repoId`) yields `WrongMethod(Delete :: Nil)` → `mergeOutcome` unions them into `WrongMethod(Post :: Get :: Delete :: Nil)`.
  4. Depth 1 `wildcards` (`*repoPath` + `Literal("acl")`): `restSegs = "import" :: Nil` (`restLen = 1`, `sufLen = 1`), so `wildSegs = Nil`, `tailSegs = "import" :: Nil`; `matchSuffixSegments("import" :: Nil, Literal("acl") :: Nil)` returns `None` (no path match, so `PATCH` is *not* added!).
  5. `Router.toApp` (`lines 349-359`) sees `Method.Get` inside `allowed`, appends synthesized `Method.Head`, deduplicates via `List.distinct`, and returns `405 Method Not Allowed` with **`Allow: POST, GET, DELETE, HEAD`**!

---

## 5. Ambient Request & Response Effects: `Weft.Req` & `Weft.Res`

Once `Router.toApp` matches a route, it binds the request and discharges both `Req` and `Res` (`Router.flix:331-335`):

```flix
let matchedReq = Request.withParams(params, req);
run {
    checked_ecast(h())
} with Res.runCollecting
  with Req.runWith(matchedReq)
```

### Inside `Weft.Req` (`src/Weft/Req.flix:1-230`)

Passing `req: Request` manually down through four layers of controller, form, auth, and audit helpers clutters every function signature. `Weft.Req` exposes a single-operation effect `pub eff Req { def request(): Request }` (`Req.flix:17-19`) discharged purely by `Req.runWith` (`lines 223-228`), layered into three ergonomic tiers:
1. **Pure ambient readers (`\ Req`, `lines 23-58`):** `method()`, `path()`, `body()`, `bodyBytes()`, `header(name)`, `prefersHtml()`, `prefersJson()`, `negotiate(offered)`, `queryParam(name)`, `queryParamAll(name)`, `param(name)`, `cookie(name)`, `bearerToken()`, and `clientIp(trustedProxies)`.
   - Look closely at `Req.signedCookie(secret, name)` vs `Req.signedCookieScoped(secret, name)` (`lines 46-54`): `signedCookie` tries `Cookie.verifySignedForName(secret, name, raw)` (which binds the cookie name into the HMAC input so an attacker cannot copy a signed value from cookie `A` into cookie `B`!) and falls back to legacy `Cookie.verifySigned(secret, raw)` for smooth rolling migrations, whereas `signedCookieScoped` strictly requires name-bound HMAC verification.
2. **Validating extractors (`\ {Req, HttpError}`, `lines 62-129`):** `requireParam`, `requireIntParam`, `requireInt64Param`, `requireQuery`, `requireIntQuery`, `requireInt64Query`, `optionalIntQuery`, `optionalInt64Query`, `requireHeader`, `requireBearerToken`, `jsonBody` (`400 Bad Request` on malformed JSON), and `requireTypedJson` (`with FromJson[a]`).
3. **Content-Type–guarded form extractors (`\ {Req, HttpError}`, `lines 137-216`):**
   `formParamsAll`, `formParams`, `requireFormField`, `requireNonEmptyFormField`, `requireIntFormField`, `optionalIntFormField` (which treats blank whitespace form submissions `Some("  ")` as `None`!), and `multipartForm`. Notice `ensureUrlEncodedForm` (`lines 207-216`): if a client explicitly sends `Content-Type: application/json` to a handler calling `Req.formParams()`, `ensureUrlEncodedForm` immediately raises **`415 Unsupported Media Type`** rather than silently trying to parse `{"a":1}` as a URL-encoded query string (`Map#{"{\"a\":1}" => ""}`)!

### Inside `Weft.Res` (`src/Weft/Res.flix:1-67`)

Read `Res.runCollecting` (`Res.flix:18-65`) verbatim:

```flix
enum ResOp {
    case SetHeader(String, String)
    case AddHeader(String, String)
    case SetCookie(Cookie)
    case SetStatus(Status)
}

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

Watch the exact fold order:
- Each effect operation (`Res.setHeader`, `Res.addHeader`, `Res.setCookie`, `Res.setStatus`, or `Res.deleteCookie`) conses onto `ops` in *O*(1).
- After `f()` produces its `res: Response` (for example, a route returning a pure `View` or `Json` via `IntoResponse`), `List.reverse(Ref.get(ops))` restores **chronological call order**, and `List.foldLeft` applies each `ResOp` onto `res`.
- Consequently, calling `Res.setHeader("Cache-Control", "private, max-age=60")` followed later by `Res.setHeader("Cache-Control", "no-store")` deterministically lets the later call win, while two `Res.setCookie(...)` calls emit two distinct `Set-Cookie` headers via `Response.withCookie` (`Headers.add`).

---

## 6. RFC 9110 `Accept` Negotiation & Strict 3-Way `Cors` Matrix

### Verbatim Walkthrough: `Weft.Accept` (`src/Weft/Accept.flix:1-158`)

Read the core scoring functions in `Accept.flix:28-72, 109-156`:

```flix
def extractQuality(params: List[String]): Float64 =
    match params {
        case Nil => 1.0f64
        case p :: rest =>
            match String.indexOfLeft({substr = "="}, p) {
                case Some(idx) =>
                    let k = String.toLowerCase(String.trim(String.sliceLeft({end = idx}, p)));
                    if (k == "q") {
                        let v = String.trim(String.sliceRight({start = idx + 1}, p));
                        match Float64.fromString(v) {
                            case Some(q) if not Float64.isNan(q) and not Float64.isInfinite(q) and q >= 0.0f64 and q <= 1.0f64 => q
                            case _ => 0.0f64
                        }
                    } else extractQuality(rest)
                case None => extractQuality(rest)
            }
    }

def specificity(media: String): Int32 =
    if (media == "*/*") 0
    else if (String.endsWith({suffix = "/*"}, media)) 1
    else 2

def bestMatchScore(offered: String, accepted: List[(String, Float64)]): Option[(Float64, Int32)] =
    accepted
        |> List.filter(match (range, _) -> matchesRange(offered, range))
        |> List.map(match (range, q) -> (q, specificity(range)))
        |> List.sortBy(match (q, spec) -> (0 - spec, 0.0f64 - q))
        |> List.head
```

Notice three RFC 9110 §12.5.1 subtleties handled cleanly here:
1. **Non-`q` Media Parameters Don't Clobber `q`:** In `Accept: text/html;level=1;q=0.9`, `extractQuality` skips `"level=1"` (`k != "q"`) and still extracts `0.9f64`—while rejecting malicious `q=NaN`, `q=Infinity`, or `q=1.5` (`0.0f64`).
2. **Specificity-First `q=0` Exclusion (`bestMatchScore` vs `negotiate`):**
   Look closely at the sort tuple inside `bestMatchScore`: **`(0 - spec, 0.0f64 - q)`** (`specificity` primary, `q` secondary!), whereas `negotiate` (`line 49`) sorts candidate offered types by **`(0.0f64 - q, 0 - spec)`** (`q` primary, `specificity` secondary, preserving `offered` list order on ties because `List.sortBy` is stable!).
   Why the reversal? Suppose a client sends `Accept: text/html;q=0, text/*;q=0.8`. For offered `"text/html"`, *both* ranges match (`matchesRange` is `true`). Because `bestMatchScore` sorts by **specificity first**, exact `text/html;q=0` (`spec = 2`) beats wildcard `text/*;q=0.8` (`spec = 1`), yielding `(0.0f64, 2)`—which `negotiate` (`case Some((q, spec)) if q > 0.0f64`) immediately disqualifies!
3. **The `curl */*` Guard in `prefersHtml` (`lines 58-72` & `149-156`):**
   `curl http://localhost:8080/missing` sends `Accept: */*`. If `prefersHtml` merely checked `negotiate("text/html" :: "application/json" :: Nil, Accept) == Some("text/html")`, `*/*` would match the first offered type (`"text/html"`) and flood terminal CLI users with HTML error pages! `prefersHtml` additionally computes `htmlQ = bestExactOrTypeQuality("text/html", allEntries)` (which explicitly filters `range != "*/*"`!) and requires `htmlQ > 0.0f64 and htmlQ >= jsonQ`. Browsers (`Accept: text/html,application/xhtml+xml,*/*;q=0.8`) get styled HTML; `curl` (`Accept: */*`) and `fetch` get crisp JSON.

### Complete `Weft.Cors` Preflight vs. Actual-Request Matrix (`src/Weft/Cors.flix:85-168`)

Many CORS middlewares blindly echo `Origin` and `Access-Control-Request-Headers` on `OPTIONS` requests. Trace `Cors.middleware` (`Cors.flix:85-168`) across every request class:

| Incoming Request Type | Condition Checked by `Cors.middleware` | Status & Body | Headers Emitted (`Access-Control-*` & `Vary`) |
|---|---|---|---|
| **Valid Preflight** (`OPTIONS` + `Origin` + `Access-Control-Request-Method`, or bare `OPTIONS` under wildcard `"*"`) | `matchedOriginOpt` is `Some`, `methodAllowed` is `true`, and **every** comma-split header across all `Access-Control-Request-Headers` lines is in `allowHeaders` (case-insensitive) | `204 No Content` (short-circuits `app`) | `Access-Control-Allow-Origin` (`*` or matched origin), `Allow-Methods`, `Allow-Headers`, optional `Expose-Headers`, `Allow-Credentials: true` (**iff** `allowCredentials` and `allowVal != "*"`), `Max-Age`, plus `Vary: [Origin,] Access-Control-Request-Method, Access-Control-Request-Headers` |
| **Rejected Preflight** (`OPTIONS` preflight failing origin, method, or *any* requested header) | `Option.isEmpty(matchedOriginOpt) or not methodAllowed or not headersAllowed` | `403 Forbidden` (empty body, short-circuits `app`) | **Zero** `Access-Control-Allow-*` headers! Still emits `Vary: [Origin,] Access-Control-Request-Method, Access-Control-Request-Headers` so CDNs never cache a `403` across allowed origins/headers |
| **Actual Cross-Origin Request (Allowed Origin)** | Non-preflight request whose `Origin` matches `allowOrigins` (or `"*"`) | Runs `app(req)` untouched | Appends `Access-Control-Allow-*` headers + `Vary: Origin` (when `not isWildcard` via deduplicating `Response.appendVary`) |
| **Actual Request (Disallowed or Missing `Origin` under explicit allowlist)** | `matchedOriginOpt == None` | Runs `app(req)` untouched | Attaches **zero** `Access-Control-Allow-*` headers (browser blocks cross-origin JS read), still appends `Vary: Origin` |

Look verbatim at how `Cors.middleware` (`Cors.flix:124-154`) identifies true preflights and validates multi-line `Access-Control-Request-Headers`:

```flix
let reqMethodOpt = Request.header("Access-Control-Request-Method", req);
let isCorsPreflight =
    Request.method(req) == Method.Options and (
        (Option.nonEmpty(reqOriginOpt) and Option.nonEmpty(reqMethodOpt)) or
        (isWildcard and Option.isEmpty(reqOriginOpt) and Option.isEmpty(reqMethodOpt))
    );
if (isCorsPreflight) {
    let allowAllMethods = List.exists(m -> String.trim(m) == "*", c#allowMethods);
    let methodAllowed = match reqMethodOpt {
        case None => true
        case Some(reqMeth) =>
            let upperReq = String.toUpperCase(String.trim(reqMeth));
            allowAllMethods or List.exists(m -> String.toUpperCase(String.trim(m)) == upperReq, c#allowMethods)
    };
    let allowAllHeaders = List.exists(h -> String.trim(h) == "*", c#allowHeaders);
    let rawReqHdrLines = Headers.getAll("Access-Control-Request-Headers", Request.headers(req));
    let headersAllowed =
        if (List.isEmpty(rawReqHdrLines) or allowAllHeaders)
            true
        else {
            let reqHdrs = rawReqHdrLines
                |> List.flatMap(raw -> String.splitOn({substr = ","}, raw))
                |> List.map(h -> String.toLowerCase(String.trim(h)))
                |> List.filter(h -> not String.isEmpty(h));
            List.forAll(rh ->
                List.exists(ah -> String.toLowerCase(String.trim(ah)) == rh, c#allowHeaders),
                reqHdrs
            )
        };
```

Notice two subtle Fetch-spec edge cases in that block:
- **Distinguishing CORS preflights from regular `Router.options` routes:** Under an explicit origin allowlist (`not isWildcard`), a bare `OPTIONS /api/items` request *without* `Origin` and `Access-Control-Request-Method` is **not** intercepted as a CORS preflight—it passes through `else applyCors(app(req))` so custom `Router.options` discovery endpoints continue working!
- **Multi-line `Access-Control-Request-Headers` flattening:** HTTP/1.1 proxies may split `Access-Control-Request-Headers` across multiple header lines. Using `Headers.getAll` (rather than `Request.header`, which inspects only the first line!) guarantees an attacker or proxy cannot smuggle an unauthorized second header line past `List.forAll`.

---

## 7. Complete Tour of `Weft.Middleware` & Scoped `Weft.Auth` Guards

Open [`src/Weft/Middleware.flix`](../src/Weft/Middleware.flix) (`309` lines) alongside [`src/Weft/Auth.flix:151-211`](../src/Weft/Auth.flix). Notice how Weft distinguishes two middleware shapes in the type system:
- **Route-scoped middleware (`Handler[ef1] -> Handler[ef2]` for `Router.withMiddleware`):** Runs *inside* `Router.toApp` where `Req` and `Res` are active. Compare `Auth.session` and `Auth.sessionOrRedirect` (`Auth.flix:161-184`) verbatim to see how effect rows reflect exact failure modes:

```flix
pub def session(
    loadUser: String -> Option[Principal] \ ef2,
    h: Handler[ef1]
): Handler[(ef1 - Auth) + {Session, HttpError} + ef2] = () ->
    runWithSession(loadUser, h)

pub def sessionOrRedirect(
    loginUrl: String,
    loadUser: String -> Option[Principal] \ ef2,
    h: Handler[ef1]
): Handler[(ef1 - Auth) + Session + ef2] = () -> {
    let pOpt = match Session.get(sessionUserIdKey()) {
        case Some(uid) => loadUser(uid)
        case None      => None
    };
    match pOpt {
        case Some(p) => runWithPrincipal(p, h)
        case None    => Response.seeOther(loginUrl)
    }
}
```

  Look at the return types: `Auth.session` (and `Auth.bearer` at `lines 151-155`) raises `401 Unauthorized` via `HttpError`, so its type adds `{Session, HttpError}`. By contrast, `Auth.sessionOrRedirect("/login", loadUser)` (and `Auth.fromOptionalOrRedirect` at `lines 199-203`) redirects unauthenticated browsers directly with `Response.seeOther(loginUrl)`—discharging `- Auth` **without introducing `HttpError` at all**! And `Auth.guardRole("admin")` (`lines 208-211`) layers composable RBAC (`403 Forbidden`) onto any authenticated sub-router.
- **Whole-pipeline middleware (`App[ef1] -> App[ef2]`):** Wraps the compiled `Request -> Response \ ef` pipeline outside `Router.toApp`:

1. **Effect-Discharging & Redacting Error Boundaries (`Middleware.flix:25-130`):**
   - `Middleware.dbErrorToHttpSafe` (`lines 99-100`) vs `dbErrorToHttp` (`lines 95-96`): In local dev/tests, `dbErrorToHttp` surfaces SQL error strings directly; in production, `dbErrorToHttpSafe` logs the full JDBC/SQL diagnostic via `Logger` (requiring `+ Logger` in the effect row!) while returning a sanitized `409 Conflict` or `500` message so table/constraint names never leak to clients. Similarly, `storageErrorToHttp` (`103-104`) and `mailErrorToHttp` (`107-108`) translate `StorageError` and `MailError` into `HttpError`.
   - `Middleware.validationErrorJson` (`lines 80-81`) discharges `ValidationError` into `422 Unprocessable Entity` JSON (`{"status": 422, ... "errors": {"field": [...]}}`).
   - `Middleware.errorNegotiated` (`lines 45-49`, plus `errorJson`, `errorHtml`, `errorText`, `errorWith`) discharges `HttpError`, switching automatically between HTML and JSON via `Accept.prefersHtml(req)`.
   - `Middleware.recoverAbortNegotiated` (`lines 121-130`) wraps Flix's `Abort` effect via `Abort.runWithResult`, logging `Logger.fatal(...)` and returning a redacted `500` response.
2. **Header/Log-Injection–Proof Correlation IDs (`Middleware.requestId`, `lines 277-303`):**
   Look at `isValidRequestId` (`lines 286-303`): if an upstream load balancer forwards `X-Request-Id`, `isValidRequestId` enforces `1 <= len <= 128` and restricts every character to `[A-Za-z0-9_.-]`. Any inbound `X-Request-Id` containing spaces, quotes, ANSI escape codes, or `\r\n` is discarded and replaced with a fresh cryptographic 128-bit `Random.tokenBase64Url(16)`—neutralizing log-forging and header-injection vectors before injecting `X-Request-Id` onto both `req` and `Response`.
3. **W3C Trace-Correlated Structured JSON Access Logs (`Middleware.requestLoggerJsonWith`, `lines 180-234`):**
   Measures `Int64.max(0i64, endMs - startMs)` via `Clock.now()`, correlates `request_id` (from request or response `X-Request-Id`), `remote_addr`, and W3C `trace_id` / `span_id` parsed via `Tracing.parseTraceparent`, merges caller `extraFields(req, res)`, and routes `5xx` to `Logger.fatal`, `4xx` to `Logger.warn`, and `1xx–3xx` to `Logger.info`.
4. **Defense-in-Depth Browser Headers (`Middleware.securityHeadersWith`, `lines 254-271`):**
   Attaches `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: strict-origin-when-cross-origin`, `Permissions-Policy: geolocation=(), microphone=(), camera=()`, plus optional `Strict-Transport-Security: max-age=<secs>; includeSubDomains` and `Content-Security-Policy`.

> [!IMPORTANT]
> **Canonical Middleware Ordering Outside `Router.toApp`**
> Because outer effect handlers discharge effects raised by inner wrappers, compose your `App` pipeline from inside out as:
> `Router.toApp(router) |> Middleware.maxBodySize(...) |> Middleware.dbErrorToHttpSafe |> Middleware.validationErrorJson |> Middleware.errorNegotiated |> Middleware.recoverAbortNegotiated |> Cors.middleware(...) |> Middleware.securityHeaders |> Middleware.requestLoggerJson |> Middleware.requestId`.
> That way `maxBodySize`, `dbErrorToHttpSafe`, and `Router.toApp`'s `404` `HttpError.notFound` are all formatted uniformly by `errorNegotiated`, wrapped in CORS and security headers, and logged with their final status code and `X-Request-Id`!

Now let's open `src/Weft/Codec.flix` (`1,315` lines) and `src/Weft/Codec/Gen.flix` (`320` lines) in Chapter 07 to see how one first-class Flix value replaces macros, DTOs, validators, OpenAPI annotations, and property-test generators simultaneously.

---

[← Previous: Chapter 05](05-realtime-websockets-pubsub-and-sse.md) · [Table of Contents](README.md) · [Next: Chapter 07 →](07-inside-codec-and-gen.md)
