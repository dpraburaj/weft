[← Previous: Chapter 19](19-existential-free-admin-tracing-metrics-health.md) · [Table of Contents](README.md)

*Part V · Verification Engines, Operator Tooling, CLI & Solo Maintainer Craft · Chapter 20*

# The `bin/weft` CLI & The Solo Maintainer's Survival Playbook

> *Any codebase looks clean on the afternoon it was written. The real test of engineering craft is whether future-you can open it cold three years from now, understand why an odd-looking line is load-bearing, change a delicate seam, and know within ten seconds whether every invariant still holds.*

Picture yourself three years from today. You are working on a plane or at a quiet desk completely offline—no LLMs, just your editor, `flix check`, `flix test`, `./bin/weft`, and this book. Maybe you are upgrading Weft to a new Flix compiler and JDK release, adding a MySQL dialect to `Weft.Db` and `Weft.Sql.Schema`, or building a brand-new capability module.

Bugs introduced during solo framework maintenance almost never come from elementary type mismatches—the Flix compiler catches type, region, and effect errors at compile time. Framework regressions come from **violating an invisible runtime law**:
- forgetting that an abandoned algebraic effect continuation bypasses `catch (Throwable)`,
- placing `Metrics.middleware` or `Cors.middleware` inside `Middleware.errorJson`,
- "simplifying" a `50ms` queue poll into `.take()`, or
- deleting a `JulLogger` fold that looked like dead code.

This capstone chapter first walks through the complete internals of [`bin/weft`](../bin/weft) (`3,392` lines of zero-dependency Python 3, verified by [`tools/test_weft_cli.py`](../tools/test_weft_cli.py) and [`tools/verify-scaffold.sh`](../tools/verify-scaffold.sh)), and then gives you the complete **Solo Maintainer's Field Manual**: the Algebraic Unwinding vs. JVM `Throwable` law (with a side-by-side buggy vs. safe resource wrapper study), the 4-Ring Middleware Ordering Law (tracing `404`, `422`, `OPTIONS` preflight, and `500` step by step), the verified 25-Item Master Catalog, an expanded Flix `0.82.3` diagnostic & compile-speed troubleshooting guide, and **four concrete Solo-Maintainer Playbooks**.

---

## 1. Inside `bin/weft`: Multi-Arch Scaffolding, Process-Group Hot Reload & SQL Linting

Open [`bin/weft`](../bin/weft). Why implement Weft's CLI in zero-dependency Python 3 stdlib (`argparse`, `subprocess`, `signal`, `pathlib`, `re`, `json`) rather than a separate compiled JVM binary or Node package? Because Python 3 ships out of the box on every macOS developer machine, Linux workstation, and CI runner—booting in `~25ms` with zero bootstrap compile step, zero `pip` virtualenv rot, and zero transitive supply-chain dependencies.

Let's examine the engineering inside each of `bin/weft`'s four subcommands.

### 1. `weft new`: The `3 × 3 × 2` Matrix, Parent Module Synthesis & Safe Offline Vendoring

`weft new <name> --arch <vertical|hexagonal|minimal> --db <sqlite|postgres|none> --ui <api|ssr>` generates **18 distinct project configurations**, every single one pre-wired with `/_behaviors` (`BehaviorUi`), `/healthz`, `/readyz`, `/metrics`, 4-ring production middleware ordering, and passing `@Test` suites:

