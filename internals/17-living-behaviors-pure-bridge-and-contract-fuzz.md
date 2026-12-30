[← Previous: Chapter 16](16-redis-resp2-sigv4-s3-httpclient-mailer-env.md) · [Table of Contents](README.md) · [Next: Chapter 18 →](18-sub-2ms-postgres-testing-pgtestserver-and-dbtest.md)

*Part V · Verification Engines, Operator Tooling, CLI & Solo Maintainer Craft · Chapter 17*

# Living Specifications (`Weft.Behavior`), Virtual-Thread Pure Bridges & `ContractFuzz`

> *Separate Gherkin files and QA spreadsheets begin lying the afternoon after release. The only specification that never drifts is one emitted directly by the end-to-end tests gating every commit.*

Two of the most inventive pieces of systems programming in all of Weft live inside [`src/Weft/Behavior.flix`](../src/Weft/Behavior.flix) and [`src/Weft/BehaviorRunner.flix`](../src/Weft/BehaviorRunner.flix). Experienced JVM and functional engineers routinely pause when reading user tests and ask **how on earth two things even typecheck**:

1. **Every assertion helper in `Weft.TestAssert` (`status`, `redirectsTo`, `bodyContainsText`, `jsonPathEq`) and every story block `Behavior.action("Sign in and apply promo", () -> ...)` has effect signature `\ Assert`—100% pure, zero `IO`, zero custom effect token!** Yet when that exact test runs inside `BehaviorRunner.record`, `/_behaviors` captures nested Product Manager story stages, human-readable verified assertion bullets attached to each HTTP step, request/response latencies, and deeply redacted payloads—**with zero `ThreadLocal`s and zero static JVM globals!**
2. **A pure Flix handler stack (`NoteStore.runPure`, `SessionStore.runPure`, `TestEffects.runWebInfra`) holds its mutable state inside lexical `region rc` `Ref`s that cannot escape `run { ... }`.** Yet `BehaviorRunner.bridgePureApp` hands your E2E test an ordinary `App[IO]` (`Request -> Response \ IO`) that executes 15 sequential HTTP requests in memory while preserving every session cookie, CSRF secret, and created database row across all 15 requests!

Together with [`BehaviorUi.flix`](../src/Weft/BehaviorUi.flix), [`TestClient.flix`](../src/Weft/TestClient.flix), [`TestSession.flix`](../src/Weft/TestSession.flix), [`TestAssert.flix`](../src/Weft/TestAssert.flix), [`TestEffects.flix`](../src/Weft/TestEffects.flix), and [`ContractFuzz.flix`](../src/Weft/ContractFuzz.flix), these eight modules (`4,945` lines of Flix) form Weft's verification engine:

| Module | Lines | Core Responsibility |
|---|---|---|
| [`src/Weft/Behavior.flix`](../src/Weft/Behavior.flix) | `883` | `\ Assert` sentinel multiplexing, lexical `RecordingState`, 5-surface recursive secret redactor, JSON persistence, and PR-diffable Markdown specs |
| [`src/Weft/BehaviorRunner.flix`](../src/Weft/BehaviorRunner.flix) | `344` | `DualRunner` (`E2E_MODE=pure\|real\|both`), `captureAssert` red-failure snapshots, and `bridgePureApp` virtual-thread rendezvous queues |
| [`src/Weft/BehaviorUi.flix`](../src/Weft/BehaviorUi.flix) | `1,082` | Zero-JS server-rendered `/_behaviors` workspace, `StoryGroup` folding, `prioritizeAssertions`, action-input chip extraction, and constant-time bearer auth |
| [`src/Weft/TestClient.flix`](../src/Weft/TestClient.flix) | `348` | Zero-socket in-memory request helpers, single-pass HTML entity decoder, and comment/script-skipping HTML tag/attribute scanner (`extractCsrfToken`) |
| [`src/Weft/TestSession.flix`](../src/Weft/TestSession.flix) | `1,296` | Region-pure (`TestSession[r]`) stateful browser: RFC 6265 cookie jar, `301`–`308` & `HX-Redirect` follower, cross-origin header stripping, and auto-CSRF |
| [`src/Weft/TestAssert.flix`](../src/Weft/TestAssert.flix) | `469` | Behavior-aware HTTP/HTML/JSON assertions and custom `parseJsonPath` (`items[0].id`, escaped `meta.a\.b`) |
| [`src/Weft/TestEffects.flix`](../src/Weft/TestEffects.flix) | `149` | Deterministic pure handlers (`runFixedClock`, `runSteppingClock`, `runManualClock`, `runCollectingLogger`, `runWebInfra`) |
| [`src/Weft/ContractFuzz.flix`](../src/Weft/ContractFuzz.flix) | `374` | 3-pass automated endpoint contract fuzzer (auth guards, negative boundaries, SplitMix64 valid samples & output codecs) + job/topic contract property tests |

Let's open each module and trace every gear in this clockwork from the bottom up.

---

## 1. Multiplexing Living Specs Over `Assert` Without `IO` (`Behavior.flix`)

### The Three-Way Design Bind

Appreciate the constraint triangle we faced when designing `TestAssert` and `Behavior.action`:
- Developers call `TestAssert.status(200, res)`, `TestAssert.redirectsTo("/checkout", res)`, and `TestAssert.eq("Cart total", "$45.00", actual)` inside **pure unit tests** (`@Test def testPricing(): Unit \ Assert`). If `TestAssert` performed `IO` or demanded a custom `BehaviorLog` effect in its signature, every pure unit test in every Weft codebase would either lose purity or require extra handler boilerplate!
- Yet when that *exact same* assertion runs inside `BehaviorRunner.record`, we want `TestAssert.redirectsTo("/checkout", res)` to automatically attach `"Redirects to /checkout"` onto the HTTP `POST /cart` step it just verified, and `Behavior.action("Apply coupon WELCOME10", () -> ...)` to group every HTTP exchange inside its lexical scope under that story heading.
- And we **refused to use JVM `ThreadLocal`s** or static mutable registries. `flix test` executes `@Test` functions concurrently across worker threads; static state races across parallel tests, leaks across uncaught exceptions, and breaks whenever code hops across virtual threads.

Here is the insight in [`src/Weft/Behavior.flix:326-501`](../src/Weft/Behavior.flix) that resolves all three constraints simultaneously:

