[← Previous: Chapter 17](17-living-behaviors-pure-bridge-and-contract-fuzz.md) · [Table of Contents](README.md) · [Next: Chapter 19 →](19-existential-free-admin-tracing-metrics-health.md)

*Part V · Verification Engines, Operator Tooling, CLI & Solo Maintainer Craft · Chapter 18*

# Sub-2ms Real PostgreSQL Testing: Inside `PgTestServer` & `DbTest`

> *Engineers don't write brittle mocks because they love mocks. They write mocks because waiting three minutes for Docker and 58-table `TRUNCATE` scripts breaks human flow. Make real PostgreSQL reset in two milliseconds, and half the industry's testing compromises evaporate.*

In **Weft Electronics** (`examples/ecommerce/`), 150 end-to-end tests—exercising 58 strictly verified PostgreSQL tables, foreign keys, `CHECK` constraints, multi-currency checkout savepoints, signed webhooks, and transactional outbox jobs—run to completion in **~6.7 seconds** on an ordinary laptop.

Stop and do the systems arithmetic on why conventional real-PostgreSQL test suites take 20× to 40× longer:
- Booting a Docker container per test module via Testcontainers costs 2 to 5 seconds of cold daemon and container startup.
- Running 58 `CREATE TABLE` + `CREATE INDEX` migrations before every test costs `~180ms × 150` = **27 seconds**.
- Or, keeping one migrated database and running `TRUNCATE table1, ..., table58 RESTART IDENTITY CASCADE` after every test acquires `ACCESS EXCLUSIVE` locks across all 58 tables and unlinks/recreates 58 heap + B-tree relation files in the OS filesystem—costing `~90ms–250ms × 150` = **14 to 38 seconds**, while forcing all 150 tests to execute sequentially instead of in parallel across CPU cores!

Open [`src/Weft/Internal/PgTestServer.flix`](../src/Weft/Internal/PgTestServer.flix) (`937` lines), [`src/Weft/DbTest.flix`](../src/Weft/DbTest.flix) (`371` lines), [`src/Weft/Db/Jdbc.flix:363-607`](../src/Weft/Db/Jdbc.flix), and [`src/Weft/Db/Postgres.flix:355-382`](../src/Weft/Db/Postgres.flix). Weft combines **six PostgreSQL and JVM systems engineering techniques**—building on Elixir's `Ecto.Adapters.SQL.Sandbox` while adding PG 15+ `STRATEGY = FILE_COPY` template cloning, lock-free warm clone pools for parallel `flix test` workers, automatic `SQLSTATE 25P02` statement savepoints, and `<0.3ms` dirty-only `pg_sequences` resets—to drive per-test isolation overhead under **2 milliseconds** across parallel worker threads.

---

## 1. Per-JVM Ephemeral RAM-Speed Cluster Lifecycle (`PgTestServer.flix:43-568`)

Let's trace what happens from the very first microsecond any `@Test` function in `flix test` calls `DbTest.withTemplatePostgres` or `DbTest.withPostgresRollbackSession` all the way to JVM shutdown.

### 1. Process-Wide Lock-Free Registry in `System.getProperties()` (`PgTestServer.flix:58-99`)

Remember from Chapter 02 that Flix forbids mutable `static` module variables. Yet `flix test` runs dozens of independent test modules concurrently inside a single JVM, and we must guarantee that all 39 test modules share **at most one** ephemeral `postgres` postmaster, **one** migrated template database per `templateKey`, and **one** warm rollback pool per `templateKey`.

Look at `getRegistry()` (`PgTestServer.flix:60-79`):

```flix
def stateRegistryKey(): String = "weft.internal.pg_test_server.v1"

def getRegistry(): ConcurrentHashMap[String, JObject] \ IO = {
    let props = System.getProperties();
    let keyObj: JObject = unchecked_cast(stateRegistryKey() as JObject);
    let existing = props.get(keyObj);
    if (not Objects.isNull(existing)) {
        unchecked_cast(existing as ConcurrentHashMap[String, JObject])
    } else {
        let fresh: ConcurrentHashMap[String, JObject] = new ConcurrentHashMap();
        let _ = fresh.put("lock", unchecked_cast(new ReentrantLock() as JObject));
        let _ = fresh.put("cloneLock", unchecked_cast(new ReentrantLock() as JObject));
        let _ = fresh.put("templates", unchecked_cast(new ConcurrentHashMap() as JObject));
        let _ = fresh.put("sharedDbs", unchecked_cast(new ConcurrentHashMap() as JObject));
        let _ = fresh.put("rollbackPools", unchecked_cast(new ConcurrentHashMap() as JObject));
        let _ = fresh.put("seqResets", unchecked_cast(new ConcurrentHashMap() as JObject));
        let _ = fresh.put("seq", unchecked_cast(new AtomicLong(0i64) as JObject));
        let prev = props.putIfAbsent(keyObj, unchecked_cast(fresh as JObject));
        if (Objects.isNull(prev)) fresh
        else unchecked_cast(prev as ConcurrentHashMap[String, JObject])
    }
}
```

