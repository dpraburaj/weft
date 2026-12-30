[← Previous: Chapter 14](14-tablecodec-schema-diff-and-migrations.md) · [Table of Contents](README.md) · [Next: Chapter 16 →](16-redis-resp2-sigv4-s3-httpclient-mailer-env.md)

*Part IV · Relational Persistence, Schema Truth & Wire Drivers · Chapter 15*

# Transactional Outbox, Attempt-Fenced Workers, `JobContract` & Cluster `Scheduler`

> *Background job engines almost always fail in the gap between two truths: pushing a message to Redis a millisecond before the SQL transaction rolls back, or trusting a stalled worker that wakes up from a network freeze after another node already reclaimed its job.*

Almost every production web service eventually outgrows synchronous request-response execution: checkout routes need to send receipt emails and fire merchant webhooks, backoffice actions need to render PDFs or reconcile inventory, and operational tasks need to run on fixed intervals or UTC cron schedules.

In most web stacks, the moment you add background jobs, you are told to deploy a second stateful storage system (Redis + Sidekiq/BullMQ, or RabbitMQ/SQS + Celery) alongside your relational database. That architectural split immediately exposes your application to the **Dual-Write Fallacy**—unless you build and operate a separate SQL transactional outbox table and CDC/polling relay daemon yourself.

Weft eliminates the split altogether. Open the ten cooperating modules that form Weft's asynchronous execution engine:
- [`src/Weft/Job.flix`](../src/Weft/Job.flix) (`179` lines) & [`src/Weft/JobError.flix`](../src/Weft/JobError.flix) (`31` lines)
- [`src/Weft/JobContract.flix`](../src/Weft/JobContract.flix) (`238` lines) & [`src/Weft/JobQueue.flix`](../src/Weft/JobQueue.flix) (`96` lines)
- [`src/Weft/JobStore.flix`](../src/Weft/JobStore.flix) (`552` lines) & [`src/Weft/JobWorker.flix`](../src/Weft/JobWorker.flix) (`408` lines)
- [`src/Weft/WorkerHandle.flix`](../src/Weft/WorkerHandle.flix) (`197` lines)
- [`src/Weft/Schedule.flix`](../src/Weft/Schedule.flix) (`323` lines), [`src/Weft/ScheduleStore.flix`](../src/Weft/ScheduleStore.flix) (`165` lines), & [`src/Weft/Scheduler.flix`](../src/Weft/Scheduler.flix) (`183` lines)

Heavily inspired by Elixir's **Oban** and adapted to Flix's algebraic effect system and JDK 21 virtual threads, these ten modules deliver a zero-dual-write SQL transactional outbox, `Codec`-backed async job contracts, Kleppmann attempt-fenced worker pools, W3C `traceparent` async span continuity, interrupt-free graceful shutdown, and a cluster-safe Vixie/POSIX UTC cron scheduler.

Let's examine every distributed-systems invariant line by line.

---

## 1. Dissolving the Dual-Write Fallacy & Evolving `_weft_jobs`

### Why Pushing to an External Broker Inside an HTTP Handler Is Broken

Suppose your checkout handler inserts a row into `orders` in PostgreSQL and pushes `{ "orderId": 481 }` to Redis or SQS. Without distributed two-phase commit (`XA`), you only have two places to put the broker publish call—and both fail in production:

1. **Publish to Redis *before* SQL `COMMIT`:**
   - **Failure A (Phantom Job):** `LPUSH` succeeds, and 1 millisecond later `conn.commit()` fails (deferred foreign-key check, serialization conflict, TCP drop). Your worker now emails a receipt or captures funds for an order that **never existed in SQL**.
   - **Failure B (Commit-Visibility Race):** Idle Redis workers pop `{ "orderId": 481 }` in `0.2ms`—*before* PostgreSQL finishes `fsync`ing `COMMIT` (`1.5ms`). The worker queries `SELECT * FROM orders WHERE id = 481`, gets `None`, and crashes!
2. **Publish to Redis *after* SQL `COMMIT`:**
   `conn.commit()` succeeds (charging the customer and deducting inventory), and 0.5 milliseconds later your container receives `SIGKILL`, OOMs, or drops its Redis socket before `LPUSH` completes. **The job vanishes forever with zero trace.**

Look at `JobQueue.flix` (`lines 68-87`) to see how Weft dissolves all three failure modes with **three lines of effect composition**:

```flix
pub def runWithStore(f: Unit -> a \ ef): a \ (ef - JobQueue) + {JobStore, Clock} =
    run {
        f()
    } with handler JobQueue {
        def enqueue(spec, k) = {
            let now = Clock.now();
            let job = JobStore.insertJob(spec, now);
            k(job)
        }
    }

pub def runWithDb(f: Unit -> a \ ef): a \ (ef - JobQueue) + {Db, DbError, Clock} =
    run {
        runWithStore(f)
    } with JobStore.runWithDb
```

Notice what `JobQueue.runWithDb` does *not* take: it does not take a separate `ConnectionPool` handle! It discharges `JobQueue` directly into the **ambient `Weft.Db` algebraic effect**. When your route runs inside `Db.transactionHttp`:

```flix
Db.transactionHttp(() -> {
    let orderId = OrderStore.createOrder(cart, paymentRef);
    let _       = JobQueue.dispatchTyped(sendReceiptContract, { orderId = orderId });
    orderId
})
```

1. `Db.transactionHttp` has already checked out one physical JDBC `Connection` (`txDepth = 1`, Chapter 12).
2. `JobQueue.dispatchTyped` performs `JobQueue.enqueue(spec)`, which calls `JobStore.insertJob(spec, Clock.now())`.
3. `JobStore.runWithDb` opens a nested `Db.transaction` (`txDepth = 2` → **`SAVEPOINT _weft_sp_1` on that exact same JDBC `Connection`**) and executes `INSERT INTO _weft_jobs`.
4. When `Db.transactionHttp` commits at the closing brace, `orders` and `_weft_jobs` commit **in the exact same database transaction and WAL record**. No worker can ever observe the job before `orders` is visible, and any rollback of `Db.transactionHttp` automatically erases the `_weft_jobs` row!

### Anatomy of `Job`, `Spec`, and `_weft_jobs` (`1001` → `1003` → `1007` → `1009`)

