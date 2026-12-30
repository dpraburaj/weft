[← Previous: Chapter 11](11-jwt-oauth2-safefs-and-ratelimiter.md) · [Table of Contents](README.md) · [Next: Chapter 13 →](13-inside-weft-sql-ast-and-pagination.md)

*Part IV · Relational Persistence, Schema Truth & Wire Drivers · Chapter 12*

# Virtual-Thread Connection Pooling, Dual-Pool SQLite WAL & Savepoint Virtualization

> *A database driver wrapper looks trivial right up until an inner `Db.transaction` gets skipped by an outer effect handler, a virtual thread pins a carrier lock, a SQLite reader starves behind a writer, or a percent-encoded `%3F` smuggles a socket factory into a Postgres URL.*

Most JVM frameworks outsource database connectivity to HikariCP, JDBI or Hibernate, and Spring's `@Transactional` thread-local interceptors—five megabytes of bytecode engineered in the Java 8 platform-thread era around `ThreadLocal` connection binding and bytecode-proxied methods.

Weft implements its entire relational substrate directly in Flix across nine modules totaling **3,276 lines**:
- [`src/Weft/Db.flix`](../src/Weft/Db.flix) (`271` lines) & [`src/Weft/DbError.flix`](../src/Weft/DbError.flix) (`81` lines)
- [`src/Weft/Db/ConnectionPool.flix`](../src/Weft/Db/ConnectionPool.flix) (`558` lines)
- [`src/Weft/Db/Jdbc.flix`](../src/Weft/Db/Jdbc.flix) (`1,123` lines)
- [`src/Weft/Db/Sqlite.flix`](../src/Weft/Db/Sqlite.flix) (`528` lines) & [`src/Weft/Db/Postgres.flix`](../src/Weft/Db/Postgres.flix) (`437` lines)
- [`src/Weft/Row.flix`](../src/Weft/Row.flix) (`168` lines), [`src/Weft/SqlValue.flix`](../src/Weft/SqlValue.flix) (`67` lines) & [`src/Weft/ToSql.flix`](../src/Weft/ToSql.flix) (`43` lines)

Writing this layer natively solved four deep architectural mismatches between legacy Java database libraries and **lexical algebraic effects + JDK 21 virtual threads**:
1. **Lexical continuation scoping vs. inner transaction rollbacks:** Ensuring `DbError` is always raised *at the call site inside* the innermost enclosing `Db.transaction` rather than escaping outward from `Postgres.runWith` / `Sqlite.runWith` at the Composition Root.
2. **Carrier-pinning-free pooling:** Replacing monitor locks with a fair FIFO `Semaphore` + LIFO hot-head / cold-tail `LinkedBlockingDeque`, 30-second liveness caching, deadline-clamped `isValid` probes, and idempotent double-release shields.
3. **Hardware-faithful SQLite WAL concurrency:** Coordinating one `ReentrantLock`-serialized writer connection alongside a concurrent `PRAGMA query_only = ON` reader pool—while routing active transactions and `RETURNING` writes back to the writer so transactions always read their own uncommitted writes.
4. **Transparent savepoint virtualization & `<1ms` rollback test sessions:** Mapping nested `Db.transaction` blocks onto `SAVEPOINT _weft_sp_N` boundaries, automatically shielding standalone PostgreSQL test queries from `25P02` aborted-transaction cascades via `SAVEPOINT _weft_stmt`, and providing `cleanupLeakedTx` safety nets even when an unhandled algebraic effect aborts out of a handler.

Let's examine every piece of this engine line by line.

---

## 1. The #1 Architectural Invariant in `Weft.Db`: Why `eff Db` Returns `Result` & How Transactions Compose

Open [`src/Weft/Db.flix`](../src/Weft/Db.flix) (`lines 22-85`). Look at the eight low-level operations inside `pub eff Db`:

```flix
pub eff Db {
    def rawDialect(): Dialect
    def rawQueryRows(sql: String, params: List[SqlValue]): Result[(Kind, String), List[Row]]
    def rawWriteQueryRows(sql: String, params: List[SqlValue]): Result[(Kind, String), List[Row]]
    def rawExecute(sql: String, params: List[SqlValue]): Result[(Kind, String), Int32]
    def rawInsertAndGetId(sql: String, params: List[SqlValue]): Result[(Kind, String), Int64]
    def rawBeginTx(): Result[(Kind, String), Unit]
    def rawCommitTx(): Result[(Kind, String), Unit]
    def rawRollbackTx(): Unit
}

def unwrapDb(res: Result[(Kind, String), a]): a \ DbError = match res {
    case Ok(v)            => v
    case Err((kind, msg)) => DbError.raise(kind, msg)
}
```

Every public entry point (`Db.queryRows`, `Db.writeQueryRows`, `Db.execute`, `Db.insertAndGetId`, `Db.beginTx`, `Db.commitTx`) simply calls the corresponding `raw*` operation and pipes it through `unwrapDb`—with one deliberate exception: **`Db.rollbackTx(): Unit \ Db` (`lines 84-85`) cannot raise `DbError`**, so calling `rollbackTx()` inside an error handler can never mask the original domain error, `DbError`, or `Throwable`!

### 1. Why `Postgres.runWith` Must Never Call `DbError.raise` Directly

Ask the fundamental question: **Why return `Result[(Kind, String), a]` from `eff Db` only to immediately `unwrapDb` it into `DbError` at the call site?**

Draw the runtime continuation stack of an HTTP checkout request:

```text
Main.flix (outermost handlers):
  Middleware.errorJson:
    DbError.runToHttpErrorSafe:          <-- Outer `handler DbError` (logs & maps 409 / 500)
      Postgres.runWith(db):              <-- Installs `handler Db` HERE!
        Tracing.traceDb:                 <-- Optional inner `Db` span interceptor
          RouteHandler (POST /checkout):
            Db.transactionHttp(() -> {   <-- Installs INNER `handler DbError` & `HttpError` HERE!
              Db.execute("UPDATE stock SET qty = qty - 1 WHERE sku = ?", ...)
              Db.execute("INSERT INTO orders ...", ...)  <-- Violates UNIQUE constraint!
            })
```