- **TOML & Path-Traversal Input Hardening (`validate_project_name` & `validate_weft_version`):**
  Before touching the filesystem, `validate_project_name` enforces `[a-zA-Z][a-zA-Z0-9_-]*` and `validate_weft_version` enforces strict SemVer while explicitly rejecting `..`, `/`, `\`, and quotes—blocking both `flix.toml` injection (`'1.0" }\n[x]'`) and path traversal outside `lib/` (`tools/test_weft_cli.py`).
- **Flix Intermediate Namespace Synthesis (`ensure_parent_modules`):**
  In Flix `0.82.3`, declaring `pub mod Features.Notes.NoteRoutes` in `src/Features/Notes/NoteRoutes.flix` fails compilation unless every intermediate namespace node (`pub mod Features {}` and `pub mod Features.Notes {}`) is *also* declared somewhere in `src/`! `ensure_parent_modules` scans every generated `src/**/*.flix` file for `^\s*pub\s+mod\s+([A-Za-z0-9_.]+)\s*\{`, walks `depth` from `1` to `len(parts) - 1`, and automatically synthesizes minimal `pub mod A.B {}` stub files for any missing intermediate prefix.
- **Atomic Pre-Flight Check & Offline Package Vendoring (`require_local_weft_artifacts` & `vendor_local_weft`):**
  When `--local-weft PATH` is passed (used by `tools/verify-scaffold.sh` to compile and test 10 representative `arch:db:ui` scaffolds completely offline!), `main()` runs `require_local_weft_artifacts` **before** calling `write_project` so a missing `artifact/package.fpkg` never leaves a half-created project directory behind. Then `vendor_local_weft` resolves `pkg_dir = (target_dir / "lib" / "github" / "dpraburaj" / "weft" / safe_ver).resolve()`, verifies `pkg_dir.is_relative_to(lib_root)`, copies `weft-<ver>.fpkg` + `weft-<ver>.toml`, and copies `lib/cache/` (cached Maven JARs like Undertow, SQLite JDBC, and PostgreSQL JDBC) so `flix test` runs with zero network access!

### 2. `weft dev`: Nanosecond Stat Snapshots, `os.killpg` Teardown & Test-Gated Reload

Look at `snapshot_flix_sources`, `stop_server_process`, and `cmd_dev` inside `bin/weft`:

1. **Zero-C-Extension `(st_mtime_ns, st_size)` Diffing (`snapshot_flix_sources`):**
   Every `max(0.2, args.interval)` seconds (default `0.8s`), `snapshot_flix_sources` collects `(st.st_mtime_ns, st.st_size)` for `flix.toml`, `src/**/*.flix`, and `test/**/*.flix` (`<1.5ms` for 200 files, working identically on macOS APFS, Linux ext4, and Docker bind mounts without native `fsevents`/`inotify` wheels). When `cur_snap != prev_snap`, `set(cur_snap.keys()) ^ set(prev_snap.keys()) | {modified}` computes the exact added, deleted, and modified file list. (Notice also `if args.port is not None: env["PORT"] = str(args.port)`—checking `is not None` rather than truthiness so `--port 0` works cleanly!)
2. **POSIX Session-Group Teardown (`start_new_session=True` + `os.killpg`):**
   Why does `subprocess.Popen(["flix", "run"], ..., start_new_session=True)` allocate a dedicated POSIX session and process group, and why does `stop_server_process` signal `os.killpg(os.getpgid(proc.pid), signal.SIGTERM)`?
   Because `flix run` spawns a child `java` JVM process that actually binds TCP port `8080`! Calling `proc.terminate()` on the outer `flix` launcher PID alone can leave an orphaned child JVM holding port `8080`, causing the reloaded server to crash immediately with `java.net.BindException: Address already in use`! Signalling the entire process group with `SIGTERM` triggers Weft's `Server.serveWithShutdown` hook cleanly, waits up to `3.0s`, and escalates to `os.killpg(..., signal.SIGKILL)` (`2.0s` wait) if stuck—guaranteeing the port is free on every reload and on `SIGTERM` / `Ctrl-C`.
3. **Test-Gated Hot Reload:**
   Unless `--no-test` is set, `reload_cycle` runs `flix test` *first*, prints `print_spec_summary(project_dir)`, and **refuses to start `flix run` if compilation or any E2E behavior fails**—refreshing `build/behaviors/*.json` automatically on every valid save so `/_behaviors` is always live and accurate!

### 3. `weft migrate <status|lint|make>` & `weft spec`

- **Multi-Line Flix String Reconstructor & Zero-Downtime SQL Linter (`cmd_migrate` & `lint_sql_zero_downtime`):**
  - `weft migrate status` scans `src/**/*.flix` with `MIGRATION_CALL_RE` (`Migration\.make(?:Reversible)?\s*\(\s*(\d+)\s*,\s*"([^"]+)"`), flags `[DUPLICATE VERSION!]` collisions across merged git branches (exiting `1`), and prints `Next migration version: <max + 1>`.
  - In Flix source files, multi-line DDL strings are written as `"CREATE TABLE ... (" +\n " id BIGINT..."`. In `weft migrate lint`, `bin/weft` extracts string literals per line via `r'"((?:\\.|[^"\\])*)"'`, unescapes `\n` and `\"`, joins `+`-continued lines into complete SQL blocks, strips `--` comments, splits on `;`, and evaluates **five zero-downtime deployment rules**:
    - `UNSAFE` (`--strict` exits `1`): `DROP_TABLE_DESTRUCTIVE` (`\bDROP\s+TABLE\b`) and `ADD_NOT_NULL_NO_DEFAULT` (`ALTER TABLE <t> ADD [COLUMN] ... NOT NULL` without `DEFAULT`, which fails on non-empty tables!).
    - `WARN` (advisory): `DROP_COLUMN_DESTRUCTIVE` (breaks older pods during rolling deploys), `ALTER_COLUMN_TYPE_LOCK` (`ACCESS EXCLUSIVE` full table rewrite), and `SET_NOT_NULL_LOCK` (full table scan lock).
  - `weft migrate make <name>` synthesizes a complete `Migration.makeReversible(...)` snippet with inline `// [UNSAFE|WARN]` lint comments, escaping `\`, `"`, **and `$` (`\$`)** via `escape_flix_str` so PostgreSQL dollar-quoted strings or identifiers containing `$` never trigger unintended Flix `${...}` string interpolation!
- **Strict Parity Gate (`weft spec` / `print_spec_summary`):**
  Runs `flix test` (unless `--no-test`) and inspects `build/behaviors/*.json`, returning exit code `1` if the directory is missing or empty, if any `.json` file fails `json.loads`, if an unrun record has `not (pureRan or realRan)`, or if any executed backend has `purePassed == False` or `realPassed == False`.

---

## 2. The #1 Maintainer Mental Model: Algebraic Unwinding vs. JVM `Throwable`

If you internalize only **one** technical principle for maintaining `src/Weft/`, make it this one. Every subtle resource-cleanup bug tested in [`test/TestFailureCleanupSafety.flix`](../test/TestFailureCleanupSafety.flix) stems from the fact that **Flix has TWO completely independent non-local exit mechanisms**:

```mermaid
flowchart TD
    Wrap["Resource / Middleware Wrapper\n1. Acquire (lock / permit / temp file / tx / gauge)\n2. Run body f()  ·  3. Release / clean up"] --> Normal["Path A: Normal Return\nExecutes Step 3 naturally"]
    Wrap --> JvmEx["Path B: Unchecked JVM Throwable\nBypasses ALL with handler blocks!\nCaught ONLY by catch (ex: Throwable)"]
    Wrap --> EffAbort["Path C: Abortive Algebraic Effect\n(HttpError, ValidationError, DbError, Assert, Abort)\nDrops k — bypasses catch (Throwable)!"]
```

### Side-by-Side Code Study: The Abandoned-Continuation Resource Leak

Read the **buggy** wrapper on top and the **safe** wrapper below—spot why the first leaks semaphore permits in production even though it has `try / catch (ex: Throwable)`!

```flix
// ❌ BUGGY: Looks like Java try/finally, but LEAKS a permit on every 404/401/422 HttpError!
def withPermitBuggy(sem: Semaphore, f: Unit -> a \ ef): a \ ef + IO = {
    sem.acquire();
    let res = try {
        f()
    } catch {
        case ex: Throwable =>
            sem.release();
            throw ex
    };
    // <-- NEVER REACHED when f() raises HttpError.notFound(...)!
    // Middleware.errorJson outside this function drops continuation `k` without throwing a Throwable!
    sem.release();
    res
}

// ✅ FIXED: Intercepts the abortive effect locally, releases the permit, and re-raises!
def withPermitHttpSafe(sem: Semaphore, f: Unit -> a \ ef): a \ ef + {HttpError, IO} = {
    sem.acquire();
    let outcome: Result[(Status, String), a] = try {
        run {
            Ok(f())
        } with handler HttpError {
            def raise(st, msg, _k) = Err((st, msg))
        }
    } catch {
        case ex: Throwable =>
            sem.release();
            throw ex
    };
    sem.release();
    match outcome {
        case Ok(v)          => v
        case Err((st, msg)) => HttpError.raise(st, msg)
    }
}
```

Trace all three paths through `withPermitHttpSafe`:
- **Path A (Normal return):** `Ok(f())` completes → `sem.release()` runs → returns `v`.
- **Path B (Unchecked JVM `Throwable`):** `catch (ex: Throwable)` fires → `sem.release()` runs → rethrows `ex`.
- **Path C (`HttpError.notFound(...)` inside `f()`):** Caught by the local `with handler HttpError` and converted into `Err((st, msg))` *as a normal value* → `sem.release()` runs → `HttpError.raise(st, msg)` propagates outward to `Middleware.errorJson`!

And when you are writing an **outer IO driver** (`Postgres.runWith`, `Sqlite.runWith`, `Jdbc.runOnRollbackSession`, `HttpClient.runWithJdkClient`) where arbitrary unknown user effects might unwind past `f()`, place emergency cleanup **outside** `run { f() } with handler ...` (and inside `catch (Throwable)`)—because any effect handled *outside* your driver unwinds past the entire `run { ... } with handler` expression and executes the cleanup statement right after it!

---

## 3. The 4-Ring Middleware Ordering Law (Step-by-Step Request Traces)

In Flix pipelines (`router |> Router.toApp |> mw1 |> mw2 |> mw3`), **`mw3` is outermost** (executes *first* on incoming `Request`, *last* on outgoing `Response`). Never scramble these four rings:

```flix
let app = router
    |> Router.toApp
    // RING 1 (Innermost — Stateful Request Capabilities; may raise HttpError / ValidationError):
    |> Csrf.protect
    |> Session.middleware(sessionCfg)
    // RING 2 (The Error Firewall — Discharges ALL abortive effects into plain `Response` values!):
    |> Middleware.dbErrorToHttpSafe
    |> Middleware.validationErrorJson
    |> Middleware.errorJson             // or Middleware.errorHtml / Middleware.errorNegotiated
    |> Middleware.recoverAbortNegotiated
    // RING 3 (Wire & Protocol Headers — Must run on 2xx, 404, 405, 422, 500, and OPTIONS!):
    |> Compression.middleware
    |> Cors.middleware(corsCfg)
    |> Middleware.securityHeaders
    // RING 4 (Outermost — Telemetry & Correlation; NEVER bypassed by HttpError!):
    |> Tracing.dbMiddleware             // Interceptors precede Tracing.middleware in |>!
    |> Tracing.httpClientMiddleware
    |> Tracing.jobQueueMiddleware
    |> Metrics.middleware
    |> Tracing.middleware
    |> Middleware.requestLoggerJson
    |> Middleware.requestId;
```

To see why every single ring sits where it does, trace **four real requests** inbound (Ring 4 → Ring 1 → Router) and outbound (Router → Ring 1 → Ring 4):