In [`src/Weft/Job.flix`](../src/Weft/Job.flix) (`lines 12-53`), a persisted `Job` carries 13 fields (`id`, `queue`, `kind`, `payload: Json`, `status: Status`, `attempts: Int32`, `maxAttempts: Int32`, `runAtMs: Int64`, `lastError: Option[String]`, `uniqueKey: Option[String]`, `traceparent: Option[String]`, `createdAtMs: Int64`, `updatedAtMs: Int64`) over four `Job.Status` lifecycle states (`Pending`, `Running`, `Completed`, `Dead`). Producers build a `Job.Spec` (`Job.spec(kind, payload)` defaults to `queue = "default"`, `delayMs = 0i64`, `maxAttempts = 3`, clamping `withDelayMs` via `Int64.max(0i64, ms)` and `withMaxAttempts` via `Int32.max(1, n)`, `lines 131-152`).

Open `JobStore.migrationsFor(dialect)` ([`src/Weft/JobStore.flix`](../src/Weft/JobStore.flix), `lines 175-215`) to see how `_weft_jobs` evolved across four reserved framework migrations (`1001`+) across SQLite and PostgreSQL:

```flix
pub def migrationsFor(dialect: Dialect): List[Migration] = {
    let isPg = dialect == Dialect.Postgres;
    let idCol = if (isPg) "BIGSERIAL PRIMARY KEY" else "INTEGER PRIMARY KEY AUTOINCREMENT";
    let int64Col = if (isPg) "BIGINT" else "INTEGER";
    let addColClause = if (isPg) "ADD COLUMN IF NOT EXISTS unique_key TEXT" else "ADD COLUMN unique_key TEXT";
    let addTraceClause = if (isPg) "ADD COLUMN IF NOT EXISTS traceparent TEXT" else "ADD COLUMN traceparent TEXT";
    Migration.make(1001, "create_weft_jobs_table",
        "CREATE TABLE IF NOT EXISTS _weft_jobs (" +
        "id ${idCol}, queue TEXT NOT NULL, kind TEXT NOT NULL, payload TEXT NOT NULL, " +
        "status TEXT NOT NULL, attempts INTEGER NOT NULL DEFAULT 0, max_attempts INTEGER NOT NULL DEFAULT 3, " +
        "run_at_ms ${int64Col} NOT NULL, last_error TEXT, created_at_ms ${int64Col} NOT NULL, updated_at_ms ${int64Col} NOT NULL);" +
        "CREATE INDEX IF NOT EXISTS idx_weft_jobs_due ON _weft_jobs (queue, status, run_at_ms, id)"
    ) ::
    Migration.make(1003, "add_weft_jobs_unique_key",
        "ALTER TABLE _weft_jobs ${addColClause};" +
        "CREATE INDEX IF NOT EXISTS idx_weft_jobs_unique_key ON _weft_jobs (unique_key, status)"
    ) ::
    Migration.make(1007, "add_weft_jobs_unique_active_index",
        "CREATE UNIQUE INDEX IF NOT EXISTS idx_weft_jobs_unique_active ON _weft_jobs (unique_key) WHERE unique_key IS NOT NULL AND status IN ('pending', 'running')"
    ) ::
    Migration.make(1009, "add_weft_jobs_traceparent", "ALTER TABLE _weft_jobs ${addTraceClause}") ::
    Nil
}
```

Study the exact B-tree geometry of those two critical indexes:

1. **`idx_weft_jobs_due ON _weft_jobs (queue, status, run_at_ms, id)` (Migration `1001`):**
   Every worker poll executes `WHERE queue = ? AND status = 'pending' AND run_at_ms <= ? ORDER BY run_at_ms ASC, id ASC LIMIT 1`.
   - Equality predicates on `queue` and `status = 'pending'` narrow directly to the exact sub-tree of pending jobs for that queue (completely skipping millions of historical `'completed'` and `'dead'` rows!).
   - Within that `(queue, 'pending')` prefix, entries are already physically sorted by `(run_at_ms ASC, id ASC)`. Both PostgreSQL and SQLite read the **very first leaf entry** (`run_at_ms <= nowMs`) in *O*(log *N*) with **zero temporary sort buffer**!
2. **`idx_weft_jobs_unique_active` Partial Unique Index (Migration `1007`):**
   Why `WHERE unique_key IS NOT NULL AND status IN ('pending', 'running')` instead of a table-wide `UNIQUE (unique_key)`?
   Consider `uniqueKey = "sync:warehouse_7"`. While one sync is `'pending'` or `'running'`, five duplicate webhook triggers coalesce onto that active job. The instant that job finishes (`status = 'completed'`) or exhausts retries (`status = 'dead'`), it drops out of `idx_weft_jobs_unique_active`—so tomorrow's `"sync:warehouse_7"` can enqueue cleanly while preserving full audit history of yesterday's completed row! Both SQLite (`3.8.0+`) and PostgreSQL execute this partial unique index with identical SQL syntax.

---

## 2. Inside `JobStore.flix`: One Pure State Machine, Three Backends & `25P02`-Safe Races

### Dual-Mode Pure State Machine (`runPure` & `runInMemory`)

Before touching JDBC, look at `JobStore.flix:44-162`. The entire semantics of job insertion, active `uniqueKey` deduplication, FIFO `(runAtMs, id)` claiming, attempt-fenced transitions, and stale-lease reclamation are written once as pure functions over `type alias JobMapState = (Int64, Map[Int64, Job])`:

```flix
def stepInsertJob(spec: Spec, nowMs: Int64, state: JobMapState): (Job, JobMapState) = {
    let (nextId, jobs) = state;
    match findActiveByUniqueKey(Job.specUniqueKey(spec), Map.valuesOf(jobs)) {
        case Some(existing) => (existing, state)
        case None =>
            let job = buildNewJob(nextId, spec, nowMs);
            (job, (nextId + 1i64, Map.insert(nextId, job, jobs)))
    }
}

def stepClaimNext(queue: String, nowMs: Int64, state: JobMapState): (Option[Job], JobMapState) = {
    let (nextId, jobs) = state;
    match pickNextDue(queue, nowMs, Map.valuesOf(jobs)) {
        case None => (None, state)
        case Some(j) =>
            let claimed = transitionRunning(j, nowMs);
            (Some(claimed), (nextId, Map.insert(Job.id(claimed), claimed, jobs)))
    }
}

def stepUpdateJobIfAttempt(id: Int64, expectedAttempt: Int32, f: Job -> Job, state: JobMapState): (Bool, JobMapState) = {
    let (nextId, jobs) = state;
    match Map.get(id, jobs) {
        case Some(j) if Job.status(j) == Status.Running and Job.attempts(j) == expectedAttempt =>
            (true, (nextId, Map.insert(id, f(j), jobs)))
        case _ =>
            (false, state)
    }
}
```