In Flix's lexical effect semantics, performing an effect *inside* a handler clause of `Postgres.runWith(db)` searches **upward/outward from `Postgres.runWith`'s lexical installation site**—never back downward into the suspended continuation `k`!
- If `Postgres.runWith` caught `SQLException` and called `DbError.raise(...)` directly, control would jump straight out to `DbError.runToHttpErrorSafe` in `Main.flix`—**skipping `Db.transactionHttp` (no `ROLLBACK`!) and skipping `Tracing.traceDb` (leaving an unclosed telemetry span)!**
- By resuming `k(Err((Kind.ConstraintViolation, msg)))` instead, control returns right inside `Db.execute` *underneath* `Db.transactionHttp` and `Tracing.traceDb`. `unwrapDb` then performs `DbError.raise(kind, msg)` in the caller's dynamic scope, hitting `Db.transactionHttp`'s local `handler DbError`!

### 2. Verbatim Dissection of the Five Transaction Combinators (`Db.flix:145-231`)

Read `transactionResult`, `transaction`, `transactionAbort`, `transactionHttp`, and `transactionHttpAbort` verbatim (`Db.flix:145-231`):

```flix
pub def transactionResult(f: Unit -> Result[e, a] \ ef): Result[e, a] \ ef + {Db, DbError} = {
    beginTx();
    let outcome = run {
        try {
            f()
        } catch {
            case ex: Throwable =>
                rollbackTx();
                rethrow(ex)
        }
    } with handler DbError {
        def raise(kind, msg, _k) = {
            rollbackTx();
            DbError.raise(kind, msg)
        }
    };
    match outcome {
        case Ok(v) =>
            commitTx();
            Ok(v)
        case Err(e) =>
            rollbackTx();
            Err(e)
    }
}

pub def transaction(f: Unit -> a \ ef): a \ ef + {Db, DbError} =
    match transactionResult(() -> Ok(f())) {
        case Ok(v)  => v
        case Err(_) => unreachable!()
    }

pub def transactionAbort(f: Unit -> a \ ef): a \ ef + {Db, DbError, Abort} =
    match transactionResult(() ->
        run {
            Ok(f())
        } with handler Abort {
            def abort(reason, _k) = Err(reason)
        }
    ) {
        case Ok(v)       => v
        case Err(reason) => Abort.abort(reason)
    }

pub def transactionHttp(f: Unit -> a \ ef): a \ ef + {Db, DbError, HttpError} =
    match transactionResult(() ->
        run {
            Ok(f())
        } with handler HttpError {
            def raise(st, msg, _k) = Err((st, msg))
        }
    ) {
        case Ok(v)          => v
        case Err((st, msg)) => HttpError.raise(st, msg)
    }

pub def transactionHttpAbort(f: Unit -> a \ ef): a \ ef + {Db, DbError, HttpError, Abort} =
    match transactionResult(() ->
        run {
            Ok(Ok(f()))
        } with handler HttpError {
            def raise(st, msg, _k) = Err(Ok((st, msg)))
        } with handler Abort {
            def abort(reason, _k) = Err(Err(reason))
        }
    ) {
        case Ok(Ok(v))           => v
        case Ok(Err(_))          => unreachable!()
        case Err(Ok((st, msg)))  => HttpError.raise(st, msg)
        case Err(Err(reason))    => Abort.abort(reason)
    }
```

Look how cleanly everything reduces to one single kernel (`transactionResult`):
1. `beginTx()` runs *outside* the inner `handler DbError`: if acquiring a pool permit times out before the transaction even begins, `beginTx()` raises `DbError` directly without calling a spurious `rollbackTx()`.
2. Inside `f()`, **four distinct failure modes** all trigger `rollbackTx()` deterministically:
   - Domain `Err(e)` return → `match outcome` calls `rollbackTx()` and returns `Err(e)`.
   - SQL `DbError` → inner `handler DbError` calls `rollbackTx()` and re-raises `DbError.raise(kind, msg)`.
   - Unchecked JVM `Throwable` (`OutOfMemoryError`, `AssertionError`, Java interop exception) → `catch` calls `rollbackTx()` and rethrows `ex`.
   - `HttpError` (e.g., `HttpError.notFound("Item sold out")` halfway through checkout!) or Flix `Abort` → `transactionHttp`, `transactionAbort`, and `transactionHttpAbort` temporarily reify those zero-shot effects into `Err(...)` values so `transactionResult` runs `rollbackTx()` *before* re-raising `HttpError.raise(st, msg)` or `Abort.abort(reason)` outside!

### 3. Portable `SQLSTATE` Error Classification (`Jdbc.flix:995-1010` & `DbError.flix:52-79`)

Read `Jdbc.classifySqlException` (`Jdbc.flix:995-1010`):
- **`Kind.ConstraintViolation`:** `SQLState` prefix `"23"` (`23505` unique, `23503` FK, `23514` check, `23502` not-null) **or** SQLite fallback (`String.isEmpty(state) or Int32.bitwiseAnd(ex.getErrorCode(), 255) == 19`, where `19` is `SQLITE_CONSTRAINT` in the low 8 primary result-code bits of SQLite extended error codes!) paired with `"CONSTRAINT"` in the message.
- **`Kind.ConnectionFailed`:** `SQLState` prefix `"08"` (connection exception) **or** PostgreSQL server-shutdown codes `"57P01"` (`admin_shutdown`), `"57P02"` (`crash_shutdown`), `"57P03"` (`cannot_connect_now`)—telling `ConnectionPool` to **permanently evict** that dead TCP socket rather than returning it to the idle deque!
- **`Kind.TransactionFailed`:** `SQLState` prefix `"40"` (`40001` serialization failure, `40P01` deadlock detected).
- **`Kind.QueryFailed`:** All remaining SQL errors. At the HTTP boundary, `DbError.runToHttpErrorSafe` (`DbError.flix:67-79`) logs full diagnostics internally (`Logger.warn` for `ConstraintViolation`, `Logger.fatal` for unexpected DB errors) while returning `"A resource conflict occurred"` (`409`) or `"Internal database error"` (`500`) so schema details never leak to external clients.