1. **Trace 1 — `404 Not Found` (`GET /api/orders/999` raises `HttpError.notFound`):**
   - *Inbound:* `requestId` stamps `X-Request-Id` → `requestLoggerJson` starts timer → `Tracing.middleware` parses/creates W3C `traceparent` & opens `Tracing.withContext` → `Metrics.middleware` increments `weft_http_requests_in_flight` → `Tracing.*Middleware` install `Db`/`HttpClient`/`JobQueue` interceptors → Ring 3 & Ring 2 install handlers → `Session` & `Csrf` pass safe `GET` → route executes `SELECT` (emitting a `db.SELECT` child span!) and raises `HttpError.notFound("Order 999 not found")`.
   - *Outbound:* Ring 1 (`Session`/`Csrf`) is abandoned cleanly (no dirty session write needed on error!) → **Ring 2 (`Middleware.errorJson`) catches `HttpError` and returns a plain `Response(404)` value** → **Ring 3 (`Cors.middleware` + `securityHeaders`) attaches `Access-Control-Allow-Origin`, `Vary: Origin`, and `X-Content-Type-Options: nosniff`** (so browser SPAs read the JSON `404` body instead of failing with an opaque CORS error!) → **Ring 4 (`Metrics.middleware`) decrements `in_flight` and increments `status="404"`**, `Tracing.middleware` records the server span + `traceparent` response header, and `requestLoggerJson` emits one correlated `"warn"` JSON line!
2. **Trace 2 — `422 Unprocessable Entity` (`POST /api/orders` fails `Codec` validation):**
   - *Inbound:* Passes Rings 4 → 3 → 2 → 1 → `Endpoint` / `Validate.orFail` raises `ValidationError` carrying all accumulated field errors.
   - *Outbound:* **Caught at Ring 2 (`Middleware.validationErrorJson`)** → turns into `Response(422)` JSON → receives full Ring 3 (`Compression` if `≥ 256` bytes, `Cors`, `securityHeaders`) and full Ring 4 telemetry (`status_class="4xx"`).
3. **Trace 3 — `OPTIONS /api/orders` CORS Preflight (`Origin` + `Access-Control-Request-Method: POST`):**
   - *Inbound:* Enters Ring 4 (`requestId`, `Tracing`, `Metrics` `in_flight + 1`), enters `securityHeaders`, and hits **Ring 3 (`Cors.middleware`)**.
   - *Short-Circuit at Ring 3:* `Cors.middleware` validates origin, method, and requested headers and **immediately returns `204 No Content` (or `403 Forbidden`) with `Access-Control-Allow-*` and `Vary` headers—never entering Ring 2, Ring 1 (`SessionStore` / `Csrf`), or `Router`!** Unwinds out through `securityHeaders` and Ring 4 (`in_flight - 1`). Zero Redis/DB session lookups wasted on browser preflights!
4. **Trace 4 — `500` Database Fault vs. Unchecked JVM `RuntimeException`:**
   - *On `DbError`:* Ring 2 `Middleware.dbErrorToHttpSafe` logs the raw SQL failure via `Logger` and raises a redacted `HttpError(500, ...)` → caught immediately on the next line by `Middleware.errorJson` → flows normally through Ring 3 & Ring 4 (`Tracing.middleware` marks `statusOk = false` because `Status.isServerError(st)`!).
   - *On raw Java `RuntimeException`:* Unwinds via JVM `Throwable` past Rings 1–3, hits `Metrics.middleware`'s `catch (ex: Throwable)` (`recordHttp(500, startMs)`—**so `in_flight` STILL decrements!**) and `Tracing.middleware`'s `catch (ex: Throwable)` (`emitServerSpan(500, false, Some(errMsg))`), and is caught at `Server.flix`'s virtual-thread boundary to return a clean `500` HTTP response.

---

## 4. The 25-Item Master Catalog: "Weird Lines You Must Never Delete"

Bookmark this catalog. Whenever you spot an unusual line in `src/Weft/` and feel tempted to "simplify" it during a refactor, check this table first:

| # | File & Location | The Unusual Line / Pattern | Exact Failure If Deleted or "Simplified" |
|---|---|---|---|
| 1 | [`ServerHandle.flix:93`](../src/Weft/ServerHandle.flix) | `List.foldLeft(..., r#silencedLoggers)` in `stop` | `java.util.logging.LogManager` holds loggers via `WeakReference`; GC reclaims them and XNIO/Undertow resumes spamming `INFO` logs. |
| 2 | [`Server.flix:230`](../src/Weft/Server.flix) | `UndertowOptions.MAX_ENTITY_SIZE = -1i64` | Undertow resets TCP sockets mid-upload (`ECONNRESET`) instead of returning clean HTTP `413` with `Connection: close`. |
| 3 | [`Server.flix:613, 635, 649`](../src/Weft/Server.flix) | `exchange.setPersistent(false)` on `504`/`413`/`408` | Unread body bytes left on an HTTP/1.1 keep-alive socket get parsed as the next pipelined HTTP request (request smuggling). |
| 4 | [`Server.flix:463`](../src/Weft/Server.flix) | `normalizeStreamPath` percent-decode + `..` stack | `/%75ploads/x` fails stream matching while `/uploads/../api/login` spoofs streaming mode and bypasses JSON buffering. |
| 5 | [`Server.flix:928`](../src/Weft/Server.flix) | `exchange.getConnection().close()` on stream throw | Normal `OutputStream.close()` writes a valid `0\r\n\r\n` EOF chunk, tricking clients/CDNs into caching a truncated crash stream as complete! |
| 6 | [`RequestStream.flix:26`](../src/Weft/RequestStream.flix) | `readChunkResult` returning `Result` instead of `HttpError` | Raising `HttpError(413)` inside the outer handler abandons `k`, skipping `copyToLocalFile`'s `.weft-upload-*.tmp` file deletion. |
| 7 | [`TlsLoader.flix:215`](../src/Weft/Internal/TlsLoader.flix) | `"__weft_gen_${gen}__:${rawAlias}"` tagging | JSSE fetches alias, cert chain, and private key in 3 separate calls; mid-handshake hot-reload mixes new cert with old key (`decrypt_error`). |
| 8 | [`UndertowWs.flix:115-116`](../src/Weft/Internal/UndertowWs.flix) | `draining.set(false); if (not eventQueue.isEmpty()) scheduleDrain()` | Frame arriving on XNIO right before `set(false)` fails CAS and sits stranded in `eventQueue` forever. |
| 9 | [`UndertowWs.flix:176-228`](../src/Weft/Internal/UndertowWs.flix) | Enqueue `"onOpen"` *before* `channel.resumeReceives()` | Fast pipelined client frames race ahead of `onOpen`, delivering messages before `PubSub` subscriptions exist. |
| 10 | [`UndertowWs.flix:198-203`](../src/Weft/Internal/UndertowWs.flix) | `pooled.free()` in both normal and `catch` paths | Leaks XNIO direct off-heap `ByteBuffer` slabs outside JVM GC until native container OOM. |
| 11 | [`PubSub.flix:170-219`](../src/Weft/PubSub.flix) | `ReentrantLock` around `subscribe` + `unsubscribe` | Race between `subs.isEmpty() -> topics.remove` and concurrent `subscribe` deletes a newly added live subscriber. |
| 12 | [`Router.flix:144-145, 379-380`](../src/Weft/Router.flix) | `unchecked_cast` widening in `merge` / `addEntry` | Wrapping routes in `() -> checked_ecast(h())` creates *O*(*N*) nested closures and exponential Boolean unification compile times. |
| 13 | [`Codec.flix:849-862`](../src/Weft/Codec.flix) | Binding `fnOpt` and `valOpt` eagerly before `match` | Refactoring to `Option.flatMap` short-circuits on field #1 instead of accumulating all `422` form field errors at once. |
| 14 | [`Codec/Form.flix:190, 194`](../src/Weft/Codec/Form.flix) | `List.last(rawVals)` for scalar form inputs | `FormView` renders hidden `value="false"` *before* checkbox `value="true"`; switching to `List.head` makes every checked box decode as `false`! |
| 15 | [`Htmx.flix:55`](../src/Weft/Htmx.flix) | `not isBoostedOn and not isHistoryRestoreOn` + `Vary: HX-Request` | `hx-boost` links and browser Back-button cache restores render raw unstyled HTML fragments without `<head>` or CSS! |
| 16 | [`Cookie.flix:202`](../src/Weft/Cookie.flix) | `if (String.isEmpty(k) or Map.memberOf(k, acc)) acc` (**first-wins**) | Last-wins lets a compromised sibling subdomain toss `Domain=.example.com` session cookies that shadow your host session cookie. |
| 17 | [`Session.flix:494`](../src/Weft/Session.flix) | `SessionStore.updateSession` (`UPDATE` / `SET XX`) | Using `UPSERT` allows a slow concurrent tab finishing 1s later to resurrect a session row that another tab just logged out! |
| 18 | [`Crypto.flix:310`](../src/Weft/Crypto.flix) | `base64UrlEncode(bytes) == s` in `base64UrlDecodeStrict` | Non-zero trailing Base64 pad bits create 4 distinct JWT strings with identical valid signatures, bypassing token revocation caches. |
| 19 | [`SafeFs.flix:168`](../src/Weft/Internal/SafeFs.flix) | `existingAncestorOk` (`NOFOLLOW_LINKS`) *before* `createDirectories` | Calling `Files.createDirectories` first follows existing symlinks inside `root` and creates directories anywhere on the host OS. |
| 20 | [`IpAddr.flix:57-61, 88-92`](../src/Weft/IpAddr.flix) | Normalizing `::ffff:w.x.y.z` to 4-byte IPv4 in CIDR match | Dual-stack JVM sockets report IPv4 proxies as 16-byte `::ffff:10.x.y.z`, failing `"10.0.0.0/8"` trusted-proxy matching and rate-limiting the load balancer! |
| 21 | [`Db.flix:22-36`](../src/Weft/Db.flix) | `eff Db` returning `Result` + call-site `unwrapDb` | Raising `DbError` inside outer `Postgres.runWith`/`Sqlite.runWith` jumps *outside* inner `Db.transaction` blocks, skipping `ROLLBACK`! |
| 22 | [`Postgres.flix:146-152`](../src/Weft/Db/Postgres.flix) | Keeping `rawDbName` percent-encoded in JDBC URL | Decoding `%3F` into `?` lets a database name inject `?socketFactory=...` arbitrary Java class instantiation into `org.postgresql.Driver`. |
| 23 | [`Jdbc.flix:432-455`](../src/Weft/Db/Jdbc.flix) | `SAVEPOINT _weft_stmt` when `depth == 1` in rollback sessions | Any tested `409` SQL constraint error puts the shared Postgres test connection into `SQLSTATE 25P02`, breaking all subsequent steps. |
| 24 | [`JobStore.flix:368, 377, 386`](../src/Weft/JobStore.flix) | `WHERE id = ? AND status = 'running' AND attempts = ?` | Without attempt fencing, a stalled zombie worker waking up after lease reclamation overwrites the active second worker's status. |
| 25 | [`HttpClient.flix:520-538`](../src/Weft/HttpClient.flix) & [`BehaviorRunner.flix:174-191`](../src/Weft/BehaviorRunner.flix) | `bodyStream.close()` on `cf.isDone()`; 50ms `workerExited` poll | `cf.cancel(true)` is a no-op on already-completed un-awaited futures (leaking sockets); blocking `reqQ.put` deadlocks `flix test` on pure worker crash. |