- **`JobStore.runPure` (`lines 114-132`):** Allocates `Ref.fresh(rc, (1i64, Map.empty()))` inside lexical `region rc`, discharging `JobStore` with **zero `IO`** (`\ (ef - JobStore)`).
- **`JobStore.runInMemory` (`lines 145-162`):** Wraps those exact same `step*` functions inside `SyncCell.modify` / `SyncCell.read` for single-node concurrent servers that don't use a SQL database.
- Notice `buildNewJob` (`lines 440-455`) computes `runAtMs = saturatingAddInt64(nowMs, Job.specDelayMs(spec))` (`lines 435-438`) so passing a huge delay never wraps `Int64` into a negative epoch timestamp (which would run immediately in `1970`!).

### Verbatim `insertJob` in `JobStore.runWithDb`: Why Two Nested `Db.transaction` Calls Exist

Now open `JobStore.flix:245-291` and look closely at `insertJob` inside `runWithDbClaiming`:

```flix
def insertJob(spec, nowMs, k) = {
    let inserted = Db.transaction(() -> {
        let findActive = uKey ->
            Db.queryOneMap(
                "${selectCols()} WHERE unique_key = ? AND status IN ('pending', 'running') ORDER BY id ASC LIMIT 1",
                SqlValue.text(uKey) :: Nil,
                decodeJobRow
            );
        let existingOpt = Option.flatMap(findActive, Job.specUniqueKey(spec));
        match existingOpt {
            case Some(existing) => existing
            case None =>
                let runAt = saturatingAddInt64(nowMs, Job.specDelayMs(spec));
                let payloadStr = Json.toCompactString(Job.specPayload(spec));
                let insertAttempt = DbError.runToResult(() ->
                    Db.transaction(() ->
                        Db.insertAndGetId(
                            "INSERT INTO _weft_jobs (queue, kind, payload, status, attempts, max_attempts, run_at_ms, last_error, unique_key, traceparent, created_at_ms, updated_at_ms) " +
                            "VALUES (?, ?, ?, 'pending', 0, ?, ?, NULL, ?, ?, ?, ?)",
                            SqlValue.text(Job.specQueue(spec)) :: SqlValue.text(Job.specKind(spec)) ::
                            SqlValue.text(payloadStr) :: SqlValue.int(Job.specMaxAttempts(spec)) ::
                            SqlValue.int64(runAt) :: SqlValue.optionalText(Job.specUniqueKey(spec)) ::
                            SqlValue.optionalText(Job.specTraceparent(spec)) :: SqlValue.int64(nowMs) ::
                            SqlValue.int64(nowMs) :: Nil
                        )
                    )
                );
                match insertAttempt {
                    case Ok(id) =>
                        buildNewJob(id, spec, nowMs)
                    case Err((Kind.ConstraintViolation, msg)) =>
                        match Option.flatMap(findActive, Job.specUniqueKey(spec)) {
                            case Some(winner) => winner
                            case None         => DbError.raise(Kind.ConstraintViolation, msg)
                        }
                    case Err((kind, msg)) =>
                        DbError.raise(kind, msg)
                }
        }
    });
    k(inserted)
}
```

> [!WARNING]
> **Maintainer Landmine: Never Flatten the Inner `Db.transaction` Around `Db.insertAndGetId` (`lines 260-275`)!**
> Suppose Stripe delivers webhook `evt_991` twice in the same millisecond to Pod A and Pod B, and both handlers are inside `Db.transactionHttp` (which has already inserted an audit row on that connection).
> 1. Pod A and Pod B both run `findActive("webhook:evt_991")` under `READ COMMITTED` and both get `None`.
> 2. Both execute `INSERT INTO _weft_jobs`. Pod A wins; Pod B blocks until Pod A commits (or fails immediately if already committed) and receives PostgreSQL `SQLSTATE 23505` (`Kind.ConstraintViolation` on `idx_weft_jobs_unique_active`).
> 3. **What happens on PostgreSQL if `Db.insertAndGetId` is NOT wrapped in its own inner `Db.transaction`?** Even though `DbError.runToResult` catches `ConstraintViolation` in Flix, PostgreSQL has already transitioned the underlying JDBC connection into **`SQLSTATE 25P02` (`current transaction is aborted, commands ignored until end of transaction block`)**! Both the fallback `findActive` query on line `281` *and* the caller's outer `Db.transactionHttp` instantly explode!
> 4. With the inner `Db.transaction`, Chapter 12's savepoint virtualizer wraps `Db.insertAndGetId` in `SAVEPOINT _weft_sp_N`, rolls back *only* to `_weft_sp_N` upon `23505`, keeps the outer PostgreSQL transaction 100% healthy, re-runs `findActive`, and hands Pod A's winning `Job` back to Pod B!

---

## 3. Lock-Skipping Claims & Kleppmann Attempt Fencing Against Zombie Workers

### PostgreSQL `FOR UPDATE SKIP LOCKED` vs. SQLite 16-Try CAS (`claimNext`)

Look at `claimNext` inside `JobStore.flix:293-339` when `N` worker virtual threads across `M` pods poll `cfg#queue` simultaneously:

```flix
def claimNext(queue, nowMs, k) =
    if (useSkipLocked) {
        // Single-roundtrip contention-free PostgreSQL claim using FOR UPDATE SKIP LOCKED
        let claimedOpt = Db.writeQueryOneMap(
            "UPDATE _weft_jobs " +
            "SET status = 'running', attempts = attempts + 1, updated_at_ms = ? " +
            "WHERE id = (" +
            "SELECT id FROM _weft_jobs " +
            "WHERE queue = ? AND status = 'pending' AND run_at_ms <= ? " +
            "ORDER BY run_at_ms ASC, id ASC LIMIT 1 FOR UPDATE SKIP LOCKED" +
            ") RETURNING ${jobColumns()}",
            SqlValue.int64(nowMs) :: SqlValue.text(queue) :: SqlValue.int64(nowMs) :: Nil,
            decodeJobRow
        );
        k(claimedOpt)
    } else {
        // Driver-agnostic atomic compare-and-swap claim loop (SQLite & generic SQL)
        def tryClaim(attemptsLeft: Int32): Option[Job] \ {Db, DbError} =
            if (attemptsLeft <= 0)
                None
            else {
                let stepRes = Db.transaction(() ->
                    match Db.queryOneMap(
                        "${selectCols()} WHERE queue = ? AND status = 'pending' AND run_at_ms <= ? " +
                        "ORDER BY run_at_ms ASC, id ASC LIMIT 1",
                        SqlValue.text(queue) :: SqlValue.int64(nowMs) :: Nil,
                        decodeJobRow
                    ) {
                        case None => None
                        case Some(j) =>
                            let nextJob = transitionRunning(j, nowMs);
                            let affected = Db.execute(
                                "UPDATE _weft_jobs SET status = 'running', attempts = attempts + 1, updated_at_ms = ? " +
                                "WHERE id = ? AND status = 'pending'",
                                SqlValue.int64(nowMs) :: SqlValue.int64(Job.id(nextJob)) :: Nil
                            );
                            if (affected == 1) Some(Ok(nextJob)) else Some(Err(()))
                    }
                );
                match stepRes {
                    case None          => None
                    case Some(Ok(job)) => Some(job)
                    case Some(Err(())) => tryClaim(attemptsLeft - 1)
                }
            };
        k(tryClaim(16))
    }
```

