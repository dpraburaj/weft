# Best Practices for Writing Living Behaviors

Weft's Living Behavior stack (`Weft.Behavior`, `Weft.BehaviorRunner`, `Weft.BehaviorUi`) turns end-to-end HTTP tests into a single source of truth for **Product**, **QA**, and **Engineering** at `/_behaviors`.

Because every test renders directly as a human-readable story in the portal (and in `/_behaviors/spec.md`), **how you structure behaviors and `Behavior.action` steps directly determines how clear and trustworthy your living specification is**.

---

## 1. One User Journey per Behavior

Each `BehaviorRunner.record(...)` / `Behavior.record(...)` call becomes a single card in `/_behaviors`. Keep every behavior focused on **one** product capability with a clear, plain-English title.

**Avoid kitchen-sink behaviors:**
- ❌ *"Users search the catalog and compare saved items side by side"*
- ❌ *"Media proxy serves cached files and /backup exports a ZIP archive"*
- ❌ *"Prometheus metrics, 503 readiness, and CSRF 403 rejection"*

**Prefer one card per user journey:**
- ✅ *"Users search and sort catalog items"*
- ✅ *"Users compare shortlisted items side by side"*
- ✅ *"Media proxy serves cached assets with immutable cache headers"*
- ✅ *"Operators download a full database backup archive"*

**Rule of thumb:** If a behavior title joins two unrelated screens or endpoints with `"and"`, split it into two separate behaviors.

---

## 2. One Coherent Outcome per `Behavior.action` Step

`Weft.BehaviorUi` groups every HTTP request and `✓` assertion executed inside the same `Behavior.action("...", () -> ...)` block into **one PM story step**. Both `Behavior.action` and `Behavior.noteAssertion` are **100% pure (`\ Assert`, zero `IO`, zero JVM global state)**: they pass silently in plain `@Test` runs and are lexically intercepted when running inside `Behavior.withRecording` / `BehaviorRunner.record`, making them completely safe across parallel test threads.

If any HTTP step runs outside an explicit `Behavior.action(...)`, you can also supply an app-specific fallback labeler via `BehaviorUi.withStepHumanizer((method, path) -> ...)` alongside `BehaviorUi.withRouter(router)` when mounting `/_behaviors`.

Putting two opposite HTTP responses inside a single `Behavior.action` causes the portal to merge their assertions into a contradictory checklist:

```text
❌ Bad (two opposite responses inside one Behavior.action):
  ✓ Response contains "Draft Invoice #42"
  ✓ Response does not contain "Draft Invoice #42"
```

Give each distinct state transition, filter view, or status outcome its own `Behavior.action`:

```flix
Behavior.action("Open inbox to see unread notifications", () -> {
    let rInbox = TestSession.get("/notifications", app, browser);
    TestAssert.ok(rInbox);
    TestAssert.bodyContains("Invoice #42 paid", rInbox)
});

Behavior.action("Filter to ?filter=unread and confirm viewed notifications are hidden", () -> {
    let rUnread = TestSession.get("/notifications?filter=unread", app, browser);
    TestAssert.ok(rUnread);
    TestAssert.bodyNotContains("Invoice #42 paid", rUnread)
});
```

Similarly, put `200 OK` / `303 See Other` creation or deletion steps in a separate `Behavior.action` from subsequent `404 Not Found` or `400 Bad Request` verification steps so every story step has a single clear outcome.

---

## 3. Separate Core Happy Paths from Bulk & Edge-Case Validation

Keep the primary user journey uncluttered so a PM or reviewer can scan the main workflow in 3–4 crisp steps, and place bulk inputs, malformed data, and idempotency checks in a companion behavior:

- **Primary journey:** *"Users create a single item from an empty workspace, see it in the list, and open its detail page"*
- **Bulk & validation journey:** *"Users bulk-import multiple items, see validation errors for blank or invalid lines, and refresh duplicates without creating copies"*

This also keeps request payload previews in `/_behaviors` immediately readable at a glance.

---

## 4. Exercise the Real Vertical Slice — Mock Only External Edges

Stubbing an internal domain service (for example, mocking a `SyncService` or `OrderService` to return a canned `"Created"` string without writing to the store) lets tests pass even if persistence, transactions, or snapshots are broken.

- **Run real internal domain logic:** wire real application services, transactional writers, routing, middleware (sessions, CSRF, content negotiation), and HTML/JSON views.
- **Mock only external I/O boundaries:** third-party HTTP APIs, payment gateways, LLM providers, geocoders, mailers, and external CLI tools.
- **Verify state through user-visible navigation:** after a state-changing `POST`, follow the redirect (or `GET` the affected page/API) to prove the change actually persisted and rendered.

---

## 5. Maintain Pure ↔ Real Backend Parity (`E2E_MODE=pure|real|both`)

A core advantage of Weft's algebraic effects is running the **exact same E2E scenario** against both **Pure in-memory handlers** (`E2E_MODE=pure`) and **Real SQLite/PostgreSQL handlers** (`E2E_MODE=real` or `both`) via `Weft.BehaviorRunner`.

Keep the two backends behaviorally identical:

- **Persist state across all requests in a scenario:**
  - In pure harnesses, wrap the multi-request scenario *once* with `BehaviorRunner.bridgePureApp` — never re-install `*.runPure` handlers per request.
  - For lightweight unit tests of `Session`-dependent handlers (without `SessionStore`, `Random`, or `Clock`), use `Session.runPure(initialValues, () -> ...)`.
  - Standardized pure and recording handlers (`Storage.runPure`/`runPureWith`/`runRecording`, `StaticStore.runPure`/`runPureWith`, `PubSub.runRecording`, `JobStore.runPure`/`runInMemory`) keep non-DB side effects deterministic.
  - In real DB harnesses, allocate `Storage.makeInMemory()`, `Metrics.makeInMemory()`, and `PubSub.makeInMemory()` *once per test* (outside `Layer.provide`) so uploaded blobs, counters, and events survive across requests just like database rows. Use `DbTest.withMigratedSqlite` / `DbTest.withTempWalDb` for DB lifecycle and `DbTest.assertSchemaStrict` (`Schema.verifyAllStrict` via `Db.dialect()`) to catch SQLite or PostgreSQL schema drift.
- **Match SQLite/Postgres ID generation in pure stores:** use independent per-table `1i64`-based counters (`Ref.fresh(rc, 1i64)`) in `*.runPure` handlers instead of one shared counter across tables or arbitrary offsets.
- **Propagate domain metadata in edge mocks:** if live adapters attach revision hashes, timestamps, or normalized fields to returned records, do the same in their pure mocks so downstream freshness/idempotency checks behave identically.
- **Use deterministic clocks (`nowMs`):** pass the same fixed timestamp into pure and real test harnesses (or `TestEffects.runManualClock` when advancing time) so deadlines, relative dates, and feeds never flake.

---

## 6. Use Behavior-Aware Assertions, Auto-CSRF & Explicit Content Negotiation

`Weft.TestAssert`, `Behavior.verify`, and `Behavior.noteAssertion` are 100% pure (`\ Assert`, zero JVM global state) and automatically record human-readable `✓` assertions on the active step in `/_behaviors`:

- Prefer `TestAssert.ok`, `TestAssert.status`, `TestAssert.redirectsTo`, `TestAssert.bodyContains`, `TestAssert.bodyContainsText`, `TestAssert.bodyNotContains`, `TestAssert.inputValue`, `TestAssert.jsonPathEq`, and `TestAssert.header`.
- Use `Behavior.verify("Clear plain-English invariant", cond)` instead of raw `Assert.assertTrue(cond)` whenever a domain check should appear in the living specification.
- Enable `TestSession.make(rc) |> TestSession.withAutoCsrf(true)` to automatically attach `X-CSRF-Token` headers on unsafe methods (`POST`/`PUT`/`PATCH`/`DELETE`) once a CSRF token has been seen in HTML responses, avoiding repetitive `*WithCsrf` boilerplate.
- When testing content-negotiated responses (`Middleware.errorNegotiatedWith`), explicitly set `Accept: text/html` for browser form requests and `Accept: application/json` for API clients via `TestSession.withHeader`.

---

## 7. Keep Multi-Effect Wiring Fast with Small Typed `Weft.Layer` Stages

When composing 10–25 algebraic effects via `Weft.Layer.provide` or `Weft.Layer.provideThunk`:

- `Layer.provide` and `Layer.provideThunk` **auto-seal every step automatically** — you do **not** need manual `|> Layer.seal` or `|> Layer.sealThunk` calls (`Layer.seal` is only needed when composing manual closures outside `Layer.provide`).
- Split wiring into small top-level `def` helpers of **4–6 `Layer.provide` calls** each with explicit `App[...]` types. This keeps Flix's effect unifier fast and prevents JVM `MethodTooLargeException` (64KB bytecode method limit) during `flix build` and `flix test`.

---

## 8. Mirror Features in `test/` & Prune Stale Behavior Files

- Organize E2E suites by product area alongside a shared `test/Support/` harness:
  ```text
  test/
    Support.flix
    Support/{Fixtures,PureHarness,DbHarness,E2EHarness}.flix
    Catalog/TestCatalogBrowsing.flix
    Checkout/TestCartAndCheckout.flix
    Admin/TestAdminOperations.flix
    System/TestHealthMetricsAndCsrf.flix
    TestDomain.flix   # Pure unit tests for parsers, codecs, and domain math
  ```
- **Clear `build/behaviors/` when renaming or splitting behaviors:** `Weft.Behavior` writes one JSON file per `<area>-<title>` slug, so old files remain on disk until cleaned:
  ```bash
  rm -rf build/behaviors && flix test
  ```

---

## Pre-PR Checklist

- [ ] Every behavior covers **one** clear user journey (no unrelated features bundled into one card).
- [ ] Every `Behavior.action` represents **one** coherent step (no `contains X` + `does not contain X` or mixed `200`/`404` checks in the same step).
- [ ] Real internal domain services and stores run end-to-end; only external I/O edges are mocked.
- [ ] Both `Pure ✓` and `Real ✓` pass under default dual-mode `flix test` (`E2E_MODE=both`).
- [ ] Stale `build/behaviors/*.json` files were pruned and `/_behaviors` reads cleanly for Product, QA, and Engineering.