Because `java.util.Properties` inherits from `java.util.Hashtable` (which synchronizes `get` and `putIfAbsent` on the `System.getProperties()` monitor), `props.putIfAbsent(keyObj, fresh)` is atomic across arbitrarily many racing `@Test` threads on JVM boot! Notice the **two distinct `ReentrantLock`s** stored inside `fresh`:
- `"lock"` coordinates one-time cluster startup (`ensureServer`) and template initialization (`ensureTemplate`).
- `"cloneLock"` serializes DDL statements over the cached administrative JDBC connection (`execAdminSql`, `PgTestServer.flix:330-359`)—and if the admin socket ever drops mid-run, `execAdminSql` checks `conn.isClosed()`, evicts `"adminConn"`, reconnects via `getOrOpenAdminConn`, and retries the DDL once transparently!

### 2. Zero-Docker Binary Discovery Hierarchy (`findPgBinDir`, `PgTestServer.flix:117-162`)

Inside `ensureServer()` (`PgTestServer.flix:521-568`), `PgTestServer` checks `readEnvOpt("TEST_DATABASE_URL")` first:
- **CI Service Container Fast-Path (`startFromTestDatabaseUrl`, `lines 499-519`):** When GitHub Actions or GitLab CI provides `TEST_DATABASE_URL=postgres://postgres:postgres@127.0.0.1:5432/postgres`, `PgTestServer` parses the URL via `Postgres.fromDatabaseUrl`, splits `(baseJdbcPrefix, adminDb, querySuffix)` via `splitJdbcParts`, sets `isManaged = false`, and connects with **0ms cluster startup**!
- **Local Ephemeral Cluster Discovery (`candidateBinDirs` & `findPgBinDir`):** When `TEST_DATABASE_URL` is unset on a developer laptop, `findPgBinDir` probes a deterministic search hierarchy for a directory containing executable `initdb`, `pg_ctl`, **and** `postgres` binaries:
  1. `WEFT_PG_BIN` (explicit environment override—zero recompilation needed for custom builds!),
  2. Every entry in `PATH` (split on `JFile.pathSeparator`),
  3. Apple Silicon Homebrew `/opt/homebrew/opt/postgresql@{18,17,16,15,14}/bin` and `/opt/homebrew/bin`,
  4. Intel macOS Homebrew `/usr/local/opt/postgresql@{18,17,16,15,14}/bin` and `/usr/local/bin`,
  5. Debian/Ubuntu `/usr/lib/postgresql/{18,17,16,15,14}/bin`,
  6. macOS `Postgres.app` (`/Applications/Postgres.app/Contents/Versions/latest/bin`) and `/usr/bin`.

### 3. Dodging the BSD/macOS 104-Byte `AF_UNIX` Socket Limit & Durability-Off `pg_ctl`

Now read `shortTempRoot()` and `startManagedPostgres()` (`PgTestServer.flix:436-497`) carefully—every flag here was earned by hitting a real OS or PostgreSQL sharp edge:

```flix
def shortTempRoot(): String \ IO = {
    let unixTmp = new JFile("/tmp");
    if (unixTmp.isDirectory() and unixTmp.canWrite()) "/tmp"
    else System.getProperty("java.io.tmpdir")
}
```

```flix
let tmpDir = shortTempRoot();
let shortTag = Int64.modulo(Int64.abs(System.nanoTime()), 999999i64);
let rootPath = "${tmpDir}/wpg-${currentPid()}-${shortTag}";
let dataPath = "${rootPath}/d";
let sockPath = "${rootPath}/s";
let logPath = "${rootPath}/pg.log";
let _ = (new JFile(sockPath)).mkdirs();
// 1. Bootstrap cluster with --no-sync (skips fsyncing 300+ catalog files during initdb!)
initdbPath :: "-D" :: dataPath :: "-U" :: "postgres" ::
"--auth=trust" :: "--encoding=UTF8" :: "--locale=C" :: "--no-sync" :: Nil
// 2. Boot postmaster with zero disk-flush durability overhead
let pgOpts =
    "-p ${port} -h 127.0.0.1 -k ${sockPath} " +
    "-c fsync=off -c synchronous_commit=off -c full_page_writes=off " +
    "-c wal_level=minimal -c max_wal_senders=0 " +
    "-c max_connections=100 -c shared_buffers=32MB -c log_min_messages=warning";
pgCtlPath :: "-D" :: dataPath :: "-l" :: logPath ::
"-o" :: pgOpts :: "-w" :: "-t" :: "30" :: "start" :: Nil
```