---

## 2. Inside `ConnectionPool.flix`: Fair Semaphores, Hot Heads, Cold Tails & Idempotent Eviction

Open [`src/Weft/Db/ConnectionPool.flix`](../src/Weft/Db/ConnectionPool.flix) (`lines 1-558`). Study the pool's eight-field state record (`lines 32-43`):

```flix
pub enum ConnectionPool {
    case ConnectionPool({
        config       = PoolConfig,
        factory      = Unit -> Result[String, Connection] \ IO,
        permits      = Semaphore,                            // new Semaphore(maxConns, true) — FAIR FIFO!
        idle         = LinkedBlockingDeque[PooledConn],      // PooledConn(conn, createdAtMs, lastUsedAtMs)
        activeMeta   = ConcurrentHashMap[Connection, JLong], // Checked-out Conn -> boxed createdAtMs
        closed       = AtomicBoolean,
        activeCount  = AtomicInteger,
        totalCreated = AtomicLong
    })
}
```

```mermaid
flowchart TD
    VT["Virtual Thread\nConnectionPool.borrow"] -->|"1. permits.tryAcquire(timeoutMs) (fair FIFO)"| Sweep["2. evictExpiredTail\n(sweeps cold tail)"]
    Sweep -->|"3. pollValidIdle -> idle.pollFirst() (hot head)"| Val{"Idle >= 30s?\nisValid(clampedSecs)"}
    Val -->|"Healthy or used <30s ago"| Hit["activeMeta.put(conn, createdAtMs)\nactiveCount++"]
    Val -->|"IdlePoll.Empty"| New["factory() Under Permit\n(releases permit on Err or throw!)"]
    Val -->|"IdlePoll.DeadlineExceeded"| TO["permits.release()\nErr(ConnectionFailed)"]
    New --> Hit
    Hit -->|"release() & autoCommit=true & <maxLifetime"| Rel["idle.offerFirst(conn, createdAt, now)\n+ permits.release()"]
    Hit -->|"evict() or dirty autoCommit=false"| Ev["safeClose(conn)\n+ permits.release()"]
```

Let's walk through `borrow`, `pollValidIdle`, `evictExpiredTail`, `release`, `evict`, and `close` (`ConnectionPool.flix:265-556`) to see why every subtle concurrency edge case holds.

### 1. Verbatim `borrow` & `pollValidIdle` (`ConnectionPool.flix:265-333, 486-526`)

Read `pollValidIdle` (`lines 486-526`), called inside `borrow` right after `permits.tryAcquire(timeoutMs, TimeUnit.MILLISECONDS)` succeeds and `evictExpiredTail` sweeps the cold tail:

```flix
def pollValidIdle(
    cfg: PoolConfig,
    nowMs: Int64,
    deadlineNanos: Int64,
    deque: LinkedBlockingDeque[PooledConn]
): IdlePoll \ IO = {
    let entry = deque.pollFirst();
    if (Objects.isNull(entry))
        IdlePoll.Empty
    else {
        let PooledConn.PooledConn(conn, createdAtMs, lastUsedAtMs) = entry;
        if (isExpiredIdle(cfg, nowMs, createdAtMs, lastUsedAtMs)) {
            safeClose(conn);
            pollValidIdle(cfg, nowMs, deadlineNanos, deque)
        } else {
            let remainingNanos = deadlineNanos - System.nanoTime();
            let valSecs = validationTimeoutSec(cfg);
            let valInterval = validationIntervalMs(cfg);
            let needsValidation = valSecs > 0 and (valInterval <= 0i64 or (nowMs - lastUsedAtMs) >= valInterval);
            if (needsValidation and remainingNanos <= 0i64) {
                let offered = deque.offerFirst(entry);
                if (not offered) safeClose(conn) else ();
                IdlePoll.DeadlineExceeded
            } else {
                let effectiveValSecs = if (needsValidation) {
                    let remSecs = Int64.clampToInt32(min = 1, max = valSecs, (remainingNanos + 999999999i64) / 1000000000i64);
                    Int32.min(valSecs, remSecs)
                } else 0;
                if (isHealthy(effectiveValSecs, conn))
                    IdlePoll.Found(conn, createdAtMs)
                else {
                    safeClose(conn);
                    if (System.nanoTime() >= deadlineNanos)
                        IdlePoll.DeadlineExceeded
                    else
                        pollValidIdle(cfg, nowMs, deadlineNanos, deque)
                }
            }
        }
    }
}
```