**Flix's built-in `Assert` (`pub eff Assert { def assert(cond: Bool, msg: RichString): Unit }`) is not an opaque compiler intrinsic—it is an ordinary algebraic effect that can be intercepted by a lexical `with handler Assert`!**

### The Three Sentinel Markers & Exception-Safe Stage Stacks

Look at the three sentinel markers and pure signaling functions in [`src/Weft/Behavior.flix:326-401`](../src/Weft/Behavior.flix):

```flix
def notePrefix(): String = "__weft_behavior_note__:"
def stagePushPrefix(): String = "__weft_behavior_stage_push__:"
def stagePopMarker(): String = "__weft_behavior_stage_pop__"

def rethrow(ex: Throwable): a =
    unsafe IO { throw ex }

pub def action(description: String, body: Unit -> a \ ef): a \ ef + Assert = {
    let trimmed = String.trim(description);
    Assert.assert(true, RichString.fromString("${stagePushPrefix()}${trimmed}"));
    try {
        let res = body();
        Assert.assert(true, RichString.fromString(stagePopMarker()));
        res
    } catch {
        case ex: Throwable =>
            Assert.assert(true, RichString.fromString(stagePopMarker()));
            rethrow(ex)
    }
}

pub def noteAssertion(description: String): Unit \ Assert = {
    let msg = String.trim(description);
    if (String.isEmpty(msg)) ()
    else Assert.assert(true, RichString.fromString("${notePrefix()}${msg}"))
}

pub def verify(description: String, condition: Bool): Unit \ Assert =
    if (condition) noteAssertion(description)
    else Assert.fail("Verification failed: ${description}")
```

Look closely at what happens in **both** execution environments:
1. **In a plain `@Test` (outside `Behavior.withRecording`):** `Assert.assert(true, RichString.fromString("__weft_behavior_note__:..."))` hits Flix's default `@Test` `Assert` handler, which checks `if (cond) k()` and resumes immediately in ~5 nanoseconds—a 100% pure, zero-allocation no-op!
2. **Inside `Behavior.withRecording` (`Behavior.flix:463-501`):**
   `withRecording` allocates a fresh lexical `RecordingState` (`Behavior.flix:65-71`) right on the call stack:
   ```flix
   enum RecordingState {
       case RecordingState(
           ArrayList[JObject],   // stepsList: recorded BehaviorStep records
           ArrayList[String],    // stageStack: nested Behavior.action(...) labels
           ArrayList[String]     // pending: assertions noted BEFORE the 1st HTTP call
       )
   }
   ```
   Because `stepsList`, `stageStack`, and `pending` are freshly allocated per `withRecording` invocation and captured lexically by `wrapRecordingWithState` and `handler Assert`, **16 `@Test` scenarios running in parallel inside `flix test` share zero state and can never interleave a single stage or assertion!**

```mermaid
sequenceDiagram
    participant Test as "E2E Scenario (\ {IO, Assert})"
    participant Intercept as "Behavior.withRecording"
    participant App as "Wrapped App (RecordingState)"
    participant Runner as "BehaviorRunner.captureAssert"

    Test->>Intercept: "Behavior.action(\"Apply coupon\") -> Assert(true, stagePush)"
    Intercept->>Intercept: "Pushes \"Apply coupon\" onto lexical stageStack -> k()"
    Test->>App: "TestSession.postForm(\"/cart/coupon\", ...)"
    App->>App: "Measures latency, redacts 5 surfaces, appends BehaviorStep"
    Test->>Intercept: "TestAssert.bodyContainsText(\"-$10.00\") -> Assert(true, note)"
    Intercept->>Intercept: "recordNoteIO appends check to latest BehaviorStep#assertions -> k()"
    Test->>Intercept: "Real check fails! Assert.assert(false, \"Expected 200, got 500\")"
    Intercept->>Runner: "cond == false bypasses sentinels -> forwards Assert(false, msg)!"
```

Now read `recordNoteIO` (`Behavior.flix:345-359`) and the `Assert` handler inside `withRecording` (`Behavior.flix:476-500`) side by side:

```flix
def recordNoteIO(stepsList: ArrayList[JObject], pending: ArrayList[String], msg: String): Unit \ IO = {
    let sz = stepsList.size();
    if (sz <= 0) {
        let _ = pending.add(msg);
        ()
    } else {
        let last: BehaviorStep = unchecked_cast(stepsList.get(sz - 1) as BehaviorStep);
        if (List.memberOf(msg, last#assertions)) ()
        else {
            let updated: BehaviorStep = { assertions = List.append(last#assertions, msg :: Nil) | last };
            let _ = stepsList.set(sz - 1, unchecked_cast(updated as JObject));
            ()
        }
    }
}
```

```flix
run {
    f(wrapRecordingWithState(state, inner))
} with handler Assert {
    def assert(cond, msg, k) =
        if (cond) {
            let s = RichString.toString(msg);
            if (String.startsWith({prefix = notePfx}, s)) {
                recordNoteIO(stepsList, pending, String.drop(notePfxLen, s));
                k()
            } else if (String.startsWith({prefix = pushPfx}, s)) {
                let _ = stageStack.add(String.drop(pushPfxLen, s));
                k()
            } else if (s == popMark) {
                let sz = stageStack.size();
                if (sz > 0) { let _ = stageStack.remove(sz - 1); () } else ();
                k()
            } else {
                Assert.assert(true, msg);
                k()
            }
        } else {
            Assert.assert(false, msg);
            k()
        }
}
```

Notice three subtle engineering details here:
- **Pre-request assertion buffering (`pending`):** What if a test verifies an initial precondition (`TestAssert.eq("Initial cart count", 0, count)`) *before* sending its first HTTP request? `stepsList.size()` is `0`, so `recordNoteIO` parks the message in `pending`, and `wrapRecordingWithState` drains `pending` (`drainPendingAssertionsIO`) onto step #1 as soon as the opening HTTP exchange finishes!
- **Deduplication (`List.memberOf`):** Helper functions like `TestSession.follow` or composite assertions may check the same status or redirect header twice; `List.memberOf(msg, last#assertions)` keeps the recorded assertion list crisp and duplicate-free.
- **Zero false-positive swallowing:** Sentinels are checked **only inside `if (cond)`**. Any failing assertion (`cond == false`) unconditionally delegates straight to `Assert.assert(false, msg)`—even if a user's error string happened to mention a sentinel prefix!