Compare both paths:
- **PostgreSQL (`useSkipLocked == true`):** Executes a single-roundtrip `UPDATE ... WHERE id = (SELECT id ... LIMIT 1 FOR UPDATE SKIP LOCKED) RETURNING ...` via `Db.writeQueryOneMap`. If 32 workers poll simultaneously when 32 jobs are due, PostgreSQL's row-level lock manager skips already-locked rows in RAM and hands each of the 32 workers a distinct job in one roundtrip with zero lock waits and zero retries! (And notice `Db.writeQueryOneMap`—never `Db.queryOneMap`—so write-returning queries always route to writable connections!)
- **SQLite (`useSkipLocked == false`):** SQLite has no row-level `SKIP LOCKED`. Wrapping `SELECT` + `UPDATE ... WHERE id = ? AND status = 'pending'` inside `Db.transaction` serializes cleanly on SQLite's writer lock (Chapter 12), and the bounded 16-try CAS loop (`tryClaim(16)`) also makes the generic branch safe against `READ COMMITTED` races on any ANSI SQL driver lacking `SKIP LOCKED`.

### Monotonic Attempt Fencing (`AND attempts = ?`) & Stale-Lease Reclamation

What happens when a worker container crashes with `SIGKILL` (or hangs for 8 minutes on a dead upstream TCP socket) *after* `claimNext` flipped `status = 'running'`?

First, look at `JobStore.reclaimStale` (`JobStore.flix:392-407`), called via `JobWorker.reclaimStale(leaseTimeoutMs)` (`JobWorker.flix:364-368`, where `staleBefore = now - Int64.max(0i64, leaseTimeoutMs)`):

```flix
def reclaimStale(staleBeforeMs, nowMs, k) = {
    let reclaimed = Db.transaction(() -> {
        let retryCount = Db.execute(
            "UPDATE _weft_jobs SET status = 'pending', run_at_ms = ?, last_error = 'Reclaimed stale running job', updated_at_ms = ? " +
            "WHERE status = 'running' AND updated_at_ms <= ? AND attempts < max_attempts",
            SqlValue.int64(nowMs) :: SqlValue.int64(nowMs) :: SqlValue.int64(staleBeforeMs) :: Nil
        );
        let deadCount = Db.execute(
            "UPDATE _weft_jobs SET status = 'dead', last_error = 'Reclaimed stale running job after max attempts', updated_at_ms = ? " +
            "WHERE status = 'running' AND updated_at_ms <= ? AND attempts >= max_attempts",
            SqlValue.int64(nowMs) :: SqlValue.int64(staleBeforeMs) :: Nil
        );
        retryCount + deadCount
    });
    k(reclaimed)
}
```

In production, you schedule `JobWorker.reclaimStale(leaseTimeoutMs)` on a periodic `Scheduler` interval (for example, reaping every `60_000i64` ms with a `300_000i64` ms 5-minute `leaseTimeoutMs`—always setting `leaseTimeoutMs` strictly larger than your longest outbound HTTP/DB timeout!). Notice how `reclaimStale` splits exhausted vs. retryable jobs atomically inside one `Db.transaction`: a poison-pill job that crashes the JVM with a native segfault or OOM on every attempt increments `attempts` during `claimNext`, so after `max_attempts` crashes `attempts >= max_attempts` transitions it directly to `'dead'` instead of crash-looping your worker fleet forever!

Now trace Martin Kleppmann's classic **fencing-token problem** when Worker 1 wasn't dead—just stalled on a GC pause or frozen socket past `leaseTimeoutMs`:

```mermaid
sequenceDiagram
    participant W1 as "Worker 1 (Stalls 6m)"
    participant DB as "_weft_jobs (id = 500)"
    participant W2 as "Reaper + Worker 2"

    W1->>DB: "claimNext -> status='running', attempts=1"
    Note over W1: "Downstream TCP socket freezes past 5m leaseTimeoutMs..."
    W2->>DB: "reclaimStale(now - 5m) -> status='pending', attempts=1"
    W2->>DB: "Worker 2 claimNext -> status='running', attempts=2!"
    W1->>DB: "W1 unfreezes! Calls markCompletedAttempt(500, expectedAttempt=1)"
    Note over DB: "UPDATE ... WHERE id=500 AND status='running' AND attempts=1 -> 0 ROWS!"
    Note over W1: "updated == false -> logs stale-lease warning; W2 is untouched!"
    W2->>DB: "W2 finishes -> markCompletedAttempt(500, expectedAttempt=2) -> 1 ROW!"
```

Look at the three attempt-fenced finalizers in `JobStore.flix:365-390`:

```flix
def markCompletedAttempt(id, expectedAttempt, nowMs, k) = {
    let affected = Db.execute(
        "UPDATE _weft_jobs SET status = 'completed', last_error = NULL, updated_at_ms = ? " +
        "WHERE id = ? AND status = 'running' AND attempts = ?",
        SqlValue.int64(nowMs) :: SqlValue.int64(id) :: SqlValue.int(expectedAttempt) :: Nil
    );
    k(affected > 0)
}
```

(`markRetryAttempt` and `markDeadAttempt` enforce the exact same `WHERE id = ? AND status = 'running' AND attempts = ?` guard.) Because `claimNext` monotonically increments `attempts` (`1 → 2 → 3`) and `reclaimStale` never decrements `attempts`, **`(id, attempts)` is a strict monotonic fencing token**: any late write from zombie Worker 1 (`expectedAttempt = 1`) sees `attempts == 2`, updates `0` rows (`affected > 0 == false`), and logs `"completed after lease was reclaimed; ignoring stale update"` (`JobWorker.flix:307`) instead of clobbering Worker 2!