---

## 5. Flix `0.82.3` Compiler Error & Compile-Speed Troubleshooting Guide

When a Flix compiler error looks puzzling at 11 PM, match it against these nine exact patterns:

| Compiler Message or Symptom | Root Cause & 30-Second Fix |
|---|---|
| `Unable to unify the Boolean formulas: 'ef + HttpError' and 'ef'` | One branch of `if`/`match` raises `HttpError` while the other invokes `next()` (`\ ef`). Wrap the narrower branch in **`checked_ecast(next())`**. |
| `Unable to unify the types: 'ObjCodec[Foo, Int32 -> Foo]' and 'ObjCodec[Foo, Foo]'` | Inside `Codec.obj("Foo", mkFoo) \|> ... \|> Codec.finish`: your curried `mkFoo` constructor expects one more `Int32` argument than you piped `reqField` / `optField` calls for (or two fields are out of order). |
| `Region variable 'rc' escapes its scope` | A closure, `Ref[..., rc]`, or `TestSession[rc]` is escaping `region rc { ... }` or being captured inside `new Runnable`. Keep `region rc` outside the consumer, use `BehaviorRunner.bridgePureApp` in E2E tests, or use `SyncCell[s]` (`Global`) across threads. |
| Parse error or `Undefined method 'run'` inside `new Runnable` | `run` is a reserved keyword in Flix (`run { ... } with ...`)! Prefix Java method names matching Flix keywords with `$` and include explicit `_this`: **`def $run(_this: Runnable): Unit \ IO = ...`**. |
| `Undeclared namespace` on `pub mod A.B.C` in a new file | Flix requires intermediate parent modules `pub mod A {}` and `pub mod A.B {}` to exist when `A.B.C` is introduced (`bin/weft`'s `ensure_parent_modules` automates this for apps; add parent `pub mod` declarations when creating new sub-namespaces in `src/Weft/`). |
| `Unexpected effect 'IO'` inside a pure helper or `ToString` instance | You called a benign Java formatter (`Instant.ofEpochMilli`, `Character.toString`) in pure code. Audit thread safety/determinism first; if pure, scope the single FFI expression in `unsafe IO { ... }` (never wrap mutable or network state!). |
| `Ambiguous method` on overloaded Java constructor/method | Passing a subtype (e.g. `GZIPInputStream` where `InputStream` or another overload matches) needs an upcast: **`checked_cast(gis)`**. |
| `MethodTooLargeException: Method too large: Clo$...applyFrame` | A single function or `@Test` body contains >100 sequential algebraic effect suspension points, overflowing the JVM's 64 KiB method bytecode cap. Extract 3–4 logical phases into named helper `def`s. |
| `flix check` suddenly jumps from `2s` to `25s` after adding 30 routes | Chaining 80+ heterogeneous `\|> Router.get(...)` calls across 20+ distinct effects in one giant expression stresses Boolean unification. Define a concrete `pub eff alias AppEffects = { ... }`, call `\|> Router.widen` per feature slice (`NoteRoutes.routes() \|> Router.widen`), and combine slices with **`Router.concat(s1 :: s2 :: Nil)`**! |

---

## 6. Four Concrete Solo-Maintainer Playbooks

### Playbook A: Adding a New Capability + Pure / InMemory / Prod / Tracing Handlers

Suppose you want to add an outbound SMS capability (`Sms`) following **Golden Law #1** (shared pure transition logic across `runPure` + `runInMemory` via `SyncCell`) and **Golden Law #2** (`Result`-returning raw `eff` operations so inner `Db.transaction` blocks never lose `ROLLBACK`, unwrapped at public call-site helpers). Use this exact compilable Flix skeleton:

```flix
pub mod MyApp.Sms {
    use MyApp.Sms
    use Time.Clock
    use Util.Json.Json.{JObject, JString}
    use Weft.HttpClient
    use Weft.HttpError
    use Weft.Internal.SyncCell
    use Weft.Random
    use Weft.Status
    use Weft.Tracing

    pub type alias SmsMessage = {
        to   = String,
        body = String
    }

    // 1. Raw capability returns Result across handler boundary (Golden Law #2!)
    pub eff Sms {
        def rawSend(msg: SmsMessage): Result[String, String]
    }

    // Call-site helper raises HttpError(502) INSIDE any enclosing transaction/span!
    pub def sendOrBadGateway(msg: SmsMessage): String \ {Sms, HttpError} =
        match Sms.rawSend(msg) {
            case Ok(providerId) => providerId
            case Err(reason)    => HttpError.raise(Status.badGateway(), "SMS delivery failed: ${reason}")
        }

    // 2. Shared pure state transition (Golden Law #1 — written ONCE!)
    def recordStep(
        msg: SmsMessage,
        cur: (Int32, List[SmsMessage])
    ): (Result[String, String], (Int32, List[SmsMessage])) = {
        let (seq, sentRev) = cur;
        let nextSeq = seq + 1;
        (Ok("sms_mock_${nextSeq}"), (nextSeq, msg :: sentRev))
    }

    // 3a. 100% pure region-scoped recording handler for zero-IO unit tests
    pub def runRecording(f: Unit -> a \ ef): (a, List[SmsMessage]) \ (ef - Sms) =
        region rc {
            let st = Ref.fresh(rc, (0, Nil));
            let out = run {
                f()
            } with handler Sms {
                def rawSend(msg, k) = {
                    let (res, nextSt) = recordStep(msg, Ref.get(st));
                    Ref.put(nextSt, st);
                    k(res)
                }
            };
            let (_, sentRev) = Ref.get(st);
            (out, List.reverse(sentRev))
        }

    // 3b. Thread-safe concurrent in-memory handler for local dev (reuses recordStep!)
    pub def runInMemory(
        cell: SyncCell[(Int32, List[SmsMessage])],
        f: Unit -> a \ ef
    ): a \ (ef - Sms) + IO =
        run {
            f()
        } with handler Sms {
            def rawSend(msg, k) =
                k(SyncCell.modify(cell, cur -> recordStep(msg, cur)))
        }

    // 4. Production driver over Weft.HttpClient (zero raw sockets needed — inherits timeouts & tracing!)
    pub def runWithHttp(apiUrl: String, apiKey: String, f: Unit -> a \ ef): a \ (ef - Sms) + HttpClient =
        run {
            f()
        } with handler Sms {
            def rawSend(msg, k) = {
                let payload = JObject(Map#{"to" => JString(msg#to), "body" => JString(msg#body)});
                let req = HttpClient.postJsonReq(apiUrl, payload)
                    |> HttpClient.withHeader("Authorization", "Bearer ${apiKey}");
                let res = match HttpClient.send(req) {
                    case Err(netErr) => Err(netErr)
                    case Ok(resp) =>
                        if (HttpClient.resIsSuccess(resp)) Ok(HttpClient.resBody(resp))
                        else Err("HTTP ${HttpClient.resStatus(resp)}: ${HttpClient.resBody(resp)}")
                };
                k(res)
            }
        }

    // 5. Zero-touch Tracing interceptor (re-performs Sms while recording child client spans!)
    pub def withTracing(f: Unit -> a \ ef): a \ ef + {Sms, Tracing, Clock, Random} =
        run {
            f()
        } with handler Sms {
            def rawSend(msg, k) = {
                let res = Tracing.inSpanResult(
                    "sms.send",
                    "client",
                    ("messaging.system", "sms") :: Nil,
                    () -> Sms.rawSend(msg)
                );
                k(res)
            }
        }
}
```

Look how cleanly every piece clicks together: `runRecording` and `runInMemory` share `recordStep` with zero duplicate state logic; `runWithHttp` composes directly over `Weft.HttpClient` (inheriting SSRF blocks, deadlines, and `HttpClient.runRecording` in `DbTest.drainJobsRecording`!); and `withTracing` records failed spans automatically whenever `rawSend` returns `Err` or throws!

### Playbook B: Adding a New SQL Dialect (e.g., MySQL 8.0+ / MariaDB)

1. **`Weft.Sql.Dialect` (`src/Weft/Sql/Dialect.flix`):** Add `case Mysql` to `pub enum Dialect`. Keep `?` placeholders in `formatPlaceholders`; map `SqlType` renderings in `renderType` (`BigInt` → `"BIGINT"`, `Text` → `"TEXT"`, `Jsonb` → `"JSON"`). Enable `SET SESSION sql_mode = 'ANSI_QUOTES,STRICT_TRANS_TABLES'` on every opened connection in `openRawConnection` so `Dialect.quoteIdent`'s ANSI `"ident"` quoting works identically across SQLite, PostgreSQL, and MySQL without forking AST builders!
2. **`src/Weft/Db/Mysql.flix` & `Jdbc.flix`:** Reuse `ConnectionPool.flix` and `Jdbc.runPooledDb` (`SAVEPOINT _weft_sp_N` works natively on InnoDB!). In `Jdbc.classifySqlException`, map MySQL duplicate-key/FK error codes (`1062`, `1451`, `1452`, and `SQLState` prefix `"23"`) to `DbError.Kind.ConstraintViolation`, and use `Statement.RETURN_GENERATED_KEYS` (`withPreparedKeys`) for `doInsertAndGetIdMysql`.
3. **`Schema.flix`, `Migration.flix`, and `JobStore.flix`:**
   - In `Schema.flix`, query `information_schema.tables`, `information_schema.columns`, and `information_schema.statistics` filtered by `table_schema = DATABASE()`.
   - In `Migration.flix`, guard `Migration.runAll` with MySQL's session advisory lock `SELECT GET_LOCK('weft_migrations', 30)` / `DO RELEASE_LOCK('weft_migrations')`.
   - In `JobStore.flix`, MySQL `8.0.1+` natively supports `SELECT id FROM _weft_jobs ... FOR UPDATE SKIP LOCKED`; pair it with an immediate `UPDATE _weft_jobs SET status = 'running', attempts = attempts + 1 WHERE id = ?` inside the same `Db.transaction` (since MySQL lacks `UPDATE ... RETURNING`), keeping the exact same `AND attempts = ?` zombie-worker fence on completion!

### Playbook C: Upgrading Weft to a New Flix Compiler or JDK Release

When upgrading `flix` in `flix.toml` (and `DEFAULT_FLIX_VERSION` in `bin/weft`) or moving from JDK 21 to JDK 25+:
1. **Bump Version Constants Atomically:** Update `flix = "..."` in root `flix.toml`, `book/app/flix.toml`, `examples/*/flix.toml`, and `DEFAULT_FLIX_VERSION` at the top of `bin/weft`.
2. **Audit the 4 FFI & Cast Seams:** Run `flix check` first. If the new Flix compiler tightens Java FFI nullability, region inference, or keyword reservations (`$run`), fix signatures in `src/Weft/Internal/` (`SyncCell.flix`, `SafeFs.flix`, `TlsLoader.flix`, `UndertowWs.flix`, `PgTestServer.flix`) and `Router.flix`—never scatter raw Java imports into domain modules.
3. **Verify Carrier-Thread Pinning Under Virtual Threads:** Run the concurrency and server test suite under **`JAVA_TOOL_OPTIONS="-Djdk.tracePinnedThreads=full"`** (`flix test`). Confirm **zero** `VirtualThread` carrier-pinning stack traces appear across `Server`, `UndertowWs`, `ConnectionPool`, `Sqlite`, `Postgres`, `Redis`, `Cache`, and `RateLimiter` (every lock in Weft uses `ReentrantLock` or `Semaphore`, never `synchronized` monitors!).
4. **Check Bytecode Method Size Headroom:** If a new Flix codegen emits slightly larger continuation frames and triggers `MethodTooLargeException: Clo$...applyFrame` in a large test or `Resource.toPanel`, split the closure body into 2–3 named private helper functions.

### Playbook D: The 5 Mechanical Verification Harnesses & 3-Year Triage Checklist

Before tagging any release—or whenever you finish changing a core seam—run these **five mechanical verification harnesses** from the repository root:

```bash
flix check                                      # 1. Static types, regions & Boolean effect rows (<4s)
flix test                                       # 2. Full unit, parity, fuzz, DB & cleanup-safety suite
python3 tools/test_weft_cli.py                  # 3. Unit & security tests for bin/weft CLI
./tools/verify-book.sh                          # 4. Build .fpkg, verify App Book & run book/app E2E
./tools/verify-scaffold.sh                      # 5. Offline-vendor & test 10 scaffolded architectures
```

And if a test fails three years from now and the cause isn't obvious within 60 seconds, walk this **6-step diagnostic triage checklist** in order:
1. **Did a resource leak (pool timeout, stuck `in_flight` gauge, leftover `.tmp` file, `SQLSTATE 25P02`)?** → Check Section 2: an abortive algebraic effect (`HttpError`, `ValidationError`, `Assert`, `Abort`) abandoned a continuation `k` and bypassed cleanup after `f()`.
2. **Did a browser/CORS header, compression header, or metric disappear on `4xx`/`5xx` responses?** → Check Section 3: an error-discharging middleware from Ring 2 was accidentally placed *outside* Ring 3 or Ring 4.
3. **Did `flix test` hang without printing an error?** → Check virtual-thread shutdown / rendezvous loops (`BehaviorRunner.bridgePureApp` 50ms `workerExited` check, `ServerHandle.stop`, `JobWorker.stop`, `Health.evaluateWithTimeout` latch deadline)—never replace bounded `.poll(timeout)` / `.offer(timeout)` with unbounded `.take()` / `.put()`.
4. **Did a pure test and a real SQLite/Postgres test diverge (`E2E_MODE=both` parity failure)?** → Check case sensitivity (`LIKE` vs `ILIKE`), NULL sorting/equality (`IS NULL`), SQLite `PRAGMA foreign_keys = ON` / `query_only = ON`, or whether `TestSession` cookie/CSRF headers differed across redirects.
5. **Did PostgreSQL tests fail locally on macOS with a socket or template error?** → Check `/tmp/wpg-*` permissions/disk space, `WEFT_PG_BIN`, and verify no background connection remained attached before `CREATE DATABASE ... TEMPLATE` (`terminateDbSessions`).
6. **Did a freshly scaffolded `weft new` project fail `flix check` after a public API change in `src/Weft/`?** → Update the corresponding template generator in `bin/weft` (`generate_vertical`, `generate_hexagonal`, `generate_minimal`) and re-run `./tools/verify-scaffold.sh`.

---

## Closing Words

Frameworks rot when nobody left on the team remembers *why* the walls were load-bearing, so people start plastering new layers over old mysteries until every simple change takes a committee and a prayer.

Nothing in Weft is magic. You have now walked every single room in the house: the 23-line core, the four audited cast patterns, the XNIO-to-virtual-thread handoff, the generation-tagged TLS aliases, the lock-free WebSocket actors, the 4-state router lattice, the 10-projection `Codec`, the `Json` form pivot, the 4-layer XSS `View` serializer, the anti-resurrection sessions, the `Result`-returning `Db` boundary, the dual-pool SQLite WAL router, the two-way `Schema` verifier, the attempt-fenced outbox, the 5-bound RESP2 parser, the `\ Assert` sentinel channel, the `bridgePureApp` virtual-thread rendezvous, the `<2ms` `PgTestServer` warm clone pool, and the four closure-erasure seams of `Weft.Admin`.

Keep subtracting redundant layers. Keep capabilities honest in function signatures. Keep real database tests fast enough to run on every save. The loom is yours—keep it tight.

---

[← Previous: Chapter 19](19-existential-free-admin-tracing-metrics-health.md) · [Table of Contents](README.md)