> [!WARNING]
> **Why `shortTempRoot()` Uses `/tmp/wpg-<pid>-<tag>/s` Instead of `java.io.tmpdir`!**
> On macOS, `System.getProperty("java.io.tmpdir")` expands to `/var/folders/mc/lgfrzs655tg9t88_3gy_n7_r0000gn/T/`—already **50+ bytes** before adding your folder name! PostgreSQL creates its Unix domain socket `.s.PGSQL.<port>` inside the `-k` socket directory, and Darwin/BSD kernels enforce a hard **`104`-byte ceiling (`sizeof(sockaddr_un.sun_path)`)** on `AF_UNIX` paths. Putting the socket directory inside `java.io.tmpdir` pushes `.s.PGSQL.54321.lock` past 104 bytes, causing `pg_ctl start` to abort with `FATAL: Unix-domain socket path ... is too long (maximum 103 bytes)`!
>
> Rooting under `/tmp/wpg-<pid>-<shortTag>/s` keeps the entire `.s.PGSQL.<port>.lock` path around **44 bytes**—nearly 60 bytes below the kernel ceiling!

Look at four more performance and reliability details in `startManagedPostgres` and `ensureServer`:
1. **`initdb --locale=C --no-sync`:** `--no-sync` tells `initdb` not to call `fsync()` on every newly initialized `pg_catalog` file in `base/1`, cutting `initdb` cold startup by ~60% (~180ms total on M-series Macs and Linux tmpfs).
2. **RAM-Speed `pgOpts` + `pg_ctl -w -t 30`:** Ephemeral test clusters never need power-loss crash recovery; `fsync=off`, `synchronous_commit=off`, `full_page_writes=off`, `wal_level=minimal`, and `max_wal_senders=0` keep all heap, index, and WAL writes in OS page cache without a single blocking disk flush. Meanwhile `pg_ctl -w -t 30 start` polls `pg_isready` internally until the postmaster accepts TCP connections on `127.0.0.1:${port}` (allocated via ephemeral `new ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))` in `allocateFreeLocalPort`, `lines 215-225`), dumping `pg.log` directly into the `Err` message if startup fails!
3. **Negative Caching of `"serverError"` (`PgTestServer.flix:527-557`):** If `initdb` or `pg_ctl` fails on test #1 (e.g. broken installation), `ensureServer` stores the error string under `"serverError"` in `reg` so the remaining 149 tests fail immediately in `0ms` instead of retrying 149 cluster startups!
4. **Dual-Mode JVM Shutdown Reaper (`registerShutdownCleanup`, `PgTestServer.flix:388-425`):** Installs a `Runtime.getRuntime().addShutdownHook` thread that first closes all `Postgres.Db` pools in `sharedDbs` (including every warm rollback pool!), and then:
   - If `isManaged == true`: closes `"adminConn"`, executes `pg_ctl -D <dataDir> -m immediate -w -t 10 stop` (`-m immediate` exits instantly without checkpointing dirty buffers to disk!), and recursively unlinks `/tmp/wpg-*` (`deleteTree`).
   - If `isManaged == false` (`TEST_DATABASE_URL`): iterates `templates.values()` (which records `weft_tpl_*`, `__shared_*`, and `__warm_*` database names!) and runs `dropDatabaseForce(info, tName)` so external CI or local Postgres servers never accumulate orphan test databases.

---

## 2. Template Cloning (`STRATEGY = FILE_COPY`) & Warm Lock-Free Rollback Pools

Look at the two-tier isolation architecture connecting `ensureTemplate`, `withClonedTemplateDb`, and `withRollbackSession` (`PgTestServer.flix:570-935`):

```mermaid
flowchart TD
    Boot["1. ensureTemplate(templateKey, setup)\nRuns migrations + seed rows ONCE into weft_tpl_*\nCloses pool + pg_terminate_backend for cloning"] --> TierA["Tier A: DbTest.withTemplatePostgres\nCREATE DATABASE weft_t_* (STRATEGY = FILE_COPY)\n(~15ms · Multi-conn SKIP LOCKED & isolation)"]
    Boot --> Pool["Tier B: Lock-Free Warm Clone Pool\nConcurrentLinkedQueue[PostgresDb] (weft_w_*)\nCaches dirty-only pg_sequences SQL in seqResets"]
    Pool -->|"queue.poll() warm DB\n(or clone on parallel miss)"| Sess["Jdbc.openRollbackSession\nBorrows 1 conn, autoCommit = false (depth = 1)\nApp txs -> SAVEPOINT _weft_sp_N · Stmts -> _weft_stmt"]
    Sess -->|"Test finishes (<2ms)"| Reset["Jdbc.closeRollbackSession\n1. conn.rollback() · 2. runSequenceResetOnConn (<0.3ms)\n3. queue.offer(db) (or evict if broken!)"]
```

### How `ensureTemplate` Prepares an Immutable Golden Database (`PgTestServer.flix:570-661`)