---

## 4. `JobContract[p]`, Fault-Isolated `JobWorker` & W3C Trace Stitching

### Type-Erased Closure Bundles in `JobContract.flix`

How do you store a heterogeneous list of typed job contracts (`JobContract[ReceiptPayload]`, `JobContract[WebhookPayload]`, `JobContract[ResizeImagePayload]`) inside a single `JobWorker.Registry[ef]` when Flix has no existential types (`exists p. JobContract[p]`) and no dynamic JVM reflection?

Open [`src/Weft/JobContract.flix`](../src/Weft/JobContract.flix) (`lines 24-114`). At construction time, `JobContract.make(kind, payloadCodec)` pre-bakes every operation requiring knowledge of type parameter `p` into closures stored on `JobContractMeta`:

```flix
pub enum JobContractMeta {
    case JobContractMeta({
        kind = String, queue = String, summary = String, maxAttempts = Int32, delayMs = Int64,
        payloadSchema = SchemaMeta, examplePayload = Json, samplePayload = Int64 -> Json,
        invalidPayloads = List[(String, Json)], verifyPayload = Json -> Result[String, Unit],
        decodeFormToJson = Map[String, String] -> Result[ValidationErrors, Json],
        payloadToFormMap = Json -> Result[String, Map[String, String]],
        renderForm = (Map[String, String], ValidationErrors, String) -> View
    })
}
```

Look at what that single closure record unlocks across the framework:
1. **Producer type safety:** `JobQueue.dispatchTyped(contract, payload)` encodes `payload: p` via `Codec.encode` and inherits `kind`, `defaultQueue`, `maxAttempts`, and `delayMs` from `contract`.
2. **Worker type safety & completeness checks (`JobWorker.flix:93-171`):** `JobWorker.implement(contract, h, reg)` decodes `Job.payload(job)` via `JobContract.decodeJob(contract, job)` (converting schema errors into `JobError.fail`), widens `Registry[ef]` to `Registry[ef1 + ef2 + JobError]` via `checked_ecast`, and appends `JobContract.meta(contract)` (replacing any prior entry for `k`). At startup (`JobWorker.verifyCoverage(expectedMetas, reg)`) or in `flix test` (`JobWorker.assertCoverage(expectedMetas, reg)`), Weft verifies that every contract in your codebase has a mounted worker handler!
3. **Generative contract fuzzing:** `ContractFuzz.assertJobRegistryContracts(seed, count, reg)` iterates `JobWorker.contracts(reg)`, calling `metaSamplePayload(seed, m)` and `metaInvalidPayloads(m)` against `metaVerifyPayload(j, m)`.
4. **Zero-boilerplate Admin UI:** `Weft.Admin.Ops` pre-populates defaults from `metaExamplePayload` via `metaPayloadToFormMap`, calls `metaRenderForm(vals, errs, csrfTok, m)` (which renders WCAG-accessible `FormView` inputs prefixed `"job-${kind}-"`, `JobContract.flix:83-91`), and decodes submissions via `metaDecodeFormToJson` so operators can enqueue validated jobs directly through HTML forms (plus one-click `"Clone & Re-enqueue"` actions on existing jobs via `metaVerifyPayload` and `metaToSpecFromJson`)!

### Inside `JobWorker.flix`: `execHandler`, `OutOfMemoryError` & Saturating Backoff

Open [`src/Weft/JobWorker.flix`](../src/Weft/JobWorker.flix) (`lines 261-406`) and trace what happens after `claimNext` returns `Some(job)`:

1. **Missing Handler Fast-Dead-Letter (`markMissingHandlerDead`, `lines 261-268`):** If `lookup(kind, reg)` returns `None`, `JobWorker` calls `JobStore.markDeadAttempt` immediately rather than wasting `maxAttempts` retries on an unknown job `kind`.
2. **Three-Layer Fault Boundary with `OutOfMemoryError` Pass-Through (`execHandler`, `lines 270-290`):**
   ```flix
   def execHandler(handlerFn: JobHandler[ef], job: Job): Result[String, Unit] \ (ef - JobError - Abort) =
       run {
           try {
               Ok(handlerFn(job))
           } catch {
               case oom: OutOfMemoryError =>
                   unsafe IO { throw oom }
               case ex: Throwable =>
                   let msg = unsafe IO { "Unhandled ${Server.formatThrowable(ex)}" };
                   Err(msg)
           }
       } with handler JobError {
           def fail(reason, _k) = Err(reason)
       } with handler Abort {
           def abort(reason, _k) = Err("Aborted: ${RichString.toString(reason)}")
       }
   ```
   Every domain `JobError.fail(reason)` (`JobError.flix:1-31`), algebraic `Abort.abort(...)`, and unexpected Java interop `Throwable` (`NullPointerException`, `DateTimeException`, assertion error) is caught and formatted into `Err(reason)` so `finalizeJobAttempt` cleanly reschedules or dead-letters the job instead of killing the worker virtual thread and leaving the row stranded in `'running'`. **Crucially, `OutOfMemoryError` is caught first and immediately rethrown**—an OOMed JVM heap cannot be trusted to limp along corrupting state.
3. **Saturating Exponential Backoff (`computeBackoff`, `lines 393-401`):**
   ```flix
   pub def computeBackoff(baseMs: Int64, attempt: Int32): Int64 = {
       let safeBase = Int64.max(0i64, baseMs);
       let exp = Int32.min(10, Int32.max(0, attempt - 1));
       def loop(n: Int32, acc: Int64): Int64 =
           if (n <= 0) acc
           else if (acc > Int64.maxValue() / 2i64) Int64.maxValue()
           else loop(n - 1, acc * 2i64);
       loop(exp, safeBase)
   }
   ```
   With default `retryBackoffMs = 1000i64` (`1s`), attempt 1 retries after `1s` (`exp = 0`), attempt 2 after `2s`, attempt 3 after `4s`, capping multiplier growth at `2^10 = 1024×` (`~17m`) while guarding `acc > Int64.maxValue() / 2i64` and `saturatingAddInt64(doneAt, backoff)` (`lines 403-406`) so custom `baseMs` values can never overflow `Int64`.