### The Five-Surface Recursive Secret Redactor (`wrapRecordingWithState`)

Because `build/behaviors/*.json` and `/_behaviors/spec.md` are inspected in browsers, shared with Product Managers, and diffed in pull requests, **persisting raw HTTP traces without automatic credential scrubbing would be a security disaster**. A single login, checkout, or OAuth callback test carries plaintext passwords, `_csrf` tokens, `Authorization` keys, `cvv` card codes, and `Location: https://app.example/callback?token=eyJ...#done` redirect parameters.

Open `isSensitiveKey` (`Behavior.flix:150-178`), `redactPayload` (`Behavior.flix:257-279`), and `wrapRecordingWithState` (`Behavior.flix:407-456`). Every recorded HTTP exchange passes through **five distinct redaction surfaces** before touching memory or disk:

1. **Key Sensitivity Classifier (`isSensitiveKey`, `Behavior.flix:150-178`):**
   Lowercases and trims each key, matching six exact short identifiers (`"pwd"`, `"pin"`, `"ssn"`, `"auth"`, `"sid"`, `"pass"`) and twenty substring families (`"password"`, `"passwd"`, `"secret"`, `"token"`, `"api_key"`, `"apikey"`, `"api-key"`, `"authorization"`, `"cookie"`, `"cvv"`, `"cvc"`, `"otp"`, `"totp"`, `"private_key"`, `"privatekey"`, `"private-key"`, `"credential"`, `"session_id"`, `"sessionid"`, `"csrf"`). Notice why `"pass"` is an **exact** match rather than a substring match: a substring match on `"pass"` would falsely redact `"passenger_count"` or `"bypass_cache"`, whereas `"password"` and `"passwd"` safely match as substrings!
2. **Surface 1 — URL-Decoded Query Strings (`redactQueryString`, `Behavior.flix:183-197`):**
   Splits `Request.rawQuery(req)` on `"&"`, isolates `rawK` before `"="`, and **URL-decodes `rawK` via `Url.decodeQueryComponent(rawK)` before testing `isSensitiveKey(decodedK)`**—so percent-encoded keys like `%70assword=hunter2` or `api%5Fkey=sk_live_123` are still caught and rewritten to `${rawK}=[REDACTED]`.
3. **Surface 2 — Response `Location` Redirect Headers with `#fragment` Preservation (`Behavior.flix:423-437`):**
   Read lines 423–437 of `Behavior.flix`:
   ```flix
   let rawLoc = Response.header("Location", resp) |> Option.getWithDefault("");
   let resLoc = match String.indexOfLeft({substr = "?"}, rawLoc) {
       case None => rawLoc
       case Some(qIdx) =>
           let baseLoc = String.sliceLeft({end = qIdx}, rawLoc);
           let restLoc = String.sliceRight({start = qIdx + 1}, rawLoc);
           match String.indexOfLeft({substr = "#"}, restLoc) {
               case None =>
                   "${baseLoc}?${redactQueryString(restLoc)}"
               case Some(fIdx) =>
                   let qPart = String.sliceLeft({end = fIdx}, restLoc);
                   let fragPart = String.sliceRight({start = fIdx}, restLoc);
                   "${baseLoc}?${redactQueryString(qPart)}${fragPart}"
           }
   };
   ```
   If an OAuth or magic-link endpoint redirects to `/welcome?token=secret123#onboarding`, naive query splitting on `restLoc` without peeling `#` would eat the `#onboarding` fragment into the token's value and destroy it during `[REDACTED]` substitution! Peeling `fragPart` at `#` rewrites `/welcome?token=[REDACTED]#onboarding` cleanly.
4. **Surface 3 — Recursive JSON AST Scrubbing (`redactJsonValue`, `Behavior.flix:199-208`):**
   When `Content-Type` contains `"json"` (or the trimmed body starts with `"{"` or `"["`), `redactPayload` parses the JSON AST and walks `Json.JObject` and `JArray` recursively to arbitrary depth, replacing any value under a sensitive key—even a nested object or array—with `JString("[REDACTED]")`.