Count the five production bugs prevented right here:
1. **Zero Carrier Pinning + Strict FIFO Fairness (`new Semaphore(maxConns, true)`):** `Semaphore` parks waiting virtual threads via `AbstractQueuedSynchronizer` / `LockSupport.park` (unmounting the carrier OS thread cleanly!), and `fair = true` prevents barge-in starvation under overload. Notice too that `prewarm` (`lines 239-259`) populates `minIdle` (`2` by default) into `idle` *without* acquiring semaphore permits, because `permits` strictly bounds **checked-out active connections**, never idle ones!
2. **Thread-Interrupt Preservation (`lines 274-278`):** If a virtual thread is cancelled while parked in `tryAcquire`, catching `InterruptedException` immediately restores `Thread.currentThread().interrupt()` before returning `Err((Kind.ConnectionFailed, ...))`.
3. **LIFO Hot Head + Cold-Tail Eviction (`evictExpiredTail`, `lines 460-484`):** Popping and pushing at the *head* (`pollFirst` / `offerFirst`) keeps the top 2–3 sockets hot in TCP and PostgreSQL backend caches under light traffic. Meanwhile, `evictExpiredTail` peeks from the *tail* (`peekLast` / `pollLast`), closing connections older than `idleTimeoutMs` (`10m`) or `maxLifetimeMs` (`30m`)—and if a concurrent thread modified the tail between `peekLast()` and `pollLast()`, lines `474-480` re-verify `isExpiredIdle` on `removed` and push it back (`offerLast`) if it was actually fresh!
4. **30-Second Validation Debounce + Deadline Clamping (`lines 501-519`):** Connections used within the last `validationIntervalMs` (`30,000ms` default; SQLite WAL readers set `validationTimeoutSec = 0` since local file handles don't drop over TCP!) skip `conn.isValid(...)` completely (`effectiveValSecs = 0`, checking only `not conn.isClosed()`). When an idle socket *does* need `conn.isValid`, `effectiveValSecs` is clamped to the caller's remaining `deadlineNanos`—and if `remainingNanos <= 0` *before* validation starts, `deque.offerFirst(entry)` puts the healthy-looking socket **back onto the idle deque** instead of destroying it!
5. **Unchecked `Throwable` Permit-Leak Shield (`lines 325-329`):** The entire post-`tryAcquire` body of `borrow` is wrapped in `try { ... } catch { case ex: Throwable => p#permits.release(); throw ex }`. If a custom JDBC `factory()` throws an `Error` or unchecked `RuntimeException`, the permit is always released before rethrowing so the pool can never lose capacity.

### 2. Verbatim `release`, `evict`, and `close` (`ConnectionPool.flix:339-442`)

Read `release` and `evict` side by side (`ConnectionPool.flix:339-389`):

```flix
pub def release(pool: ConnectionPool, conn: Connection): Unit \ IO = {
    let ConnectionPool.ConnectionPool(p) = pool;
    let createdObj = p#activeMeta.remove(conn);
    if (Objects.isNull(createdObj)) {
        ()
    } else {
        let now = System.currentTimeMillis();
        let createdAtMs = createdObj.longValue();
        let _ = p#activeCount.decrementAndGet();
        evictExpiredTail(p#config, now, p#idle);
        let maxLife = maxLifetimeMs(p#config);
        let expired = maxLife > 0i64 and (now - createdAtMs) >= maxLife;
        let reusable = if (p#closed.get() or expired)
            false
        else
            try {
                not conn.isClosed() and conn.getAutoCommit()
            } catch {
                case _: Throwable => false
            };
        if (reusable) {
            let offered = p#idle.offerFirst(PooledConn.PooledConn(conn, createdAtMs, now));
            if (not offered)
                safeClose(conn)
            else if (p#closed.get())
                drainAndClose(p#idle)
            else
                ()
        } else {
            safeClose(conn)
        };
        p#permits.release()
    }
}

pub def evict(pool: ConnectionPool, conn: Connection): Unit \ IO = {
    let ConnectionPool.ConnectionPool(p) = pool;
    let removed = p#activeMeta.remove(conn);
    safeClose(conn);
    if (not Objects.isNull(removed)) {
        let _ = p#activeCount.decrementAndGet();
        p#permits.release()
    } else {
        ()
    }
}
```

Three subtle invariants live in those 50 lines:
- **Atomic Ownership Token (`activeMeta.remove(conn)`):** Every checked-out connection is registered in `activeMeta` (`Connection -> JLong(createdAtMs)`). Both `release` and `evict` claim ownership via `activeMeta.remove(conn)`. If `evict` already ran on an error branch and a `finally`-style outer handler subsequently calls `release` (or `evict` twice), `activeMeta.remove(conn)` returns `null` and **neither `activeCount` nor `permits.release()` is touched a second time!** (Without this guard, one double-release inflates a `maxConnections = 10` semaphore to `11` permits forever.)
- **Dirty `autoCommit == false` Quarantine (`line 355`):** `not conn.isClosed() and conn.getAutoCommit()` refuses to recycle any connection left inside an uncommitted JDBC transaction, closing it immediately so uncommitted state can never bleed into the next borrower.
- **`close` vs. `release` Race Drain (`lines 363-364, 438-442`):** `close(pool)` sets `p#closed.set(true)` and calls `drainAndClose(p#idle)`. What if Thread A checked `p#closed.get() == false` at line `351`, paused just before `idle.offerFirst(...)` at line `360`, and Thread B ran `close(pool)` in between? Line `363` (`else if (p#closed.get()) drainAndClose(p#idle)`) catches that exact interleaving and drains the newly offered socket so zero sockets leak on shutdown!

---

## 3. Inside `Sqlite.flix`: Dual-Pool WAL, `isReadOnlySql` Lexing & Re-Entrant `heldLocks`

Open [`src/Weft/Db/Sqlite.flix`](../src/Weft/Db/Sqlite.flix) (`lines 1-528`). In `journal_mode = WAL`, SQLite allows **many concurrent readers alongside one writer**, because readers snapshot an immutable WAL end-mark while the writer appends new frames. Yet standard JDBC wrappers fail to unlock this concurrency:
- A single shared `Connection` serializes every `SELECT` behind every `INSERT` (and JDBC `Connection` objects aren't safe for concurrent multi-thread query execution without locking).
- A naive homogeneous `ConnectionPool` lets two virtual threads issue `BEGIN ... INSERT` on separate connections simultaneously, causing `SQLITE_BUSY` lock contention!

Look at how `Sqlite.Db` (`lines 27-29`) and `Sqlite.open` (`lines 115-139`) mirror SQLite's true WAL architecture:

```flix
pub enum Db {
    case Db(ReentrantLock, Connection, AtomicInteger, Option[ConnectionPool])
    //      writerLock     writerConn  txDepth        readerPoolOpt
}
```

1. **Memory-URL Detection & PRAGMA Handshake (`open` & `openRawConnection`, `lines 108-139, 381-438`):**
   `isMemoryOrTempUrl` detects `"jdbc:sqlite:"`, `":memory:"`, and `"mode=memory"`, automatically disabling WAL and `readerPool` on in-memory databases (since each SQLite `:memory:` connection sees a separate private database!). For file-backed databases (`Sqlite.fileConfig(path)`), `openRawConnection` opens `writerConn` with `PRAGMA foreign_keys = ON`, `PRAGMA busy_timeout = 5000`, and `PRAGMA journal_mode = WAL` (reading back the result row to confirm `mode == "wal"`), then opens a `ConnectionPool` of `readPoolSize` (`4` by default) reader connections each locked down at the SQLite engine level with **`PRAGMA query_only = ON`**!

### 2. Verbatim `isReadOnlySql` Word-Boundary Scanner (`Sqlite.flix:440-509`)

Why does `Sqlite.runWith` need a lexical `isReadOnlySql(sql)` classifier when routing `rawQueryRows`?
Suppose an application calls `Db.queryRows("WITH deleted AS (DELETE FROM queue RETURNING *) SELECT * FROM deleted", Nil)` or `Db.queryRows("PRAGMA wal_checkpoint(TRUNCATE)", Nil)`. If `rawQueryRows` blindly sent every `queryRows` call to a `PRAGMA query_only = ON` reader connection, SQLite would reject both statements with `SQLITE_READONLY` (`attempt to write a readonly database`)! Conversely, if a naive classifier checked `not String.contains("UPDATE", upperSql)`, then **`SELECT id, updated_at, is_deleted FROM audit_logs`** would be misclassified as a write because `"UPDATED_AT"` contains `"UPDATE"` and `"IS_DELETED"` contains `"DELETE"`—forcing hot read queries onto the single `writerLock`!

Read `stripLeadingCommentsAndWs`, `containsSqlKeyword`, and `isReadOnlySql` verbatim (`Sqlite.flix:440-509`):

```flix
def stripLeadingCommentsAndWs(sql: String): String = {
    let len = String.length(sql);
    def isWs(c: Char): Bool = c == ' ' or c == '\t' or c == '\n' or c == '\r';
    def skipLine(i: Int32): Int32 =
        if (i >= len) len
        else if (String.charAt(i, sql) == '\n') i + 1
        else skipLine(i + 1);
    def skipBlock(i: Int32): Int32 =
        if (i >= len) len
        else if (String.charAt(i, sql) == '*' and i + 1 < len and String.charAt(i + 1, sql) == '/') i + 2
        else skipBlock(i + 1);
    def loop(i: Int32): Int32 =
        if (i >= len) len
        else {
            let c = String.charAt(i, sql);
            if (isWs(c)) loop(i + 1)
            else if (c == '-' and i + 1 < len and String.charAt(i + 1, sql) == '-') loop(skipLine(i + 2))
            else if (c == '/' and i + 1 < len and String.charAt(i + 1, sql) == '*') loop(skipBlock(i + 2))
            else i
        };
    String.sliceRight({start = loop(0)}, sql)
}

def containsSqlKeyword(upperSql: String, kw: String): Bool = {
    let len = String.length(upperSql);
    let kwLen = String.length(kw);
    def isIdent(c: Char): Bool =
        (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_';
    def scan(i: Int32): Bool =
        if (i + kwLen > len) false
        else {
            let beforeOk = i == 0 or not isIdent(String.charAt(i - 1, upperSql));
            let afterOk = i + kwLen == len or not isIdent(String.charAt(i + kwLen, upperSql));
            if (beforeOk and afterOk and String.slice({start = i}, {end = i + kwLen}, upperSql) == kw)
                true
            else
                scan(i + 1)
        };
    scan(0)
}

pub def isReadOnlySql(sql: String): Bool = {
    let trimmed = String.toUpperCase(stripLeadingCommentsAndWs(sql));
    def startsWithKw(kw: String): Bool = {
        let kwLen = String.length(kw);
        if (String.length(trimmed) < kwLen or not String.startsWith({prefix = kw}, trimmed))
            false
        else if (String.length(trimmed) == kwLen)
            true
        else {
            let c = String.charAt(kwLen, trimmed);
            not ((c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_')
        }
    };
    if (startsWithKw("SELECT") or startsWithKw("VALUES") or startsWithKw("EXPLAIN")) {
        true
    } else if (startsWithKw("WITH")) {
        not (containsSqlKeyword(trimmed, "INSERT") or
             containsSqlKeyword(trimmed, "UPDATE") or
             containsSqlKeyword(trimmed, "DELETE") or
             containsSqlKeyword(trimmed, "REPLACE"))
    } else {
        // Route PRAGMA and all DML/DDL statements safely to the writer connection
        false
    }
}
```

Look how clean and conservative that routing logic is:
- Leading SQL comments (`/* traceparent=... */ SELECT ...` or `-- query: list_users\nSELECT ...`) are stripped before keyword matching.
- Pure `SELECT`, `VALUES`, and `EXPLAIN` queries route directly to `readerPool`—even if they select columns named `updated_at`, `deleted_by`, or `insert_id`!
- `WITH` CTE queries route to `readerPool` *only* when `containsSqlKeyword` confirms no standalone identifier-bounded `INSERT`, `UPDATE`, `DELETE`, or `REPLACE` token appears; any data-modifying CTE (or `PRAGMA`) falls through to `writerConn` under `writerLock`! (Meanwhile, `Insert.returning`, `Update.returning`, and `Delete.returning` in `Weft.Sql.*` call `Db.writeQueryRows` directly, which always routes to `writerConn` without even scanning!)

### 3. Read-Your-Own-Writes & Re-Entrant `heldLocks` Across Nested Scopes (`Sqlite.flix:245-377`)

Now look inside `Sqlite.runWith(db, f)` (`lines 245-377`). Why does `Sqlite.Db` store `txDepth: AtomicInteger` on the `Db` handle while each `Sqlite.runWith` invocation *also* allocates region-local `inTx = Ref.fresh(rc, false)` and `heldLocks = Ref.fresh(rc, 0)`?

Trace what happens if a helper function calls `Sqlite.runWith(db, ...)` *re-entrantly* inside an outer `Sqlite.runWith(db, () -> Db.transaction(...))` on the same virtual thread:
1. The outer `Db.transaction` called `rawBeginTx` → acquired `lock.lock()` (hold count = 1), incremented `txDepth` `0 → 1` (`conn.setAutoCommit(false)`), and set outer `heldLocks = 1`.
2. Inside that transaction, a helper invokes a nested `Sqlite.runWith(db, innerFn)`:
   - In `innerFn`, `rawQueryRows` checks **`let activeWriterTx = Ref.get(inTx) or lock.isHeldByCurrentThread()`** (`line 295`)! Even though the inner `runWith`'s local `inTx` starts at `false`, `lock.isHeldByCurrentThread()` is **`true`**! So every `SELECT` in `innerFn` automatically routes onto `writerConn` instead of `readerPool`—**observing the outer transaction's uncommitted writes** rather than a stale pre-transaction WAL snapshot!
   - If `innerFn` opens its own `Db.transaction`, `getTxDepth()` reads the shared `AtomicInteger` (`1`), so `Jdbc.beginSavepoint(conn, 1)` issues **`SAVEPOINT _weft_sp_1`** (`txDepth` `1 → 2`), acquires a re-entrant `lock.lock()` (hold count = 2), and sets inner `heldLocks = 1`.
   - If `innerFn` aborts abruptly via an unhandled effect, inner `cleanupLeakedTx()` (`lines 265-285`) unwinds **only `held = Ref.get(heldLocks)` (`1`) savepoint levels and `1` `lock.unlock()`**, leaving the outer `runWith`'s `depth = 1` transaction and lock intact!

---

## 4. Inside `Jdbc.flix`, `Row.flix` & `Postgres.flix`: Savepoints, Coercions, Lexers & `%3F` Shields

Open [`src/Weft/Db/Jdbc.flix`](../src/Weft/Db/Jdbc.flix) (`lines 1-1123`). Five pieces of low-level machinery in `Jdbc.flix`, `Row.flix`, and `Postgres.flix` power both SQLite and PostgreSQL uniformly.

### 1. The Savepoint Virtualization Stack & `RollbackSession` (`Jdbc.flix:42-717`)

Read `beginSavepoint`, `commitSavepoint`, and `rollbackSavepoint` (`Jdbc.flix:618-717`), starting with `beginSavepoint` verbatim (`lines 618-635`):

```flix
pub def beginSavepoint(
    conn: Connection,
    depth: Int32
): Result[(Kind, String, Bool), Int32] \ IO =
    try {
        if (depth == 0) {
            conn.setAutoCommit(false);
            Ok(1)
        } else {
            execRaw(conn, "SAVEPOINT _weft_sp_${depth}");
            Ok(depth + 1)
        }
    } catch {
        case ex: SQLException =>
            let (k, _) = classifySqlException(ex);
            let prefix = if (depth == 0) "Failed to begin transaction" else "Failed to create savepoint";
            Err((Kind.TransactionFailed, "${prefix}: ${ex.getMessage()}", k == Kind.ConnectionFailed))
    }
```

Trace the exact state transitions across `txDepth`:
- **`0 → 1` (`beginSavepoint(conn, 0)`):** In `Jdbc.runPooledDb` (`lines 116-138`), `rawBeginTx` borrows one connection from `pool`, calls `conn.setAutoCommit(false)`, and pins `Some(conn)` into `pinnedConn`. Every subsequent query/write in that scope sees `Some(conn)` in `runOnConn` (`lines 42-57`) and reuses that pinned connection!
- **`1 → 2` (`beginSavepoint(conn, 1)`):** Executes `SAVEPOINT _weft_sp_1` on the pinned connection and increments `txDepth` to `2`.
- **Nested Commit (`2 → 1`, `commitSavepoint(conn, 2)`):** Executes `RELEASE SAVEPOINT _weft_sp_1` (keeping the outer transaction open at `depth = 1`!). If `RELEASE SAVEPOINT` throws `SQLException`, lines `665-679` automatically execute `ROLLBACK TO SAVEPOINT _weft_sp_1` + `RELEASE SAVEPOINT _weft_sp_1`, marking `broken = true` only if recovery itself fails.
- **Nested Rollback (`2 → 1`, `rollbackSavepoint(conn, 2, ...)`):** Executes **`ROLLBACK TO SAVEPOINT _weft_sp_1`** followed immediately by **`RELEASE SAVEPOINT _weft_sp_1`** (`lines 708-709`). That two-step sequence is critical in PostgreSQL: `ROLLBACK TO SAVEPOINT` undoes the inner writes *and clears PostgreSQL's `25P02` aborted-transaction state*, while `RELEASE SAVEPOINT` frees server-side subtransaction memory so an outer batch loop running 10,000 savepoint-guarded item imports never leaks PG subtransaction slots!
- **Top-Level Commit/Rollback (`1 → 0`) & `cleanupLeakedTx` (`lines 89-95, 203-209`):** Calls `conn.commit()` (or `conn.rollback()`), restores `conn.setAutoCommit(true)`, resets `pinnedConn = None`, and returns `conn` via `ConnectionPool.release` (or `ConnectionPool.evict` if `connBroken` was flagged!). And because `cleanupLeakedTx()` runs right after `run { f() } with handler Db` *and* in `catch { case ex: Throwable => ... }`, even a custom user algebraic effect jumping completely out of `f()` cannot leak a pinned connection or leave an open transaction!

> [!TIP]
> **How `RollbackSession` Makes Real-Postgres E2E Tests Run in `<1ms` (`Jdbc.flix:363-607`):**
> Truncating 20 PostgreSQL tables between integration tests takes ~80–150ms per test. `Postgres.openRollbackSession` + `Postgres.runOnRollbackSession` (`Jdbc.flix:373-607`) borrows one connection at `depth = 1` (`autoCommit = false`), runs your entire multi-request HTTP test inside that transaction (turning every app `Db.transactionHttp` into `SAVEPOINT _weft_sp_1`!), and rolls everything back in `<0.5ms` at test teardown. Better yet, look at `runOnSessionStmt` (`lines 422-478`): in PostgreSQL, *any* failed standalone SQL statement (like testing a `409` unique-constraint error on a route that didn't use an explicit `Db.transaction`) puts the entire PG transaction into `25P02 current transaction is aborted`! At `depth == 1`, `runOnSessionStmt` automatically brackets every standalone statement in **`SAVEPOINT _weft_stmt` ... `ROLLBACK TO SAVEPOINT _weft_stmt`**, keeping the shared test session healthy across expected `409` error assertions!

### 2. Parameter Binding & Result-Set Materialization (`bindParams` & `readSingleRow`, `Jdbc.flix:914-989`)

Look at `bindParams` (`lines 914-933`) and `readSingleRow` (`lines 949-989`):
- **Dialect Boolean Adaptation (`boolAsInt`):** SQLite has no dedicated boolean storage class (storing `0` and `1` integers), while PostgreSQL's `BOOLEAN` column rejects `setInt(idx, 1)` with a type error! `Jdbc.bindParams` takes `boolAsInt: Bool` (`true` for SQLite, `false` for Postgres), binding `SqlValue.SqlBool(b)` via `ps.setInt(idx, if (b) 1 else 0)` on SQLite and `ps.setBoolean(idx, b)` on PostgreSQL, while copying `SqlBlob(Vector[Int8])` in a short-lived `region rc` array.
- **`BigDecimal.stripTrailingZeros` Normalization (`lines 966-979`):** PostgreSQL returns `NUMERIC`, `COUNT`/`SUM` aggregates over `BIGINT`, and arithmetic expressions as `java.math.BigDecimal` (often with trailing scale like `42.00` or scientific scale!). `readSingleRow` calls `let stripped = bd.stripTrailingZeros()`: if `stripped.scale() <= 0`, it attempts `SqlValue.SqlInt64(stripped.longValueExact())`, seamlessly falling back to `SqlValue.SqlFloat(bd.doubleValue())` if the value has fractional digits or exceeds 64-bit `Long.MAX_VALUE`!
- **Dual-Index `Row` & Safe Width Coercions (`Row.flix:11-125`):** `Row(Map[String, SqlValue], List[SqlValue])` stores *both* a lowercased column-label map (`meta.getColumnLabel(idx)`—respecting SQL `AS alias` labels!) and the projection-ordered `List[SqlValue]` (so `Db.queryScalarInt64` / `Row.firstInt64` always reads column #1 in `SELECT` order). And `Row.decodeInt` (`lines 69-76`) safely narrows SQLite's always-64-bit `SqlInt64` into `Int32` via `Int64.tryToInt32`, raising `ColumnDecodeError("Int64 overflow in column '...'")` rather than silently truncating upper bits!

### 3. The Full SQL Lexer Inside `hasReturningClause` & Multi-Column `readGeneratedId` (`Jdbc.flix:797-896, 1017-1121`)

Look at `Db.insertAndGetId(sql, params)`: callers expect it to return the newly inserted `Int64` primary key whether they wrote `INSERT INTO users (email) VALUES (?)` *or* `INSERT INTO users (email) VALUES (?) RETURNING id`.
- On SQLite (`doInsertAndGetIdSqlite`, `lines 850-874`), an `INSERT` *with* `RETURNING` must run via `ps.executeQuery()`, whereas an `INSERT` *without* `RETURNING` runs `ps.executeUpdate()` followed by `SELECT last_insert_rowid()` (only when `affected > 0`, returning `0i64` on `ON CONFLICT DO NOTHING` skips!) on the same locked `writerConn`.
- On PostgreSQL (`doInsertAndGetIdPostgres`, `lines 881-896`), an `INSERT` *with* `RETURNING` uses `conn.prepareStatement(sql)` + `ps.executeQuery()`, whereas an `INSERT` *without* `RETURNING` uses `conn.prepareStatement(sql, Statement.RETURN_GENERATED_KEYS)` + `ps.getGeneratedKeys()` (avoiding PG's double-`RETURNING` syntax error if `RETURN_GENERATED_KEYS` were appended to a query that already had `RETURNING`!).

How does `Jdbc.hasReturningClause(sql)` (`lines 1017-1121`) know whether `sql` already has a top-level `RETURNING` clause? A naive `String.contains("RETURNING", upperSql)` fails whenever:
1. A string literal contains the word (`INSERT INTO notes (body) VALUES ('Returning customer')`),
2. A column or table is named `"returning_user"` (`"..."` quoted identifier or `returning_at` substring),
3. A comment mentions `-- returning id`, or
4. A CTE/subquery inside parentheses (`WITH moved AS (DELETE FROM staging RETURNING id) INSERT INTO archive SELECT id FROM moved`) has an *inner* `RETURNING`, while the outer `INSERT` has none!

`hasReturningClause` (`lines 1017-1121`) runs a complete 8-state SQL lexer tracking `inSingle` (`'...'` with `''`), `escapeSingle` (PostgreSQL `E'...'` with `\'`), `inDouble` (`"..."` with `""`), `inLineComment` (`-- ...\n`), nested `blockDepth` (`/* /* ... */ */`), PostgreSQL dollar-quoted strings (`$$...$$` and `$tag$...$tag$`), and `parenDepth`—matching word-bounded `RETURNING` **only when `parenDepth == 0` outside all literals and comments!**

And once `getGeneratedKeys()` returns a `ResultSet`, look at `readGeneratedId` (`lines 797-828`): when `org.postgresql.Driver` implements `RETURN_GENERATED_KEYS` by appending `RETURNING *`, **it returns every column of the table, not just the PK!** If column 1 of your table was `tenant_code TEXT` and column 2 was `id BIGSERIAL`, `rs.getLong(1)` would crash trying to parse `"acme"` as a `long`! `readGeneratedId` inspects `ResultSetMetaData`: when `count > 1`, it searches first for a column labeled `"id"` (case-insensitive), then for the first `BIGINT`/`INTEGER`/`SMALLINT`/`TINYINT` column, before falling back to column 1.

### 4. `Postgres.fromDatabaseUrl` Authority Splitter, `%3F` Injection Shield & `stringtype=unspecified` (`Postgres.flix:98-266, 396-435`)

Finally, open [`src/Weft/Db/Postgres.flix`](../src/Weft/Db/Postgres.flix) and read `fromDatabaseUrl` (`lines 98-166`), `stripJdbcQueryParam` (`lines 213-230`), and `openRawConnection` (`lines 396-435`):

1. **Why not parse `postgres://user:pass@host/db` with `java.net.URI`?** Real production `DATABASE_URL` secrets from cloud vault generators routinely contain characters (or multi-host HA authorities like `postgres://u:p@pg1:5432,pg2:5432/app` and bracketed IPv6 `[::1]:5433`) where `java.net.URI.getHost()` silently returns `null`! `fromDatabaseUrl` strips `#fragment`, splits `authority` from `/path?query`, splits `userInfo@hostPort` on the **rightmost `@`** (`String.indexOfRight({substr = "@"}, authority)`), validates multi-host lists and `[IPv6]:port` literals in `normalizeHostPort` (`lines 168-206`), and percent-decodes `user` and `pass` via `Url.decodePathSegment`.
2. **The `%3F` JDBC Parameter-Injection Shield (`lines 146-153`):** Notice that `fromDatabaseUrl` percent-decodes `user` and `pass`, **but intentionally keeps `rawDbName` percent-encoded in `"jdbc:postgresql://${normHostPort}/${rawDbName}"`!** If `rawDbName` were percent-decoded, a crafted database name `"mydb%3FsocketFactory=javax.naming..."` would decode `%3F` into a literal `?`, injecting arbitrary driver parameters into `org.postgresql.Driver` (which executes custom `socketFactory` / `sslfactory` classes from the classpath!).
3. **Builder Precedence (`stripJdbcQueryParam`, `lines 213-266`):** In `org.postgresql.Driver`, query parameters inside the JDBC URL string silently override values in `java.util.Properties`! Whenever you call `Postgres.withSslMode`, `withApplicationName`, or `withConnectTimeoutSec`, Weft calls `stripJdbcQueryParam` on `jdbcUrl` first so your explicit Flix configuration always wins over any default query param in `DATABASE_URL`.
4. **`stringtype=unspecified` (`lines 413-416`):** Unless overridden in `jdbcUrl`, `openRawConnection` sets `props.setProperty("stringtype", "unspecified")`. By default, pgjdbc binds `ps.setString` with rigid OID `varchar`—causing PostgreSQL to reject `SqlValue.text("550e8400-e29b-41d4-a716-446655440000")` or JSON strings against `UUID`, `JSONB`, `TIMESTAMPTZ`, `INET`, or custom `ENUM` columns! With `stringtype=unspecified`, PostgreSQL infers the exact target column OID cleanly on the server side while retaining full binary prepared-statement parameterization.

---

## 5. Summary of Relational Engine Guarantees

| Subsystem | Classic JVM / Driver Failure Mode | How Weft Solves It |
|---|---|---|
| **Effect-Scoped Rollbacks** | Outer `Db` handler raising `DbError` skips inner `Db.transaction` & telemetry spans | `eff Db` returns `Result[(Kind, String), a]`; `unwrapDb` raises `DbError` inside caller scope (`Db.flix:22-36, 145-231`) |
| **Virtual-Thread Pooling** | `synchronized` pins carrier threads; LIFO leaks cold tail; double-release corrupts permits | Fair `Semaphore(max, true)` + LIFO head / `evictExpiredTail` + 30s `isValid` cache + `activeMeta.remove` idempotency (`ConnectionPool.flix:265-538`) |
| **SQLite WAL Concurrency** | Single lock stalls `SELECT`s, or homogeneous pool hits `SQLITE_BUSY` & stale tx reads | Dedicated `writerLock` + `PRAGMA query_only = ON` `readerPool` + `isReadOnlySql` & `activeWriterTx` routing (`Sqlite.flix:115-139, 295-303, 440-509`) |
| **Nested Transactions & Fast Tests** | Nested `@Transactional` flattens rollbacks; PG `25P02` kills test sessions on `409` checks | `SAVEPOINT _weft_sp_N` stack + `cleanupLeakedTx` + `RollbackSession` auto-`SAVEPOINT _weft_stmt` (`Jdbc.flix:89-95, 422-478, 618-717`) |
| **Postgres URL & Type Hygiene** | `%3F` in DB name injects JDBC driver params; `setString` fails on `UUID`/`JSONB`/`ENUM` | Percent-preserved `rawDbName`, `stripJdbcQueryParam`, and `stringtype=unspecified` (`Postgres.flix:98-266, 396-435`) |

Next, Chapter 13 steps up from pooled JDBC connections into `Weft.Sql.*`—showing how Weft builds an injection-proof, dialect-portable relational AST covering null-safe `Col`, `$tag$`-aware placeholder rewriting, recursive CTEs, window frames, `ON CONFLICT` upserts, `UNION` branch wrapping, `toCountSql`, and tamper-proof *O*(1) Base64URL JSON keyset pagination.

---

[← Previous: Chapter 11](11-jwt-oauth2-safefs-and-ratelimiter.md) · [Table of Contents](README.md) · [Next: Chapter 13 →](13-inside-weft-sql-ast-and-pagination.md)