4. **End-to-End W3C `traceparent` Continuity (`runNextTraced`, `lines 208-259`):**
   When an HTTP handler runs under `JobQueue.withTracing` (`JobQueue.flix:93-94`), `Tracing.traceJobQueue` stamps the active W3C `traceparent` (`00-<traceId>-<spanId>-<flags>`) into `_weft_jobs.traceparent`. When `JobWorker.runNextTraced` claims that job minutes or hours later on another pod, lines `222-255` parse `Job.traceparent(job)`, create `Tracing.newChild(p)` (falling back to `Tracing.newRoot()` for un-traced jobs), execute `Tracing.withContext(childCtx, () -> execHandler(handlerFn, job))`, and emit a `"consumer"` span `"job.process ${kind}"` carrying `messaging.system = "weft.jobs"`, `messaging.destination`, `job.id`, `job.kind`, `job.attempt`, and `job.max_attempts`. Pairing `JobWorker.withMiddleware` (`lines 115-121`) with `Db.withTracing` and `HttpClient.withTracing` links every SQL query and outbound HTTP call inside the worker straight into the originating HTTP trace tree!

---

## 5. `WorkerHandle.flix`: `0ms` Burst Draining & Two-Phase Interrupt-Free Shutdown

Open [`src/Weft/WorkerHandle.flix`](../src/Weft/WorkerHandle.flix) (`lines 20-195`). `WorkerHandle` manages virtual-thread loops for both `JobWorker.startBackground` (`count = cfgConcurrency(cfg)`) and `Scheduler.startBackground` (`count = 1`). Read `runLoop` (`lines 60-110`) verbatim (before examining `stopGracefully` at `lines 139-172`):

```flix
def runLoop(
    running: AtomicBoolean, stopSignal: CountDownLatch, pollMs: Int64, errorBackoffMs: Int64,
    loggerName: String, label: String, consecutiveErrors: Int32, step: Unit -> Bool \ IO
): Unit \ IO = {
    if (running.get()) {
        let outcome = try {
            Ok(step())
        } catch {
            case oom: OutOfMemoryError =>
                let msg = Server.formatThrowable(checked_cast(oom));
                JulLogger.getLogger(loggerName).severe("${label} fatal OOM: ${msg}");
                throw oom
            case ex: Exception =>
                let msg = Server.formatThrowable(checked_cast(ex));
                JulLogger.getLogger(loggerName).warning("${label} loop error: ${msg}");
                Err(())
            case ex: Throwable =>
                let msg = Server.formatThrowable(ex);
                JulLogger.getLogger(loggerName).severe("${label} loop throwable (continuing with backoff): ${msg}");
                Err(())
        };
        let (didWork, nextErrors) = match outcome {
            case Ok(w)   => (w, 0)
            case Err(()) => (false, Int32.min(10, consecutiveErrors + 1))
        };
        if (not didWork and running.get()) {
            let waitMs = if (nextErrors > 0 and errorBackoffMs > 0i64) {
                let maxBase = Int64.max(pollMs, errorBackoffMs);
                let maxErrBackoff = if (maxBase > 3600000i64) maxBase else Int64.max(maxBase * 16i64, 5000i64);
                backoffMs(errorBackoffMs, maxErrBackoff, nextErrors)
            } else {
                pollMs
            };
            try {
                let _ = stopSignal.await(waitMs, TimeUnit.MILLISECONDS);
                ()
            } catch {
                case _: InterruptedException => ()
            }
        } else ();
        runLoop(running, stopSignal, pollMs, errorBackoffMs, loggerName, label, nextErrors, step)
    } else {
        ()
    }
}
```

Three operational mechanics in `WorkerHandle` prevent production incidents:

1. **`0ms` Work-Conserving Burst Drain (`if (not didWork and running.get())`):** When `JobWorker.runNext` claims and processes a job, `step()` returns `true` (`didWork = true`). `runLoop` **does not sleep at all**—it Tail-Call-Recurse loops immediately to `claimNext` again, draining a 1,000-job spike at full database speed and only parking on `stopSignal.await(pollMs, ...)` once the queue is completely empty (`didWork == false`). (Conversely, `Scheduler.startBackground` passes `() -> { let _ = runTick(); false }` at `Scheduler.flix:169-172` so the scheduler always sleeps `pollIntervalMs` between ticks!)
2. **DB-Outage Log-Storm Shield (`consecutiveErrors`):** What if PostgreSQL restarts and `JobStore.claimNext` itself throws `DbError` (`step()` throws an unhandled exception)? Without `nextErrors` backoff, 16 worker threads with `pollMs = 200ms` would hammer the dead database and emit 80 stack traces per second! `runLoop` increments `consecutiveErrors` (up to `10`) and backs off exponentially up to `max(maxBase * 16, 5000ms)`, resetting `nextErrors = 0` on the first healthy poll.
3. **Why Idle Sleep Uses `CountDownLatch.await` Instead of `Thread.sleep` (`stopGracefully`, `lines 139-172`):**
   If idle workers slept via `Thread.sleep(pollMs)`, the only way to wake them up in `<1ms` on `SIGTERM` would be calling `Thread.interrupt()` on every worker thread. **Calling `Thread.interrupt()` on a busy worker thread that is halfway through a Stripe charge HTTP request or JDBC `COMMIT` aborts its socket with `InterruptedIOException` mid-flight!**
   Instead, `stopGracefully(graceMs, h)` runs two clean phases:
   - **Phase 1 (Cooperative Drain, `lines 141-156`):** Sets `running.set(false)` and fires `stopSignal.countDown()`. Every idle worker blocked in `stopSignal.await` wakes up in microseconds and exits `runLoop`, while **busy workers are never interrupted** and share up to `deadline = System.currentTimeMillis() + safeGrace` (`5000i64` ms in `WorkerHandle.stop`) to finish their active job and write `markCompletedAttempt`!
   - **Phase 2 (Straggler Cutout, `lines 157-171`):** Only threads still `isAlive()` after `graceMs` receive `t.interrupt()` + a final `1000i64` ms `t.join`, returning `false` so shutdown telemetry knows a straggler had to be force-interrupted.

---

## 6. Vixie/POSIX UTC Cron & Multi-Node CAS `Scheduler`

### Inside `Schedule.flix`: The 5-Field UTC Cron Parser & The Vixie DOM/DOW Rule

Open [`src/Weft/Schedule.flix`](../src/Weft/Schedule.flix) (`lines 12-321`). `Schedule` has two cases: fixed-interval `EveryMs(Int64)` and pre-expanded `Cron({ expr, minutes, hours, daysOfMonth, months, daysOfWeek, domRestricted, dowRestricted })`, where each calendar field is pre-compiled at startup into a `Set[Int32]` so `Schedule.isDue` runs in *O*(1) set lookups per tick with zero string parsing in the loop!

