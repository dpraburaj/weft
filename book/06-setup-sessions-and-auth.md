[← Chapter 05](05-persistence-and-living-behaviors.md) · [Table of Contents](README.md) · [Next: Chapter 07 →](07-carts-pricing-and-guards.md)

*Part II · Identity, State & Money · Chapter 06*

# Day-Zero Bootstrap, Sessions, Auth & Fixation Defense

> *Authentication is not a boolean flag on a request. It is a state transition across trust levels—and every trust transition must invalidate the credentials of the previous level.*

Every self-hostable application faces an awkward first minute of existence: **Day Zero**, when the binary boots against a freshly migrated, completely empty database.

Teams usually cut one of two dangerous corners on Day Zero:
1. They seed a default `admin@localhost` / `admin123` account in migration `001` and print a warning in the README reminding operators to change it—a warning automated port scanners exploit within four minutes of a public deploy.
2. They require operators to run an out-of-band CLI script over SSH (`./manage.py createsuperuser`) before the web UI even renders, breaking one-click container deployments on Fly.io, Railway, or Kubernetes.

A cleaner design treats store initialization as an explicit **two-state lifecycle (`Uninitialized` → `Initialized`)**:
- While **no administrator exists**, visiting `/` redirects to a guided browser **First-Run Setup Wizard (`/setup`)** protected by CSRF and `Codec` validation.
- The instant `POST /setup` creates that initial owner account, the store transitions **irreversibly** to `Initialized`: `GET /setup` redirects away (`303 See Other`), and any subsequent `POST /setup` is rejected with `403 Forbidden`.

In this chapter we build [`Features.Accounts`](app/src/Features/Accounts.flix) and unpack four security boundaries that belong in every serious web system: self-locking bootstrap, adaptive PBKDF2 password hashing, **dual session + CSRF rotation across privilege elevation**, and encoding anonymous-vs-authenticated callers in the type system (`OptionalAuth` vs. `Auth`).

---

## 1. Modeling Identity Behind `eff UserStore`

As in Part I, our authentication routes never import SQL tables or JDBC drivers directly. They depend exclusively on a four-operation `UserStore` effect:

```flix
pub eff UserStore {
    def hasOwner(): Bool
    def createUser(email: String, displayName: String, passwordHash: String, role: String): Result[String, User]
    def findByEmail(email: String): Option[User]
    def findById(userId: Int64): Option[User]
}

pub def loadPrincipal(idStr: String): Option[Principal] \ UserStore =
    Int64.fromString(idStr)
        |> Option.flatMap(UserStore.findById)
        |> Option.map(u -> Auth.makePrincipal("${u#id}", u#email, u#role :: Nil))
```

Notice two quiet safeguards inside both `Accounts.runPure` and `Accounts.runWithDb`:

1. **Canonical email normalization (`String.toLowerCase(String.trim(emRaw))`):** Emails are normalized *inside the store handler* on both `createUser` and `findByEmail`. A user who registers as `Ada@Example.com` and later signs in from a mobile keyboard that auto-capitalizes `ADA@example.com` matches reliably, and nobody can register a duplicate account by varying letter case.
2. **Effect-polymorphic principal loading:** Look at the signature of `loadPrincipal`: `String -> Option[Principal] \ UserStore`. When Weft's `OptionalAuth.session(Accounts.loadPrincipal)` or `Auth.sessionOrRedirect("/login", Accounts.loadPrincipal)` reads a `user_id` from a verified session cookie, it calls `loadPrincipal`—propagating `UserStore` (never `Db` or `IO`) into the router's effect set. If an administrator's account is revoked or downgraded in `UserStore`, their very next HTTP request reflects the updated role immediately rather than trusting stale claims baked into an old cookie.

---

## 2. The Self-Locking `/setup` State Machine

Let's trace both legs of `/setup` in [`book/app/src/Features/Accounts.flix`](app/src/Features/Accounts.flix):

```mermaid
flowchart LR
    V["GET / on Fresh DB"] --> Check{"UserStore.hasOwner()?"}
    Check -->|"false"| Wiz["303 -> GET /setup"]
    Wiz --> Post["POST /setup (FormView + PBKDF2)"]
    Post --> Owner["Create Owner + Rotate Session/CSRF"]
    Check -->|"true"| Locked["POST /setup -> 403 Forbidden"]
```