5. **Surfaces 4 & 5 — Form Bodies & `multipart/form-data` Boundaries (`redactMultipartPayload`, `Behavior.flix:210-251`):**
   - `application/x-www-form-urlencoded` payloads (plus content-type-less single-line `k=v&k2=v2` bodies that don't start with `<`) pass through `redactQueryString`.
   - `multipart/form-data` payloads split on `"Content-Disposition:"`, extract `name="<fieldName>"`, and when `isSensitiveKey(fieldName)` holds, preserve the part headers up to `\r\n\r\n` (or `\n\n`) and replace only the part's body up to the next `\r\n--` (or `\n--`) boundary marker with `"[REDACTED]"`.
   - Binary MIME types (`image/*`, `audio/*`, `video/*`, `application/octet-stream`, `application/pdf`, `application/zip`) are summarized as `"[binary ${reqCt}]"`, and text payloads are capped via `truncateBody` (`1500` chars on requests, `2400` chars on responses).

Finally, look at `Behavior.renderMarkdown` (`Behavior.flix:825-879`): `escapeMdInline` strips `\r`/`\n` and escapes `&`, `<`, `>`, while `escapeMdCode` handles paths or IDs that themselves contain backticks by switching to CommonMark's double-backtick space delimiter (`` `` ${safe} `` ``, neutralizing internal ` `` ` runs as `` ` ` ``) so generated `/_behaviors/spec.md` files can never suffer Markdown injection.

---

## 2. Line-by-Line Anatomy of `BehaviorRunner.bridgePureApp` (`BehaviorRunner.flix`)

Now open [`src/Weft/BehaviorRunner.flix:121-220`](../src/Weft/BehaviorRunner.flix) and read `bridgePureApp` line by line. This 100-line function is the single cleverest concurrency bridge in Weft—and every single line in it exists to uphold a hard invariant.

### Why Region-Scoped Pure Handlers Cannot Simply Return an `App[IO]` Closure

Suppose your application defines pure handlers for zero-IO tests:
```flix
pub def runPure(f: Unit -> a \ ef): a \ (ef - NoteStore) =
    region rc {
        let notesRef = Ref.fresh(rc, Map.empty());
        run { f() } with handler NoteStore { ... }
    }
```
Look at the two lexical lifetimes governing `notesRef` and `handler NoteStore`:
1. `notesRef` is typed `Ref[Map[Int64, Note], rc]`. If you try to write `def makePureApp(): App[IO] = region rc { ...; req -> pureApp(req) }`, Flix's region checker immediately rejects your program with `Region variable 'rc' escapes its scope`! And even if you didn't use `region rc`, **returning a closure exits `run { ... } with handler NoteStore`**, uninstalling the algebraic effect handler before the caller ever invokes `app(req1)`!
2. Conversely, if you wrapped each HTTP request individually (`req -> NoteStore.runPure(() -> pureApp(req))`), request #1 (`POST /notes`) would insert note #1 into `notesRef` and exit `region rc`, and request #2 (`GET /notes`) would allocate a **brand-new empty `Map.empty()`**—losing every session cookie, CSRF secret, and database row between requests!

### Inverting Control Over a Parked Virtual Thread & Dual Capacity-1 Rendezvous Queues

How do you keep `runPureEnv`—with all its nested `region rc` blocks and `with handler ...` frames—**live on a call stack** across 15 sequential `app(req)` calls driven from an external `(RunContext, App[IO]) -> Unit` scenario?

**You invert control across a dedicated JDK 21 virtual thread (`"weft-e2e-pure"`) that enters `runPureEnv(serve)` ONCE and parks inside a recursive `loop()`, exchanging `Option[Request]` and `Result[Throwable, Response]` values with the test thread over two capacity-1 `ArrayBlockingQueue(1)` rendezvous queues!**

```mermaid
sequenceDiagram
    participant Test as Test Thread (scenario)
    participant Sync as reqQ(1) + resQ(1) + workerExited + workerErr
    participant PureVT as Virtual Thread "weft-e2e-pure"

    Test->>PureVT: Thread.ofVirtual().name("weft-e2e-pure").start(task)
    Note over PureVT: Enters runPureEnv(serve) ONCE! All region rc Refs & handler frames stay LIVE!
    PureVT->>Sync: Parks at reqQ.take() (unmounts virtual thread cleanly!)
    Test->>Sync: app(req1) -> enqueueReq(Some(req1)) [50ms offer loop]
    Sync->>PureVT: Wakes with Some(req1) -> evaluates pureApp(req1) inside pure handlers!
    PureVT->>Sync: resQ.put(Ok(resp1)) -> loops back to reqQ.take()
    Sync->>Test: awaitRes() [50ms poll loop] returns resp1!
    Test->>Sync: app(req2) -> mutates the EXACT SAME region rc Refs!
    Note over Test: scenario completes (or fails Assert inside captureAssert)
    Test->>Sync: reqQ.offer(None, 200ms) [Poison Pill] + worker.join(1000ms)
    Sync->>PureVT: Matches case None => () -> unwinds runPureEnv & frees region rc!
```

Now walk the complete implementation in [`src/Weft/BehaviorRunner.flix:121-220`](../src/Weft/BehaviorRunner.flix) across its four phases:

#### Phase 1: The Parked Pure Server Loop (`BehaviorRunner.flix:121-168`)

```flix
pub def bridgePureApp(
    runPureEnv: (App[ef] -> Unit \ ef + IO) -> a \ IO,
    pureNowMs: Int64,
    scenario: (RunContext, App[IO]) -> Unit \ {IO, Assert}
): Unit \ {IO, Assert} = {
    let reqQ = new ArrayBlockingQueue(1);
    let resQ = new ArrayBlockingQueue(1);
    let workerExited = new AtomicBoolean(false);
    let workerErr: AtomicReference[JObject] = new AtomicReference();
    let task = new Runnable {
        def $run(_this: Runnable): Unit \ IO = {
            try {
                let serve: App[ef] -> Unit \ ef + IO = pureApp -> {
                    def loop(): Unit \ ef + IO = {
                        let raw = reqQ.take();
                        let reqOpt: Option[Request] = unchecked_cast(raw as Option[Request]);
                        match reqOpt {
                            case None => ()
                            case Some(req) =>
                                let out: Result[Throwable, Response] = try {
                                    Ok(pureApp(req))
                                } catch {
                                    case ex: Throwable => Err(ex)
                                };
                                resQ.put(unchecked_cast(out as JObject));
                                loop()
                        }
                    };
                    loop()
                };
                let _ = runPureEnv(serve);
                ()
            } catch {
                case ex: Throwable =>
                    let _ = workerErr.compareAndSet(unchecked_cast(null as JObject), unchecked_cast(ex as JObject));
                    ()
            };
            workerExited.set(true);
            let rawErr = workerErr.get();
            let sentinelEx: Throwable =
                if (not Objects.isNull(rawErr)) unchecked_cast(rawErr as Throwable)
                else checked_cast(new IllegalStateException("bridgePureApp environment exited before serving request"));
            let errOut: Result[Throwable, Response] = Err(sentinelEx);
            let _ = resQ.offer(unchecked_cast(errOut as JObject));
            ()
        }
    };
    let worker = Thread.ofVirtual().name("weft-e2e-pure").start(task);
```

Trace the **two nested `try / catch` blocks** on `"weft-e2e-pure"`:
- **Inner `try { Ok(pureApp(req)) }` (`lines 140-144`):** If request #3 throws a `RuntimeException` inside a route handler (assuming no outer crash middleware caught it), `loop()` captures `Err(ex)`, hands it across `resQ.put(...)` so the test thread rethrows `ex`, and loops back to `reqQ.take()` so clean shutdown via the `None` poison pill still works!
- **Outer `try { let _ = runPureEnv(serve); () }` (`lines 132-158`):** What if `runPureEnv` *itself* crashes during startup before calling `serve(pureApp)`—or a buggy `runPureEnv` ignores `serve` and returns immediately? The outer block records any `Throwable` into `workerErr`, sets `workerExited.set(true)`, and non-blockingly offers `Err(sentinelEx)` (`IllegalStateException("bridgePureApp environment exited before serving request")` if `workerErr` was null) into `resQ`.

#### Phase 2: The 50ms Liveness-Checked Rendezvous Loops (`BehaviorRunner.flix:169-201`)

```flix
    def workerFailureEx(): Throwable \ IO = {
        let rawErr = workerErr.get();
        if (not Objects.isNull(rawErr)) unchecked_cast(rawErr as Throwable)
        else checked_cast(new IllegalStateException("bridgePureApp environment exited before serving request"))
    };
    def enqueueReq(payload: JObject): Unit \ IO =
        if (reqQ.offer(payload, 50i64, TimeUnit.MILLISECONDS)) ()
        else if (workerExited.get()) throw workerFailureEx()
        else enqueueReq(payload);
    def awaitRes(): Result[Throwable, Response] \ IO = {
        let polled = resQ.poll(50i64, TimeUnit.MILLISECONDS);
        if (not Objects.isNull(polled))
            unchecked_cast(polled as Result[Throwable, Response])
        else if (workerExited.get()) {
            let late = resQ.poll();
            if (not Objects.isNull(late))
                unchecked_cast(late as Result[Throwable, Response])
            else
                Err(workerFailureEx())
        } else {
            awaitRes()
        }
    };
    let app: App[IO] = req -> {
        if (workerExited.get()) {
            throw workerFailureEx()
        } else ();
        enqueueReq(unchecked_cast(Some(req) as JObject));
        match awaitRes() {
            case Ok(resp) => resp
            case Err(ex)  => throw ex
        }
    };
```

> [!WARNING]
> **Why `enqueueReq` and `awaitRes` Must NEVER Be "Simplified" to `reqQ.put(...)` and `resQ.take()`!**
> Look at what happens if `runPureEnv` throws during setup (or returns early without calling `serve`):
> 1. `"weft-e2e-pure"` sets `workerExited.set(true)` and terminates. Nobody will ever call `reqQ.take()`!
> 2. Notice that on a startup crash, `reqQ` is currently **empty** (capacity `1`). So the *first* `reqQ.offer` would actually succeed in depositing `Some(req1)` into the dead queue—and then if `awaitRes` used blocking `resQ.take()` after `resQ`'s single sentinel slot was consumed (or if a second `reqQ.put` blocked on the now-full `reqQ`), **your entire `flix test` JVM would deadlock forever!**
> 3. Also spot line 183 (`let late = resQ.poll()`): if `"weft-e2e-pure"` offered its sentinel `Err` into `resQ` and flipped `workerExited = true` right after `resQ.poll(50ms)` timed out, doing one final non-blocking `resQ.poll()` guarantees we retrieve the exact exception from `resQ` rather than racing it!

#### Phases 3 & 4: `captureAssert` Unwinding Shield, Poison-Pill Teardown & Failure Replay (`BehaviorRunner.flix:202-220`)

```flix
    let ctx: RunContext = { backend = Backend.Pure, nowMs = pureNowMs };
    let res = try {
        Ok(captureAssert(() -> scenario(ctx, app)))
    } catch {
        case ex: Throwable => Err(ex)
    };
    let stop: Option[Request] = None;
    let _ = reqQ.offer(unchecked_cast(stop as JObject), 200i64, TimeUnit.MILLISECONDS);
    worker.join(1000i64);
    if (worker.isAlive()) {
        worker.interrupt();
        worker.join(200i64)
    } else ();
    match res {
        case Err(ex)            => throw ex
        case Ok(Ok(()))         => ()
        case Ok(Err(msg))       => Assert.assert(false, msg)
    }
}
```

Remember Chapter 20's core unwinding law: **`Assert.assert(false, msg)` is an abortive algebraic effect, NOT a JVM `Throwable`!** If we only wrapped `scenario(ctx, app)` in `try / catch (ex: Throwable)` without `captureAssert` (`BehaviorRunner.flix:22-30`), then whenever a test failed an assertion on step 4 of 10, Flix's outer `@Test` `Assert` handler would abandon the continuation—**jumping right over `reqQ.offer(None)` and `worker.join(1000i64)` and leaking the parked `"weft-e2e-pure"` virtual thread!** Intercepting `Assert` into `Result[RichString, Unit]` inside `captureAssert` guarantees the `None` poison pill is *always* delivered, `runPureEnv` unwinds cleanly, and any `Err(msg)` is re-asserted at line 218.

### `recordWithMode`: Fail-Closed `E2E_MODE` Parsing & Red Failure Snapshots

Look at `BehaviorRunner.recordWithMode` (`BehaviorRunner.flix:272-343`) and `Behavior.parseMode` (`Behavior.flix:110-116`):
1. **Fail-Closed `E2E_MODE` Guard:** If a CI workflow has a typo like `E2E_MODE=rela` or `E2E_MODE=prue`, naive boolean checks (`mode == "pure"`, `mode == "real"`) would both evaluate to `false` and **silently pass CI while running zero tests!** `Behavior.parseMode` returns `Err("Invalid E2E_MODE '${raw}': expected 'pure', 'real', or 'both'")`, failing `Assert` immediately.
2. **Short-Circuit & Red Failure Persistence:** When `E2E_MODE=both`, `recordWithMode` runs `runPure` inside `captureAssert` first (`pureSteps`), and only executes `runReal` (`didRunReal = runR and Option.isEmpty(pureErrOpt)`) if `Pure` passed. Whether `Pure` fails, `Real` fails, or both pass, `Behavior.writeBehavior(r#dir, rec)` **always writes `build/behaviors/<slug>.json` to disk BEFORE re-raising `Assert.assert(false, msg)`**! When a developer breaks checkout during `weft dev`, `/_behaviors` immediately turns that behavior card red (`card-fail`) and displays every HTTP step and payload recorded right up to the failed assertion.

---

## 3. Single-Pass HTML CSRF Lexing & Region-Pure Browser Simulation (`TestClient` & `TestSession`)

### Comment- & Script-Safe HTML Lexing (`TestClient.flix:78-346`)

Every server-rendered HTML app protected by `Csrf.middleware` embeds CSRF tokens in `<meta name="csrf-token" content="...">` or `<input type="hidden" name="_csrf" value="...">`. Why didn't `TestClient.extractCsrfToken` just run a 1-line regex over `Response.body(res)`?

Because regexes over HTML break in four real-world cases that routinely occur in templates and admin UIs:
1. An HTML comment `<!-- <input name="_csrf" value="stale"> -->` left in a layout template.
2. Inline JavaScript inside `<script>` or user-authored Markdown inside `<textarea>` mentioning `<input name="_csrf" value="example">`.
3. Varied attribute ordering (`value="..." type="hidden" name="_csrf"`), single quotes, unquoted attributes, or boolean attributes (`required`).
4. Double-unescaping bugs when sequential `String.replace` calls decode `&amp;lt;` → `&lt;` → `<`!

Open [`src/Weft/TestClient.flix:78-346`](../src/Weft/TestClient.flix) to see how Weft handles all four cleanly in ~260 lines of pure Flix:

- **Single-Pass Entity Decoder (`decodeHtmlEntities`, `TestClient.flix:78-141`):**
  Fast-paths strings without `'&'`. Otherwise, scans left-to-right with a regional `StringBuilder`, looking ahead at most `14` characters (`Int32.min(len, i + 14)`) for `';'` while aborting early on `'&'`, `'<'`, or whitespace. Named entities (`amp`, `lt`, `gt`, `quot`, `apos`, `nbsp`), hex references (`#x...` / `#X...`), and decimal references (`#...`) are decoded once and jump straight to `loop(semi + 1)`—never re-scanning decoded output! Notice the Unicode scalar guard on numeric references (`TestClient.flix:101-110`):
  ```flix
  case Ok(cp) if cp > 0 and cp <= 0x10FFFF and not (cp >= 0xD800 and cp <= 0xDFFF) =>
      Some(Character.toString(cp))
  ```
  Out-of-range integers, `NUL` (`0`), and unpaired UTF-16 surrogate codepoints (`0xD800..0xDFFF`, which throw `IllegalArgumentException` in `Character.toString`!) are rejected safely without throwing.
- **State-Machine Tag & Attribute Scanner (`findTagAttr` & `parseTagAttributes`, `TestClient.flix:205-346`):**
  - When `scan(pos)` encounters `"<!--"`, it jumps straight past `"-->"` (`lines 286-292`).
  - When it encounters `</...`, `<!DOCTYPE ...>`, or `<?...?>`, it skips past `'>'` (`lines 293-298`).
  - On an opening tag, `parseTagAttributes` parses double-quoted, single-quoted, unquoted, and valueless boolean attributes into `(lowercaseName, decodeHtmlEntities(rawVal))` pairs.
  - Crucially, if the tag did not match and `tagName` is `"script"`, `"style"`, or `"textarea"`, lines 332–337 jump straight to `findCloseTagEnd("</script", afterTag, lowerHtml, len)` (and likewise for `</style` and `</textarea`)—completely skipping raw text/code bodies!
  - `extractCsrfToken` (`TestClient.flix:148-154`) checks `<meta name="csrf-token" content="...">` (`requireNonEmpty = true`) first, falling back to `<input name="_csrf" value="...">`.

### Inside `TestSession[r]`: 100% Region-Pure RFC 6265 Cookie Jar & Redirect Engine (`TestSession.flix`)

Open [`src/Weft/TestSession.flix:36-82`](../src/Weft/TestSession.flix). `TestSession[r: Region]` holds **13 region-scoped `Ref[..., r]` cells** (`cookies`, `defaultHeaders`, `followRedirects`, `maxRedirects`, `autoCsrf`, `csrfToken`, `remoteAddr`, `secure`, `host`, `nowMs`, `lastUrl`, `lastRequest`, `lastResponse`). Calling `TestSession.get("/dashboard", app, sess)` has effect signature:

```flix
pub def get(path: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]}
```

Notice there is **zero `IO` effect** added by `TestSession`! When `app` is pure, an entire 20-step multi-tab login, CSRF form submission, HTMX fragment swap, and logout test runs inside `region rc { ... }` in microseconds.

Walk the four protocol rules implemented in `TestSession.flix:905-1294`:

1. **RFC 6265 Cookie Path, Domain & Host-Only Boundaries (`TestSession.flix:1076-1093`):**
   ```flix
   def cookiePathMatches(cookiePath: String, reqPath: String): Bool =
       if (cookiePath == "/" or cookiePath == reqPath) true
       else if (String.startsWith({prefix = cookiePath}, reqPath)) {
           if (String.endsWith({suffix = "/"}, cookiePath)) true
           else String.charAt(String.length(cookiePath), reqPath) == '/'
       } else false

   def cookieDomainMatches(domainOpt: Option[String], hostOnlyOpt: Option[String], reqHostOpt: Option[String]): Bool =
       match (domainOpt, hostOnlyOpt, reqHostOpt) {
           case (Some(dom), _, Some(h)) =>
               h == dom or String.endsWith({suffix = ".${dom}"}, h)
           case (Some(dom), _, None) =>
               dom == "localhost"
           case (None, Some(origH), Some(h)) =>
               h == origH
           case (None, _, _) =>
               true
       }
   ```
   Look at both boundary guards:
   - A cookie with `Path=/admin` matches `/admin` and `/admin/users` (`charAt == '/'`), **never** `/administrator`!
   - A cookie with `Domain=example.com` (leading dot stripped per RFC 6265 §5.2.3) matches `example.com` and `sub.example.com` (`.${dom}` suffix), **never** `evil-example.com`! Conversely, a cookie *without* a `Domain` attribute sets `hostOnly = reqHostOpt` (`lines 1251-1254`) so a host-only cookie set on `app.example.com` is **never** leaked to `cdn.example.com`.
   - `Secure` cookies are sent only when `withSecure(true)` is set on the session or the request carries `X-Forwarded-Proto: https` (`lines 1113-1115`).
2. **Overflow-Safe `Max-Age` Precedence Over `Expires` (`TestSession.flix:1139-1294`):**
   In `parseMaxAgeExpired`, if a server sends `Max-Age=99999999999999999999999999` (exceeding `Int64.maxValue()`), `Int64.fromString` returns `None`. Instead of dropping `Max-Age` as malformed, `parseMaxAgeExpired` checks `isAllAsciiDigits` (`Some(false)`, i.e., far-future non-expired) and `"-"` + `isAllAsciiDigits` (`Some(true)`, i.e., immediately expired, triggering `Map.remove(k, m)` in `absorbCookies`)! Per RFC 6265 §5.3, `maxAgeExpOpt` takes strict precedence over `expiresMsOpt` (which parses 4 HTTP date formats against `withNowMs`, response `Date`, or wall clock).
3. **`301`–`308` & HTMX `HX-Redirect` Following + Cross-Origin Credential Stripping (`TestSession.flix:353-434`, `905-993`):**
   Look at `buildRedirectRequest` (`lines 353-376`) and `redirectLocation` (`lines 905-914`):
   - `redirectLocation` recognizes both standard `301`/`302`/`303`/`307`/`308` `Location` headers **and** HTMX `200 OK` responses carrying `HX-Redirect`!
   - `resolveRedirectTarget` strips `#fragment`, normalizes RFC 3986 `.` and `..` path segments (`resolveDotSegments`), resolves relative paths (`"step2"` or `"?tab=billing"` against the current directory/path), and detects cross-origin hops (`http://other-host/...`) by comparing normalized hosts (`normalizeHost`, preserving bracketed IPv6 `[::1]` while stripping `:port`).
   - On `301`/`302`/`303`, the hop switches to `Request.get(resolvedPath)` (dropping the POST body and `Content-Type`). On `307`/`308`, method and `Request.bodyValue(curReq)` are preserved, stale `Cookie` headers are stripped so `attachSessionState` re-computes cookies from the updated jar, **and if `isCrossOrigin` is `true`, per-request `Authorization`, `X-CSRF-Token`, and `Host` headers are automatically stripped** so credentials never leak across origins!
4. **Dual-Mode CSRF Ergonomics & `TestAssert.parseJsonPath`:**
   `TestSession` gives tests *both* opt-in `withAutoCsrf(true)` (which attaches `X-CSRF-Token` on `POST`/`PUT`/`PATCH`/`DELETE` whenever `hasExplicitCsrfInBody` sees no explicit `_csrf` field) *and* explicit `*WithCsrf` / `hx*WithCsrf` helpers (`postFormWithCsrf`, `hxPostFormWithCsrf`, `deleteWithCsrf`) so writing negative tests that intentionally omit CSRF tokens (`hxPostForm`) stays effortless. On the assertion side, [`src/Weft/TestAssert.flix:248-387`](../src/Weft/TestAssert.flix) implements a dedicated `parseJsonPath` lexer (`PathStep.Field` / `PathStep.Index`) supporting `items[0].id`, `items.0.id`, and backslash-escaped keys like `meta.a\.b`, calling `Behavior.noteAssertion` automatically on every passing check.

---

## 4. Zero-JS `BehaviorUi` (`/_behaviors`) & Three-Pass Generative `ContractFuzz`

### Inside `BehaviorUi.flix`: Dual-Audience Portal Rendering (`1,082` Lines)

Open [`src/Weft/BehaviorUi.flix`](../src/Weft/BehaviorUi.flix). `BehaviorUi.serve(ui, inner)` (`lines 143-194`) wraps any `App[ef]` and intercepts six `GET` documentation endpoints (`/_behaviors`, `/_behaviors/`, `/_behaviors/report.json`, `/_behaviors/spec.md`, `/_docs/openapi.json`, `/_docs/swagger`), passing all other traffic untouched to `inner(req)`:

- **Constant-Time Bearer Gate (`withBearerToken`, `BehaviorUi.flix:124-137`):**
  In staging or internal production environments, `BehaviorUi.withBearerToken(token, ui)` protects all six portal and OpenAPI routes with `Crypto.constantTimeEq(token, supplied)`—and explicitly denies empty `""` tokens with `401 Unauthorized` + `WWW-Authenticate: Bearer` so an unset `SPEC_TOKEN=""` env var fails closed!
- **Story Folding & Signal Prioritization (`groupByStage` & `prioritizeAssertions`, `BehaviorUi.flix:719-751`):**
  When a test uses `Behavior.action(...)`, `groupByStage` folds consecutive `BehaviorStep`s sharing the same `stage` label into numbered `StoryGroup` cards, summing `totalMs` and deduplicating assertions. Then `prioritizeAssertions` filters out routine plumbing checks (`"Status is 200 OK"`, `"Status is 303 See Other"`) *whenever* at least one richer domain assertion exists on that story step (preserving them if they are the *only* assertion so a step is never left blank!).
- **Multi-Format Redacted Input Chips (`formatActionInputs`, `BehaviorUi.flix:803-912`):**
  To show Product Managers what data the user submitted on each step without opening raw HTTP bodies, `formatActionInputs` extracts up to `6` compact `key: value` chips (hiding `_csrf`, `csrf`, and `return_to`, masking sensitive keys as `"••••"`, and trimming values at `48` chars):
  - For JSON objects (`parseJsonInputPairs`), it even detects GraphQL envelopes (`isGraphQlEnvelope`: keys subset of `{"query", "variables", "operationName"}` whose query starts with `{`, `query`, `mutation`, or `subscription`) and surfaces a clean `query: mutation { ... }` chip!
  - For `multipart/form-data` (`parseMultipartInputPairs`), file parts extract `filename="avatar.png"` instead of binary bytes.
  - For empty-body `GET` requests, it extracts query-parameter chips directly from `?q=...`!

### Inside `ContractFuzz.flix`: The Three-Pass Contract Verification Engine

Hand-written E2E scenarios prove business workflows, **but humans forget to write negative tests for every new endpoint**. Open [`src/Weft/ContractFuzz.flix:100-208`](../src/Weft/ContractFuzz.flix) and read `fuzzEndpointsWith`:

```flix
// Pass 1: Auth boundary check on protected endpoints
if (c#checkAuthGuards and Endpoint.metaAuth(em) != AuthSpec.Public) {
    let anonReq = Endpoint.sampleMetaRequest(epSeed, c#pathParams, em);
    let anonRes = sendReq(anonReq);
    let code = Response.statusCode(anonRes);
    Ref.transform(n -> n + 1, authCount);
    if (code == 401 or code == 403 or code == 302 or code == 303) ()
    else Ref.transform(xs -> "${epKey} [auth-guard]: expected 401/403/302/303 ..., got HTTP ${code}" :: xs, failures)
} else ();

// Pass 2: Negative / malformed boundary payloads
List.forEach(match (badLabel, badReq) -> {
    let res = sendReq(attachAuth(badReq));
    let code = Response.statusCode(res);
    Ref.transform(n -> n + 1, negCount);
    if (code == 400 or code == 422) ()
    else Ref.transform(xs -> "${epKey} [negative: ${badLabel}]: expected HTTP 400 or 422, got HTTP ${code}" :: xs, failures)
}, Endpoint.invalidMetaRequests(c#pathParams, em));

// Pass 3: Generative valid payloads + output Codec verification
```

Trace all **three automated passes** across every `EndpointMeta` registered on your `Router`:
1. **Pass 1 — The Auth Guard Law (`lines 122-134`):** For every endpoint whose `Endpoint.metaAuth(em)` is not `AuthSpec.Public`, `ContractFuzz` synthesizes a valid sample request *without* `authHeaders` (`anonReq`). If the server returns anything other than `401`, `403`, `302`, or `303` (for instance, a `200 OK` because someone forgot to wrap a new sub-router in `Auth.requireBearer` or `Auth.sessionOrRedirect`!), `ContractFuzz` flags `[auth-guard]` immediately.
2. **Pass 2 — The Negative Boundary Law (`lines 137-149`):** Attaches `authHeaders` to every malformed JSON body, missing required field, wrong primitive type, and constraint-violating value synthesized by `Endpoint.invalidMetaRequests(c#pathParams, em)` (see Chapter 07 & Chapter 08). Every single negative request **must** return `400` or `422`—never `2xx` silent corruption and never a `500` server crash!
3. **Pass 3 — The Generative Valid Sample & Response Contract Law (`lines 152-194`):** Generates `samplesPerEndpoint` (default `10`) deterministic SplitMix64 boundary-biased valid requests (`Codec.mixSeed(epSeed, Int32.toInt64(sampleIdx + 100))`), enforcing a **five-branch status & schema partition**:
   - `code >= 500` → **Failure** (unhandled crash on valid input).
   - `code == expectedSuccessCode` → **Must pass `Endpoint.verifyMetaResponse(em, res)`** (response `Content-Type` and response JSON `Codec` decode cleanly!).
   - `code == 400 or code == 422` → **Failure!** Think about why: the request was generated *by the endpoint's own input `Codec`*! If the handler rejects it with `400`/`422`, the handler has undocumented ad-hoc parsing diverging from its published OpenAPI `Codec`!
   - `code >= 200 and code < 400` (other than `expectedSuccessCode`) → **Failure** (undeclared success/redirect status drift, e.g., returning `200` when the contract declared `201 Created`).
   - Any `4xx` not in `declaredErrCodes` (`Endpoint.metaErrors(em)`) → **Failure** (undeclared error contract).

And `ContractFuzz` extends the exact same round-trip and negative-rejection laws beyond HTTP to every async boundary in Weft (`ContractFuzz.flix:243-362`):
- `assertCodecLawful(seed, count, codec)`: verifies `Codec.example(codec)` decodes, `count` generated samples round-trip `decode(encode(v)) == Ok(_)`, and all `Codec.invalidExamples(codec)` return `Err`.
- `assertJobRegistryContracts(seed, count, reg)` & `assertJobContractMeta`: verifies every background job's `JobContractMeta` example, `count` compact-JSON wire round-trips, and invalid payload rejections.
- `assertTopicContract(seed, count, topic)`: verifies every `PubSub.Topic[m]` message codec across compact-JSON wire serialization.

---

## 5. Mainstream Spec/Testing Comparison & Maintainer Landmines

Compare Weft's integrated verification loop against mainstream BDD, E2E, and schema-fuzzing stacks:

| Dimension | Cucumber / Gherkin + Playwright | RSpec Request Specs + `rswag` | Rust `axum-test` + `proptest` | Elixir `Phoenix.ConnTest` | **Weft (`BehaviorRunner` + `TestSession` + `ContractFuzz`)** |
|---|---|---|---|---|---|
| **Duplicate Spec Tax** | `.feature` files + regex step glue drift from code | Separate `rswag` Swagger blocks parallel to specs | Separate OpenAPI macros & doc comments | Clean ExUnit tests, no auto PM portal | **Zero extra files—normal `@Test` functions emit `/_behaviors`, `spec.md`, and `report.json`** |
| **Pure + Real DB Parity** | Single slow browser against real server | Real DB only | Separate trait-mock tests vs `sqlx` DB tests | Real DB (`SQL.Sandbox`) | **Single scenario runs `E2E_MODE=pure` (<1ms), `real`, or `both` via `bridgePureApp`!** |
| **Trace Secret Scrubbing** | Manual Playwright trace scrubbing | Manual `filter_parameters` | Manual | Manual | **Automatic 5-surface redaction (Query, `Location` + `#frag`, JSON AST, Form, Multipart)** |
| **CSRF & Cross-Origin Redirects** | Real browser engine (~400ms/test) | `follow_redirect!` lacks RFC 6265 domain/cross-origin guards | Manual header management | `Phoenix.ConnTest` recycles `conn` (careful to clear headers!) | **Zero-IO `TestSession[r]` with single-pass HTML CSRF lexer & cross-origin header stripping** |
| **Contract & Async Fuzzing** | External Schemathesis CLI over TCP | Manual negative examples | Per-struct `proptest!` macros | Manual `StreamData` properties | **1-line `assertContracts`, `assertJobRegistryContracts` & `assertTopicContract` in memory** |

> [!TIP]
> **Three Maintainer Invariants to Keep Intact in `Behavior*` & `TestSession`**
>
> 1. **Parallel File Naming (`Behavior.writeBehavior`, `Behavior.flix:748-762`):** Each `@Test` writes to its own `build/behaviors/${slugify("${area}-${title}")}.json` file rather than appending to a shared `behaviors.json` array. Never switch `writeBehavior` to a single shared JSON file—under parallel `flix test` execution, read-modify-write on a single file drops sibling test records!
>
> 2. **Dual Redaction at Write *and* Render (`BehaviorUi.flix:673-707`):** `Behavior.wrapRecordingWithState` redacts payloads before writing `build/behaviors/*.json`, *and* `BehaviorUi.renderStepPayloadToggle` runs `Behavior.redactPayload` a second time at HTML render time so even hand-crafted or legacy JSON files in `build/behaviors/` cannot expose sensitive fields in `/_behaviors`.
>
> 3. **HTML Entity Decoding Must Stay Single-Pass (`TestClient.decodeHtmlEntities`):** Never refactor `decodeHtmlEntities` into chained `String.replace` calls—chained replacements turn `"&amp;quot;"` into `"&quot;"` on pass 1 and `"\""` on pass 2, corrupting CSRF tokens and hidden form values containing literal entity text.

Next, Chapter 18 reveals the real-database half of Weft's verification speed: how `PgTestServer` and `DbTest` execute 150 real PostgreSQL E2E tests across 58 tables in 6.7 seconds (~2ms per test) with zero Docker daemon required.

---

[← Previous: Chapter 16](16-redis-resp2-sigv4-s3-httpclient-mailer-env.md) · [Table of Contents](README.md) · [Next: Chapter 18 →](18-sub-2ms-postgres-testing-pgtestserver-and-dbtest.md)