Look at `Schedule.cron(expr)` (`lines 155-185`) and `matchesCronUtc` (`lines 216-239`):

```flix
pub def cron(expr: String): Result[String, Schedule] = {
    let parts = String.words(String.trim(expr));
    match parts {
        case minStr :: hrStr :: domStr :: monStr :: dowStr :: Nil =>
            forM (
                mins <- parseField("minute", 0, 59, minStr);
                hrs  <- parseField("hour", 0, 23, hrStr);
                doms <- parseField("day-of-month", 1, 31, domStr);
                mons <- parseField("month", 1, 12, monStr);
                rawDows <- parseField("day-of-week", 0, 7, dowStr)
            ) yield {
                // Normalize cron Sunday=7 -> 0
                let dows = Set.map(d -> if (d == 7) 0 else d, rawDows);
                // Vixie/POSIX cron: a DOM/DOW field is unrestricted when it starts with '*'
                let domRestr = not String.startsWith({prefix = "*"}, domStr);
                let dowRestr = not String.startsWith({prefix = "*"}, dowStr);
                Schedule.Cron({
                    expr = String.intercalate(" ", parts), minutes = mins, hours = hrs,
                    daysOfMonth = doms, months = mons, daysOfWeek = dows,
                    domRestricted = domRestr, dowRestricted = dowRestr
                })
            }
        case _ =>
            Err("Cron expression must have exactly 5 whitespace-separated fields: '${expr}'")
    }
}
```

Four cron details in `Schedule.flix` separate a spec-compliant cron engine from buggy clones:

1. **Dual Sunday Representation (`0` and `7`):** Cron allows Sunday as either `0` or `7` (including ranges like `5-7` for Fri–Sun!). `parseField("day-of-week", 0, 7, dowStr)` accepts `[0..7]`, `Set.map(d -> if (d == 7) 0 else d, rawDows)` normalizes `7 → 0`, and `utcParts` (`lines 244-250`) maps `java.time` ISO `DayOfWeek` (`1=Mon .. 7=Sun`) via `Int32.modulo(javaDow, 7)` (`0=Sun, 1=Mon .. 6=Sat`).
2. **True POSIX / Paul Vixie DOM-vs-DOW Semantics (`matchesCronUtc`, `lines 230-234`):**
   ```flix
   let domMatch = Set.memberOf(dom, c#daysOfMonth);
   let dowMatch = Set.memberOf(dow, c#daysOfWeek);
   let dayMatch =
       if (c#domRestricted and c#dowRestricted) domMatch or dowMatch
       else domMatch and dowMatch;
   ```
   Many naive cron parsers unconditionally compute `domMatch and dowMatch`—Wait: if `"0 9 * * 1"` expands `*` in `daysOfMonth` to `{1..31}` and `1` in `daysOfWeek` to `{1}`, `domMatch and dowMatch` works when one field is `*`, **but violates POSIX when BOTH fields are specified**! Per IEEE Std 1003.1 (POSIX `crontab`) and Vixie cron, when *neither* `day-of-month` nor `day-of-week` starts with `*` (e.g., `"0 9 1,15 * 1"`), the schedule fires on **the 1st and 15th of the month OR every Monday** (`domMatch or dowMatch`); when either starts with `*` (including `*/2`), they combine with **`and`**!
3. **Comma Lists, Stepped Ranges & Overflow-Safe Stepping (`lines 257-321`):** `parseField` splits on `","`, `parseItem` splits on `"/"` (`step > 0`), `parseRange` handles `"*"`, single `v` (supporting `v/step` → `steppedRange(v, maxVal, step)`, e.g. `5/15` → `{5, 20, 35, 50}`), and `lo-hi` (`lo <= hi`), and `steppedRange` (`line 317`) checks `if (step > hi - cur)` before `cur + step` so huge step values can never overflow `Int32`.
4. **UTC Minute-Bucket Deduplication (`isDue`, `lines 197-214`):** If `Scheduler` polls every `1,000ms`, a cron task due at `09:00` UTC is polled 60 times during `09:00:00`–`09:00:59`. `Schedule.isDue` (`lines 204-213` on `Schedule.Cron`) compares `(lastMs / 60000i64) >= (nowMs / 60000i64)` so each cron task fires **at most once per UTC minute bucket**.

### Cluster-Safe Optimistic SQL CAS (`ScheduleStore.claimRun` & `Scheduler.tick`)

Open [`src/Weft/ScheduleStore.flix`](../src/Weft/ScheduleStore.flix) (`lines 97-163`) and [`src/Weft/Scheduler.flix`](../src/Weft/Scheduler.flix) (`lines 58-155`). Migration `1005` creates `_weft_schedules (task_name TEXT PRIMARY KEY, last_run_at_ms BIGINT NOT NULL)`.

When 6 replicas in a cluster all call `Scheduler.tick(s)` during minute `09:00` UTC:
1. Each replica reads `let lastRun = ScheduleStore.getLastRun(tName)` and checks `Schedule.isDue(sched, lastRun, nowMs)`.
2. Before running `taskAction`, `Scheduler.tick` (`Scheduler.flix:129`) must win **`ScheduleStore.claimRun(tName, lastRun, nowMs)`** (`ScheduleStore.flix:137-155`):
   ```flix
   def claimRun(name, expectedOpt, ranAtMs, k) = {
       let claimed = match expectedOpt {
           case None =>
               let affected = Db.execute(
                   "INSERT INTO _weft_schedules (task_name, last_run_at_ms) VALUES (?, ?) " +
                   "ON CONFLICT(task_name) DO NOTHING",
                   SqlValue.text(name) :: SqlValue.int64(ranAtMs) :: Nil
               );
               affected > 0
           case Some(prevMs) =>
               let affected = Db.execute(
                   "UPDATE _weft_schedules SET last_run_at_ms = ? " +
                   "WHERE task_name = ? AND last_run_at_ms = ?",
                   SqlValue.int64(ranAtMs) :: SqlValue.text(name) :: SqlValue.int64(prevMs) :: Nil
               );
               affected > 0
       };
       k(claimed)
   }
   ```
   - On the **very first execution** (`None`), 6 pods race `INSERT ... ON CONFLICT(task_name) DO NOTHING`: **1 pod** gets `affected == 1` (`true`), and the other 5 get `affected == 0` (`false`) without raising any constraint error!
   - On **every subsequent execution** (`Some(prevMs)`), 6 pods race `UPDATE ... WHERE task_name = ? AND last_run_at_ms = prevMs`: **1 pod** atomically advances `last_run_at_ms` (`affected == 1`), and the other 5 see `affected == 0` and skip!