```flix
def setupGetHandler(): Response \ {Session, Random, UserStore} =
    if (UserStore.hasOwner())
        Response.seeOther("/")
    else {
        let fv = FormView.empty(Domain.setupCodec()) |> FormView.withSessionCsrf;
        View.toResponse(Catalog.shell("First-Run Store Setup", None, section(Vector#{
            h1Text("Initialize Your Store"),
            form(Vector#{
                method("post"),
                action("/setup"),
                FormView.csrfInput(fv),
                FormView.textField("storeName", "Store Name", fv),
                FormView.emailField("email", "Owner Admin Email", fv),
                FormView.passwordField("password", "Owner Password (8+ chars)", fv),
                button(Vector#{ type_("submit"), text("Launch Store") })
            })
        })))
    }

def setupPostHandler(pbkdf2Iterations: Int32): Response \ {Req, HttpError, Session, Random, UserStore} = {
    HttpError.ensure(not UserStore.hasOwner(), Status.forbidden(), "Store is already initialized");
    let fv = FormView.fromMap(Domain.setupCodec(), Req.formParams(), ValidationError.empty())
        |> FormView.withSessionCsrf;
    match FormView.decode(fv) {
        case Err(errs) =>
            let errFv = FormView.withErrors(errs, fv);
            View.toResponse(Catalog.shell("First-Run Store Setup", None, section(Vector#{
                h1Text("Initialize Your Store"),
                FormView.errorSummary(errFv)
            }))) |> Response.withStatus(Status.unprocessableEntity())
        case Ok(inp) =>
            let pwHash = Crypto.hashPasswordWithIterations(pbkdf2Iterations, inp#password);
            match UserStore.createUser(inp#email, inp#storeName, pwHash, "admin") {
                case Err(msg) => HttpError.conflict(msg)
                case Ok(owner) =>
                    Session.put("store_name", inp#storeName);
                    Auth.loginSessionWithCsrfRotation("${owner#id}");
                    Response.seeOther("/admin/console")
            }
    }
}
```

### Parameterizing Password Hashing Cost

Notice `pbkdf2Iterations: Int32` is injected from `DeskApp.build(sessionSecret, pbkdf2Iterations)` rather than hardcoded inside `Accounts.flix`:

- **In production (`Main.flix`):** We pass `Crypto.defaultPasswordIterations()` (high-work-factor PBKDF2-HMAC-SHA256 with a cryptographically random salt drawn from the `Random` effect, stored alongside its iteration count so `Crypto.verifyPassword` verifies in constant time).
- **In E2E test harnesses (`Tests.flix`):** We pass `1000` iterations. Every test still runs the real PBKDF2 key-derivation algorithm, salt encoding, and constant-time comparison—zero bypassed auth shortcuts—while keeping 150 login-heavy E2E tests under seven seconds.

---

## 3. Session Fixation, Pre-Login CSRF Fixation & Guest State Continuity

Look at the single most important security call in `setupPostHandler` and `loginPostHandler`:

```flix
Auth.loginSessionWithCsrfRotation("${u#id}");
```

Why isn't `Session.put("_user_id", "${u#id}")` enough when logging a user in?

> [!WARNING]
> **The Dual Fixation Vulnerability**
> Suppose a user visits a store over public Wi-Fi or on a shared terminal before logging in. Their browser already holds an anonymous session ID (`sid_anon`) and a CSRF token (`csrf_anon`) bound to that session.
>
> 1. **Session Fixation:** If an attacker knows or planted `sid_anon` before login, and `POST /login` merely attaches `user_id = 1` to `sid_anon` without minting a fresh session ID and deleting `sid_anon` in `SessionStore`, `sid_anon` suddenly becomes an authenticated admin cookie in the attacker's hands.
> 2. **Pre-Login CSRF Fixation:** Even if you rotate the session ID, if you copy the old `_csrf` token verbatim into the newly authenticated session, any pre-login CSRF token leaked before authentication remains valid for privileged `POST /admin/*` mutations.
>
> `Auth.loginSessionWithCsrfRotation` closes both holes atomically: it marks the session for ID regeneration in `SessionStore`, generates a fresh cryptographic `_csrf` token via `Random`, binds the authenticated principal ID, **and preserves benign application keys** (such as `cart_pid`, `cart_qty`, and `store_name`) across the transition so a guest shopper's cart survives login intact.

> [!TIP]
> **Why Automated Browser Tests Must `GET` a Form Page After Sign-In**
> Understanding CSRF rotation explains a subtle behavior you will see when writing `TestSession` tests with `TestSession.withAutoCsrf(true)`.
>
> When `TestSession` submits `POST /login`, the server rotates `_csrf` inside the session and returns an empty `303 See Other` redirect (`Location: /admin/console`). The rotated CSRF token has not appeared in any HTML response body yet—so `TestSession` still holds the *pre-login* token until it performs a `GET` on an HTML page containing a `<form>` (or CSRF `<meta>` tag), exactly as a real human browser does when following the `303` redirect. When your tests mirror real browser navigation (`POST /login` → `GET /admin/console/orders/1/actions/fulfill` → `POST .../fulfill`), CSRF rotation is verified end-to-end rather than papered over.

---

## 4. Encoding Authorization in Types: `OptionalAuth` vs. `Auth`

In untyped middleware stacks, public pages and admin endpoints read from the same nullable field (`req.user`). Forget to mount the auth guard on a new `/admin/export` route, and `req.user` is `null`—either crashing with a `NullPointerException` or, far worse, silently exporting every customer row because nobody checked `req.user != null`.