Read `sanitizeKey` and `ensureTemplate`:
1. **Collision-Proof Naming (`sanitizeKey`, `lines 570-583`):** Takes up to 18 sanitized alphanumeric chars of `templateKey`, appends the first 8 hex chars of `Crypto.sha256Hex(raw)`, and appends `currentPid()` → `"weft_tpl_${prefix}_${hash8}_${currentPid()}"` (always under PostgreSQL's 63-byte `NAMEDATALEN` identifier limit, while keeping concurrent `flix test` processes completely isolated!).
2. **Backend Termination Before Cloning (`lines 635-646`):** PostgreSQL refuses `CREATE DATABASE ... TEMPLATE tpl` with `ERROR: source database "..." is being accessed by other users` if even a single idle connection remains attached to `tplName`. After running `captureAssert(() -> setup(tplDb))`, `ensureTemplate` calls `Postgres.close(tplDb)` **and** `terminateDbSessions(info, tplName)` (`SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '...' AND pid <> pg_backend_pid()`). If `setup` threw a `Throwable` or failed an `Assert`, `ensureTemplate` immediately runs `dropDatabaseForce(info, tplName)` before unlocking so half-migrated templates can never poison subsequent tests!
3. **PG 15+ `STRATEGY = FILE_COPY` with PG 14 Fallback (`createDbFromTemplate`, `lines 361-365`):**
   ```flix
   def createDbFromTemplate(info: PgServerInfo, dbName: String, tplName: String): Result[String, Unit] \ IO =
       match execAdminSql(info, "CREATE DATABASE \"${dbName}\" WITH (TEMPLATE \"${tplName}\", STRATEGY = FILE_COPY)") {
           case Ok(()) => Ok(())
           case Err(_) => execAdminSql(info, "CREATE DATABASE \"${dbName}\" TEMPLATE \"${tplName}\"")
       }
   ```
   Why explicitly specify `STRATEGY = FILE_COPY` on PostgreSQL 15+? Because PostgreSQL 15 changed the default `CREATE DATABASE` strategy to `WAL_LOG`—which writes every copied block of every table and index into the WAL stream (great for physical streaming replication in production, wasteful overhead in an ephemeral single-node test cluster!). `STRATEGY = FILE_COPY` copies the directory files directly in OS page cache (with `fsync=off`, zero checkpoints block!), and if the developer's machine runs PostgreSQL 14 (which predates the `STRATEGY` option), the `Err(_)` branch falls back seamlessly to classic `TEMPLATE`!

### Why `ConcurrentLinkedQueue[PostgresDb]` Defeats Parallel `flix test` Races (`withRollbackSession`)

Look at `withRollbackSession` (`PgTestServer.flix:852-935`). Why couldn't we just open *one* shared database `weft_s_<pid>_1` and let 8 concurrent `@Test` threads each open an uncommitted transaction on their own connection from that database's pool?

Trace the two fatal concurrency collisions if two parallel tests share a single PostgreSQL database—even inside uncommitted transactions:
1. **Row-Lock & Unique-Index Blocking on Seed Data:** Suppose `setup` seeded Product `#1` (`stock = 5`). Test A runs `UPDATE products SET stock = stock - 1 WHERE id = 1` inside its uncommitted `RollbackSession`. In PostgreSQL, Test A now holds an **exclusive row lock on tuple `#1` until Test A finishes its entire 12-request HTTP journey and rolls back!** Meanwhile, Test B running concurrently on another thread executes `UPDATE products SET stock = stock - 1 WHERE id = 1`—and stalls waiting on Test A's transaction lock (or deadlocks if two products are updated in opposite order!). The exact same blocking occurs when two concurrent tests insert the same unique email `'alice@example.com'` into a `UNIQUE` index!
2. **Global Sequence Counter Contention & `setval` Races:** In PostgreSQL, `nextval('orders_id_seq')` is **non-transactional**—advancing immediately across all connections. If Test A and Test B share one database, Test A gets `order_id = 1` and Test B gets `order_id = 2` (breaking deterministic URL/JSON assertions)—and when Test A finishes and runs `setval('orders_id_seq', ...)`, it rewinds the live sequence right underneath Test B!

Now look at how `PgTestServer.withRollbackSession` (`lines 878-932`) solves both problems completely in ~25 lines using a per-template **`ConcurrentLinkedQueue[PostgresDb]`**:

```flix
let polled = queue.poll();
let db = if (not Objects.isNull(polled)) {
    polled
} else {
    let warmName = "weft_w_${currentPid()}_${nextSeq(reg)}";
    match createDbFromTemplate(info, warmName, tplName) {
        ...
        case Ok(()) =>
            let cfg = buildPgConfig(info, warmName, Int32.max(2, Int32.min(8, poolSize)));
            match Postgres.open(cfg) {
                ...
                case Ok(opened) =>
                    let sharedMap = getSharedDbsMap(reg);
                    let _ = sharedMap.put("__warm_${warmName}", opened);
                    let tplMap = getTemplatesMap(reg);
                    let _ = tplMap.put("__warm_${warmName}", warmName);
                    opened
            }
    }
};
```

Look at the beauty of this `poll()` → `openRollbackSession` → `f(db, session)` → `closeRollbackSession` → `queue.offer(db)` lifecycle:
- **Each active concurrent test worker owns an entire warm database exclusively for the ~1.8ms duration of its test!** Zero row-lock collisions on seed rows, zero `UNIQUE` index stalls across sibling tests, and 100% deterministic `id = 1` sequence values on every thread!
- **Bounded by actual CPU parallelism:** If 150 tests run across 6 worker threads, `queue.poll()` misses at most 6 times at the start of the suite (cloning `weft_w_<pid>_1` through `weft_w_<pid>_6` via `FILE_COPY`), and the remaining **144 tests hit `queue.poll()` in *O*(1) with zero `CREATE DATABASE` or `DROP DATABASE` calls!**
- Notice lines 895–898: every newly cloned `warmName` registers under `"__warm_${warmName}"` in *both* `sharedMap` (so `Postgres.close` closes its JDBC sockets on shutdown) and `tplMap` (so external `TEST_DATABASE_URL` runs drop `weft_w_*` cleanly on JVM exit).

### Verbatim Walkthrough: `<0.3ms` Dirty-Only `pg_sequences` Reset (`PgTestServer.flix:794-841`)

In PostgreSQL, `conn.rollback()` undoes every `INSERT`, `UPDATE`, and `DELETE` instantaneously by marking the outer transaction ID aborted in `pg_xact`. **However, PostgreSQL sequences never roll back.**

On a 58-table schema, executing 58 `ALTER SEQUENCE ... RESTART` statements after every test would take ~8–12ms of catalog locks—and worse, if your `setup` function seeded 3 users (`id = 1, 2, 3`), resetting `users_id_seq` to `1` instead of `(3, is_called = true)` would cause the first `INSERT INTO users` in your test to crash with `23505 duplicate key value violates unique constraint "users_pkey"`!

Read `buildSequenceResetSql` (`PgTestServer.flix:794-828`) and `runSequenceResetOnConn` (`lines 830-841`) verbatim:

```flix
def buildSequenceResetSql(db: PostgresDb): String \ IO = {
    let rowsRes = run {
        Db.querySql(
            "SELECT schemaname, sequencename, last_value " +
            "FROM pg_sequences WHERE schemaname = current_schema() ORDER BY sequencename"
        )
    } with Postgres.runWith(db)
      with DbError.runToResult;
    match rowsRes {
        case Err(_) => ""
        case Ok(rows) =>
            let tuples = List.filterMap(r -> {
                match (Row.getString("schemaname", r), Row.getString("sequencename", r)) {
                    case (Some(sch), Some(seq)) =>
                        let qname = "${quotePgIdent(sch)}.${quotePgIdent(seq)}";
                        let (baseVal, baseCalled) = match Row.getInt64("last_value", r) {
                            case Some(v) => (v, "true")
                            case None    => (1i64, "false")
                        };
                        Some("('${escapeSqlLit(qname)}', ${baseVal}::bigint, ${baseCalled})")
                    case _ => None
                }
            }, rows);
            if (List.isEmpty(tuples)) ""
            else {
                let valsList = String.intercalate(", ", tuples);
                "SELECT setval(v.qname::regclass, v.base_val, v.base_called) " +
                "FROM (VALUES ${valsList}) AS v(qname, base_val, base_called) " +
                "JOIN pg_sequences s " +
                "  ON ('\"' || replace(s.schemaname, '\"', '\"\"') || '\".\"' || replace(s.sequencename, '\"', '\"\"') || '\"') = v.qname " +
                "WHERE (s.last_value IS NOT NULL) <> v.base_called " +
                "   OR (s.last_value IS NOT NULL AND s.last_value <> v.base_val)"
            }
    }
}
```

Study the two PostgreSQL internals encoded in those 35 lines:
1. **Exact Seed-Offset Preservation (`baseVal`, `baseCalled`):** In PostgreSQL's `pg_sequences` view, a virgin sequence that has never had `nextval()` called reports `last_value IS NULL`—which corresponds in three-argument `setval(regclass, bigint, is_called)` to `setval(seq, 1, false)` (meaning the next `nextval()` will return `1`). A seeded sequence where 3 rows were inserted reports `last_value = 3`—which corresponds to `setval(seq, 3, true)` (meaning the next `nextval()` will return `4`). `buildSequenceResetSql` snapshots the exact post-`setup` state of every sequence once per `templateKey` and caches the compiled SQL string in `seqResets`!
2. **Dirty-Only Filtering in a Single Round-Trip:** Look at the `WHERE` predicate joining the inline `VALUES` table `v` against `pg_sequences s`:
   - If a virgin sequence (`base_called = false`) stayed untouched (`s.last_value IS NULL`), `(false <> false) OR (false AND ...)` is `false` → **`setval` is NOT called!**
   - If a seeded sequence (`base_val = 3, base_called = true`) stayed at `3`, `(true <> true) OR (true AND 3 <> 3)` is `false` → **`setval` is NOT called!**
   - Only the 1 or 2 sequences actually incremented during that test satisfy `WHERE` and invoke `setval`, executing over the already-checked-out connection inside `closeRollbackSession` (`afterRollback`) in **under `0.3` milliseconds**!

---

## 3. Inside `Jdbc.RollbackSession`: Savepoint Virtualization & `25P02` Shields (`Jdbc.flix:363-607`)

Now open [`src/Weft/Db/Jdbc.flix:363-607`](../src/Weft/Db/Jdbc.flix) to see how `RollbackSession` virtualizes transactions across multiple HTTP requests—and how it defeats PostgreSQL's infamous `SQLSTATE 25P02` poison state.

### 1. Anatomy of `RollbackSession` (`Jdbc.flix:363-420`)

```flix
pub enum RollbackSession {
    case RollbackSession(
        ConnectionPool,
        Connection,
        ReentrantLock,
        AtomicInteger,   // savepoint depth (starts at 1!)
        AtomicBoolean    // broken connection flag
    )
}
```

- **`openRollbackSession(pool)` (`lines 373-390`):** Borrows one physical `Connection` from `pool` and calls `beginSavepoint(conn, 0)` (which executes `conn.setAutoCommit(false)` and returns `Ok(1)`). If disabling auto-commit fails, it immediately calls `ConnectionPool.evict(pool, conn)`. Otherwise, `depthAtom` starts at **`1`**.
- **`closeRollbackSession(session, afterRollback)` (`lines 392-420`):** Acquires `lock`, rolls back depth `1` (`rollbackSavepoint(conn, 1, isBroken)` → `conn.rollback(); conn.setAutoCommit(true)`), runs `afterRollback(conn)` (our `<0.3ms` `runSequenceResetOnConn`!), and returns `conn` via `ConnectionPool.release(pool, conn)` **only if both rollback and `afterRollback` succeeded and `broken` is `false`**. On any socket fault or `Throwable`, it calls **`ConnectionPool.evict(pool, conn)`** so a damaged connection never re-enters the warm database's pool!

### 2. Defeating the PostgreSQL `SQLSTATE 25P02` Aborted-Transaction Trap (`runOnSessionStmt`)

Here is a subtle trap that breaks naive "just wrap the test in `BEGIN ... ROLLBACK`" implementations in PostgreSQL:

Suppose step 3 of your E2E test verifies that registering a duplicate email returns `409 Conflict`, and that endpoint runs `Insert.table("users") |> ... |> Insert.execute` *directly* (without an explicit `Db.transaction`).
- **In production (`autoCommit = true`):** Each standalone `INSERT` runs in its own implicit PostgreSQL transaction. When `23505 unique_violation` fires, `Middleware.dbErrorToHttpSafe` returns `409 Conflict`, and the connection is ready for the next query.
- **Inside `RollbackSession` (`autoCommit = false`, `depth == 1`):** You are *already* inside an open PostgreSQL transaction! In PostgreSQL, **any failed SQL statement inside an open transaction without a savepoint transitions the entire transaction block into `SQLSTATE 25P02` (`current transaction is aborted, commands ignored until end of transaction block`)**—causing step 4 (`GET /login`) to explode with `500 Internal Server Error`!

Read `runOnSessionStmt` (`Jdbc.flix:422-478`) verbatim to see how Weft makes `RollbackSession` 100% indistinguishable from `autoCommit = true` production behavior:

```flix
def runOnSessionStmt(
    conn: Connection,
    lock: ReentrantLock,
    depthAtom: AtomicInteger,
    brokenAtom: AtomicBoolean,
    action: Connection -> Result[(Kind, String), b] \ IO
): Result[(Kind, String), b] \ IO = {
    lock.lock();
    try {
        let depth = depthAtom.get();
        let res = if (depth == 1) {
            // Guard standalone statements at outer depth 1 with an implicit savepoint
            // so a constraint/query error never aborts the outer test transaction (PG 25P02).
            let spOk = try {
                execRaw(conn, "SAVEPOINT _weft_stmt");
                true
            } catch {
                case _: Throwable => false
            };
            let r = action(conn);
            if (spOk) {
                match r {
                    case Ok(_) =>
                        try { execRaw(conn, "RELEASE SAVEPOINT _weft_stmt") } catch { case _: Throwable => brokenAtom.set(true) }
                    case Err((Kind.ConnectionFailed, _)) =>
                        brokenAtom.set(true)
                    case Err(_) =>
                        try {
                            execRaw(conn, "ROLLBACK TO SAVEPOINT _weft_stmt");
                            execRaw(conn, "RELEASE SAVEPOINT _weft_stmt")
                        } catch {
                            case _: Throwable => brokenAtom.set(true)
                        }
                }
            } else {
                match r {
                    case Err((Kind.ConnectionFailed, _)) => brokenAtom.set(true)
                    case _ => ()
                }
            };
            r
        } else {
            let r = action(conn);
            match r {
                case Err((Kind.ConnectionFailed, _)) => brokenAtom.set(true)
                case _ => ()
            };
            r
        };
        lock.unlock();
        res
    } catch {
        case ex: Throwable =>
            lock.unlock();
            throw ex
    }
}
```

Trace both cases:
- **At `depth == 1` (standalone query outside `Db.transaction`):** `runOnSessionStmt` brackets `action(conn)` inside `SAVEPOINT _weft_stmt`. If `action` succeeds, `RELEASE SAVEPOINT _weft_stmt` pops the subtransaction. If `action` fails with a SQL constraint or syntax error (`Err(_)`), `ROLLBACK TO SAVEPOINT _weft_stmt` + `RELEASE SAVEPOINT _weft_stmt` clears `25P02` immediately while keeping every earlier request's writes intact at depth 1!
- **At `depth >= 2` (inside an explicit application `Db.transaction`):** `runOnSessionStmt` does **not** create `_weft_stmt`—Wait: why? **Because inside a real `Db.transaction` (`depth >= 2`), if statement 1 succeeds and statement 2 fails without an inner savepoint, PostgreSQL *should* require that `Db.transaction` (`_weft_sp_1`) to roll back as an atomic unit, matching production PostgreSQL semantics 1-for-1!**

### 3. Nested Savepoint Virtualization & Unhandled-Effect Leak Cleanup (`runOnRollbackSession`)

Now trace `runOnRollbackSession` (`Jdbc.flix:485-607`):
1. **Virtualizing `Db.transaction` (`lines 533-598`):**
   - `rawBeginTx`: increments `depth` `1 -> 2` via `beginSavepoint(conn, 1)`, issuing `SAVEPOINT _weft_sp_1` (and `2 -> 3` → `SAVEPOINT _weft_sp_2` for nested transactions!).
   - `rawCommitTx`: look at lines 558–560 (`if (d <= 1) Ok(()) else commitSavepoint(conn, d)`). Even if buggy code called `Db.commitTx()` directly without `Db.beginTx()`, **the `d <= 1` floor prevents application code from ever committing the outer depth-1 test transaction!** At `d >= 2`, `commitSavepoint` executes `RELEASE SAVEPOINT _weft_sp_${d - 1}` and decrements `depthAtom`.
   - `rawRollbackTx`: likewise floors at `if (d <= 1) ()`, issuing `ROLLBACK TO SAVEPOINT _weft_sp_${d - 1}; RELEASE SAVEPOINT _weft_sp_${d - 1}` for `d >= 2`.
2. **Scope-Exit Savepoint Unwinding (`cleanupLeakedSavepoints`, `lines 494-513`, `600-606`):**
   Records `entryDepth = Int32.max(1, depthAtom.get())` upon entering `Postgres.runOnRollbackSession(session, f)` and executes `cleanupLeakedSavepoints()` *outside* `run { f() } with handler Db` (and inside `catch (ex: Throwable)`). If an unhandled custom effect or `RuntimeException` inside request #5 jumped out of an open `Db.transaction`, `cleanupLeakedSavepoints` automatically rolls back every savepoint down to `entryDepth` (`1`) so request #6 does not inherit a leaked savepoint depth!

---

## 4. `Weft.DbTest`: SQLite WAL, Two-Way Schema Assertions & Outbox Draining (`DbTest.flix`)

Open [`src/Weft/DbTest.flix`](../src/Weft/DbTest.flix) (`371` lines) to see the developer-facing harnesses built atop `Sqlite` and `PgTestServer`:

1. **Exception- & `Assert`-Safe Pooled SQLite WAL (`DbTest.withTempWalDb`, `DbTest.flix:35-75`):**
   Creates `${java.io.tmpdir}/${prefix}-${System.nanoTime()}.db` with `readPoolSize` parallel WAL readers, intercepts `Assert` failures (`Err(msg)`) *and* `Throwable`s (`Err(ex)`), **always closes `Sqlite.close(db)` and deletes `.db`, `.db-wal`, and `.db-shm` (`cleanupSqliteFiles`) first**, and then re-raises the failure—while forwarding passing `Assert.assert(true, msg)` calls outward (line 56!) so `Behavior.withRecording` still captures every story stage and assertion!
2. **Live Two-Way Schema Drift Guards (`DbTest.flix:108-164`):**
   - `DbTest.assertSchema(tables)` & `DbTest.assertSchemaStrict(tables)`: verifies every `TableDef` against the live SQLite or PostgreSQL catalog (ignoring `sqlite_*` and `_weft_*` internal tables in strict two-way mode so an undocumented extra column or stray migration table fails CI immediately).
   - `DbTest.assertNoSchemaDiff(tables, indexes, ignoreTables)` & `assertNoSpecDiff(specs, ignoreTables)`: runs `Schema.diff`, and if drift exists, fails `Assert` with **both** `Schema.formatDiffReport(d)` **and** a ready-to-paste `Migration.makeReversible(...)` snippet generated by `Schema.renderDiffMigrationFlix`!
3. **Synchronous Zero-Sleep Outbox Draining (`DbTest.flix:180-231`, `318-370`):**
   `DbTest.drainJobsRecording` / `drainJobsRecordingWith` (SQLite) and `DbTest.drainJobsRecordingPostgres` / `drainJobsRecordingPostgresWith` (PostgreSQL) wire `JobWorker.drain` over `HttpClient.runRecording` (returning a synthetic `200 OK` `{"ok":true}`) and `Mailer.runRecording`, returning `(List[Email], List[ClientRequest])` deterministically in `<1ms` with zero `Thread.sleep` flakiness.

> [!WARNING]
> **`RollbackSession` Transaction Visibility When Draining Outbox Jobs!**
> Notice how `DbTest.drainJobsRecordingPostgres(db, reg)` (`DbTest.flix:318-339`) discharges `Db` using `with Postgres.runWith(db)`—which borrows a **separate** pooled connection from `db`!
> - Inside `DbTest.withTemplatePostgres` (where each HTTP request committed real transactions to `db`), `drainJobsRecordingPostgres(db, reg)` sees every enqueued `_weft_jobs` row immediately.
> - Inside `DbTest.withPostgresRollbackSession(tplKey, setup, (db, session) -> ...)`, however, your HTTP request's enqueued `_weft_jobs` rows live inside **`session`'s uncommitted outer transaction**! A separate connection borrowed from `db` via `Postgres.runWith(db)` cannot see uncommitted rows under PostgreSQL `READ COMMITTED`!
> - Therefore, inside `withPostgresRollbackSession`, always run `JobWorker.drain` under **`with Postgres.runOnRollbackSession(session)`** so the worker claims and executes outbox jobs on the exact same pinned `RollbackSession`!

---

## 5. Choosing the Right `DbTest` Harness & Mainstream Comparison

| Test Scenario | Recommended Harness in `Weft.DbTest` | Per-Test Cost | Why |
|---|---|---|---|
| **Fast single-dialect SQL / Store / HTTP E2E** | `DbTest.withTempWalDb("app", 4, db -> ...)` or `withMigratedSqlite` | `~0.8ms` | Zero external binary; exercises real SQLite WAL dual-pool routing (`PRAGMA query_only = ON`) and FK/UNIQUE constraints. |
| **PostgreSQL multi-request HTTP E2E journey** | `DbTest.withPostgresRollbackSession(tplKey, setup, (db, sess) -> ...)` | `~1.8ms` | Lock-free warm clone pool + savepoint virtualization + `SAVEPOINT _weft_stmt` `25P02` shields + `<0.3ms` dirty `pg_sequences` reset. |
| **Multi-connection Postgres concurrency (`FOR UPDATE SKIP LOCKED`, advisory locks, isolation)** | `DbTest.withTemplatePostgres(tplKey, 4, setup, db -> ...)` | `~15ms` | `STRATEGY = FILE_COPY` gives a dedicated multi-connection Postgres database where real `COMMIT`s are visible across racing worker virtual threads! |

Compare Weft's PostgreSQL verification architecture against mainstream database test harnesses:

| Dimension | Java / Spring Boot + Testcontainers | Rails RSpec `use_transactional_fixtures` | Rust `#[sqlx::test]` | Elixir `Ecto.Adapters.SQL.Sandbox` | **Weft (`PgTestServer` + `DbTest`)** |
|---|---|---|---|---|---|
| **Docker Required Locally?** | Yes (2–5s container boot) | Manual `brew services` / Docker | Manual `DATABASE_URL` | Manual `mix ecto.create` | **Zero Docker—auto-discovers local `initdb`/`pg_ctl` (`fsync=off`) OR uses `TEST_DATABASE_URL`** |
| **Parallel Test Safety** | Heavy (multiple containers or sequential `TRUNCATE`) | Parallel workers require separate `test_1..N` DB setup | Clones DB per test (~20–40ms every test) | Shared sandbox hits row-lock & sequence drift across async tests | **Lock-free `ConcurrentLinkedQueue` warm DB clones—zero row-lock collisions & deterministic `id = 1`!** |
| **`SQLSTATE 25P02` Constraint Safety** | Real auto-commit (slow `TRUNCATE` cleanup) | Crashes outer tx unless `requires_new: true` added in app code! | Real auto-commit (DB dropped per test) | Crashes sandbox tx on unhandled constraint error | **Automatic `SAVEPOINT _weft_stmt` at `depth == 1` keeps outer rollback session healthy!** |
| **Sequence Reset Cost (58 Tables)** | `TRUNCATE ... RESTART IDENTITY` (~90–250ms) | Sequences NOT reset on rollback (IDs drift!) | Fresh DB clone (~20–40ms) | Sequences NOT reset on rollback (IDs drift!) | **`<0.3ms` single-query dirty-only `pg_sequences` `setval` preserving seed offsets!** |

Next, Chapter 19 opens two more major engineering subsystems: how `Weft.Admin` builds a full 11-module heterogeneous operator console in a language with zero existential types or reflection, and how `Weft.Tracing`, `Weft.Metrics`, and `Weft.Health` provide zero-touch production observability.

---

[← Previous: Chapter 17](17-living-behaviors-pure-bridge-and-contract-fuzz.md) · [Table of Contents](README.md) · [Next: Chapter 19 →](19-existential-free-admin-tracing-metrics-health.md)