3. **Overlap Protection Across Long Runs (`Scheduler.taskWithoutOverlapping`, `Scheduler.flix:58-72`):**
   `claimRun` prevents two pods from firing the *same* scheduled tick twice. What if `"rebuild-search-index"` runs every 1 minute (`Schedule.everyMinute()`), and tick #1 takes 95 seconds—overrunning into tick #2?
   - `Scheduler.taskWithoutOverlapping(name, sched, lockTtlMs, action, s)` wraps `action` inside `Cache.withLockOwnerAbort("_weft_sched_lock:${name}", "sched:${name}:${Random.tokenBase64Url(12)}", lockTtlMs, () -> action())`—using a fresh 12-byte CSPRNG owner token per tick and releasing the distributed `Cache` lock cleanly on normal return, algebraic `Abort`, or JVM `Throwable`!
   - Alternatively, `Scheduler.dispatchUniqueJob(name, sched, kind, payload, s)` (`lines 94-104`) enqueues a transactional outbox job with `uniqueKey = "sched:${name}"`, letting `idx_weft_jobs_unique_active` coalesce overlapping schedule triggers automatically!

---

## 7. Mainstream Queue Comparison & Maintainer Landmines

### Mainstream Comparison: Asynchronous Job Queues & Cron Schedulers

| Dimension | Sidekiq / BullMQ (Redis) | Celery + RabbitMQ / SQS (Python) | Spring `@Async` / Quartz (JVM) | Oban (Elixir + PostgreSQL) | **Weft (`JobQueue` + `JobWorker` + `Scheduler`)** |
|---|---|---|---|---|---|
| **Transactional Atomicity With Domain SQL** | **None** (dual-write phantom jobs, visibility races, or post-commit loss) | **None** (`on_commit` hooks still lose jobs if pod dies right after SQL commit) | `@Async` loses RAM tasks on crash; Quartz needs 11 heavy JDBC lock tables | Gold-standard single-TX Postgres `INSERT` | **Zero-config single-TX outbox over ambient `Db` savepoints across SQLite & Postgres** |
| **Active-Only Idempotent Deduplication** | Paid Sidekiq Enterprise `unique_for` / custom BullMQ `jobId` | Manual Redis lock boilerplate | Manual custom DB table | Paid Oban Pro / `unique` options | **Built-in partial unique index `idx_weft_jobs_unique_active` + savepoint race recovery** |
| **Zombie / Split-Brain Worker Defense** | OSS Sidekiq loses crashed jobs; Redis `LMOVE` lacks DB attempt fencing | Visibility timeout re-delivers; **stalled Worker 1 & Worker 2 clobber state!** | Quartz pessimistic row locks | Postgres state + lifeline plugin | **Monotonic `(id, attempts)` fencing token on every `mark*Attempt` write** |
| **Typed Contracts, Fuzzing & Admin Forms** | Untyped JSON arrays | Untyped `args`/`kwargs` dicts | Untyped `JobDataMap` | Elixir maps + `NimbleOptions` | **`Codec[p]`-backed `JobContract[p]` → `assertCoverage` + `ContractFuzz` + `Weft.Admin.Ops` HTML forms** |
| **End-to-End W3C Trace Continuity** | Third-party middleware | `opentelemetry-instrumentation-celery` | `-javaagent` bytecode agent | `Telemetry` hooks | **Built-in `_weft_jobs.traceparent` + `JobQueue.withTracing` → `JobWorker.runNextTraced`** |
| **Zero-Sleep Deterministic Testing** | `Sidekiq::Testing.inline!` (bypasses SQL, retries & unique indexes!) | `task_always_eager` (bypasses broker & backoff!) | `Awaitility` wall-clock sleeps | `Oban.Testing.drain_jobs` (excellent!) | **`JobStore.runPure` or `DbTest.drainJobsRecording` tests real SQL retries, unique keys & mailers in `<5ms`!** |

### Maintainer Landmines Checklist

1. **Keep `claimNext` on `Db.writeQueryOneMap`, Never `Db.queryOneMap` (`JobStore.flix:296`):** Remember Chapter 12: outside an explicit `Db.transaction`, read helpers (`Db.query*`) route non-`RETURNING` or reader-eligible queries differently from `Db.writeQuery*`, and `UPDATE ... RETURNING` mutates rows. Always route mutating `RETURNING` statements through `Db.writeQueryOneMap` / `Db.writeQueryRows`.
2. **Never delete the inner `Db.transaction` inside `JobStore.insertJob` (`JobStore.flix:260`):** Removing that nested savepoint causes any concurrent `dispatchUnique` collision on PostgreSQL to poison the caller's outer HTTP transaction with `SQLSTATE 25P02`.
3. **Never replace `markCompletedAttempt` / `markRetryAttempt` / `markDeadAttempt` with unfenced `markCompleted` / `markRetry` / `markDead` in `JobWorker.flix` (`lines 303-323`):** Unfenced `WHERE id = ?` updates allow a stalled worker waking up after `reclaimStale` to overwrite a live second attempt.
4. **Always size `reclaimStale(leaseTimeoutMs)` strictly larger than maximum handler execution time:** If a report-generation job legitimately takes 90 seconds and you run `JobWorker.reclaimStale(30000i64)` (30s), the reaper will reclaim healthy running jobs mid-flight and trigger duplicate execution.
5. **Preserve `OutOfMemoryError` rethrows in `JobWorker.execHandler`, `WorkerHandle.runLoop`, and `Scheduler.tick`:** Catching `Throwable` is necessary so Java interop exceptions don't wedge background virtual threads, *provided* `case oom: OutOfMemoryError` comes first and rethrows immediately.

Next, Chapter 16 completes Part IV by dissecting Weft's remaining zero-dependency wire and infrastructure drivers: the 5-bound DoS-hardened Redis RESP2 protocol and TLS pool, Lua distributed adapters, pure-effect AWS SigV4 `S3Storage`, structured `HttpClient` fan-out cancellation, CRLF-hardened `Email`/`Mailer`, and accumulating `Env` startup config.

---

[← Previous: Chapter 14](14-tablecodec-schema-diff-and-migrations.md) · [Table of Contents](README.md) · [Next: Chapter 16 →](16-redis-resp2-sigv4-s3-httpclient-mailer-env.md)