Weft splits caller identity into **two incompatible effects**:

- **`OptionalAuth`** (`OptionalAuth.current(): Option[Principal]`, `OptionalAuth.userName(): Option[String]`): Expresses *"this page renders for guests and adapts when someone is signed in"* (for example, showing `"Signed in (owner@weftdesk.dev)"` vs. `"Sign In"` in the top navigation bar). Discharged by `OptionalAuth.session(Accounts.loadPrincipal)`.
- **`Auth`** (`Auth.current(): Principal`, `Auth.requireRole("admin")`): Expresses *"this handler cannot execute unless a verified principal exists."* Discharged by `Auth.sessionOrRedirect("/login", Accounts.loadPrincipal)` for browser routes, or `Jwt.hs256Auth(...)` / `Auth.bearer(...)` for stateless APIs.

Look at how [`AdminAndApi.adminRoutes()`](app/src/Features/AdminAndApi.flix) layers role and session middlewares:

```flix
Router.empty()
    |> Router.get("/admin/products/new", Catalog.newProductPage)
    |> Router.post("/admin/products", Catalog.createProductSubmit)
    |> Router.merge(Admin.toRouter(site))
    |> Router.withMiddleware(Auth.guardRole("admin"))
    |> Router.withMiddleware(Auth.sessionOrRedirect("/login", Accounts.loadPrincipal))
```

Trace the order of execution on an incoming `GET /admin/console`:
1. **`Auth.sessionOrRedirect` (outermost wrapper)** runs first. If the visitor has no valid session cookie, it immediately returns `303 See Other -> /login` without running anything inside. If a session exists, it loads the `Principal` from `UserStore` and provides the `Auth` effect to the inner layer.
2. **`Auth.guardRole("admin")` (inner wrapper)** inspects `Auth.current()`. If a regular storefront customer (`role == "customer"`) tries to visit `/admin/console`, `guardRole` raises `HttpError.forbidden(...)` (`403 Forbidden`) before any admin handler executes.
3. **Admin handler (innermost)** runs with a compiler-proven `admin` principal.

If a future developer creates a new admin router that calls `Auth.current()` and forgets to wrap it in `Auth.sessionOrRedirect` or `Jwt.hs256Auth`, `Auth` leaks into `DeskApp.build`'s return signature—and **the application fails to compile**. Forgotten authentication checks become syntax errors rather than CVEs.

---

## 5. Selective CSRF & Brute-Force Throttling (`429`)

Finally, look at how [`src/App.flix`](app/src/App.flix) composes CSRF protection and rate limiting around `Accounts.mutationRoutes`:

```flix
let loginThrottle = RateLimiter.perMinute(10) |> RateLimiter.withPrefix("login");
let authMuts =
    Accounts.mutationRoutes(pbkdf2Iterations)
        |> Router.withMiddleware(Csrf.routeMiddleware(csrfCfg))
        |> Router.withMiddleware(RateLimiter.routeMiddleware(
            loginThrottle,
            () -> Option.getWithDefault("local", Req.header("X-Real-IP"))
        ));
```

Notice the ordering and scoping decisions here:

1. **`RateLimiter.routeMiddleware` wraps `Csrf.routeMiddleware` on the outside:** An automated credential-stuffing bot hammering `POST /login` hits `429 Too Many Requests` (with standard `Retry-After` and `X-RateLimit-*` headers) *before* burning CPU cycles on PBKDF2 hashing or database lookups.
2. **Route-group CSRF rather than blanket global CSRF:** Browser state-changing routes (`authMuts`, `Checkout.csrfMutationRoutes()`, `AdminAndApi.adminRoutes()`) carry `Csrf.routeMiddleware(csrfCfg)` alongside `SameSite.Lax` HttpOnly cookies. Stateless machine-to-machine routes (`/webhooks/payments` and `/api/*`, Chapters 09 and 12) live in `statelessRoutes`, where authentication comes from explicit cryptographic headers (`X-Webhook-Signature` or `Authorization: Bearer`) rather than ambient browser cookies.

### What We Proved (`Behavior 01.01`)
In [`Tests.flix`](app/test/Tests.flix), `test0101FirstRunSetupWizardInitializesAndLocks` verifies the entire Day-Zero lifecycle across both Pure and Real SQLite WAL backends:
1. Visiting `GET /` on an uninitialized store redirects to `/setup`.
2. Submitting `/setup` creates the owner, rotates session and CSRF credentials, and lands on `/admin/console`.
3. Re-submitting `POST /setup` a second time is rejected with `403 Forbidden`.

With identity and session boundaries locked down, Chapter 07 turns to financial arithmetic and inventory guards.

---

[← Chapter 05](05-persistence-and-living-behaviors.md) · [Table of Contents](README.md) · [Next: Chapter 07 →](07-carts-pricing-and-guards.md)
