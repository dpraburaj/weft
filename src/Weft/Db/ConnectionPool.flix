pub mod Weft.Db.ConnectionPool {
    use Weft.Db.ConnectionPool
    use Util.Json
    use Util.Json.Json.{JBool, JObject}
    use Util.Json.ToJson
    use Weft.Db.ConnectionPool.PoolConfig
    use Weft.Db.ConnectionPool.PoolStats
    use Weft.DbError.Kind

    import java.util.Objects
    import java.lang.Exception
    import java.lang.InterruptedException
    import java.lang.{Long => JLong}
    import java.lang.System
    import java.lang.Thread
    import java.lang.Throwable
    import java.sql.Connection
    import java.util.concurrent.ConcurrentHashMap
    import java.util.concurrent.LinkedBlockingDeque
    import java.util.concurrent.Semaphore
    import java.util.concurrent.TimeUnit
    import java.util.concurrent.atomic.AtomicBoolean
    import java.util.concurrent.atomic.AtomicInteger
    import java.util.concurrent.atomic.AtomicLong

    ///
    /// Bounded, thread-safe, virtual-thread-friendly JDBC connection pool.
    ///
    /// Shared across `Weft.Db.Postgres` (full read/write pool) and `Weft.Db.Sqlite`
    /// (concurrent WAL reader pool), or any custom JDBC driver.
    ///
    pub enum ConnectionPool {
        case ConnectionPool({
            config       = PoolConfig,
            factory      = Unit -> Result[String, Connection] \ IO,
            permits      = Semaphore,
            idle         = LinkedBlockingDeque[PooledConn],
            activeMeta   = ConcurrentHashMap[Connection, JLong],
            closed       = AtomicBoolean,
            activeCount  = AtomicInteger,
            totalCreated = AtomicLong
        })
    }

    ///
    /// Configuration for a bounded JDBC `Weft.Db.ConnectionPool`.
    ///
    pub enum PoolConfig {
        case PoolConfig({
            maxConnections       = Int32,
            minIdle              = Int32,
            acquireTimeoutMs     = Int64,
            validationTimeoutSec = Int32,
            validationIntervalMs = Int64,
            idleTimeoutMs        = Int64,
            maxLifetimeMs        = Int64
        })
    }

    instance Eq[PoolConfig] {
        pub def eq(a: PoolConfig, b: PoolConfig): Bool =
            let PoolConfig.PoolConfig(x) = a;
            let PoolConfig.PoolConfig(y) = b;
            x#maxConnections == y#maxConnections and
            x#minIdle == y#minIdle and
            x#acquireTimeoutMs == y#acquireTimeoutMs and
            x#validationTimeoutSec == y#validationTimeoutSec and
            x#validationIntervalMs == y#validationIntervalMs and
            x#idleTimeoutMs == y#idleTimeoutMs and
            x#maxLifetimeMs == y#maxLifetimeMs
    }

    ///
    /// Point-in-time snapshot of a `Weft.Db.ConnectionPool`'s utilization and lifecycle.
    ///
    pub enum PoolStats {
        case PoolStats({
            maxConnections    = Int32,
            activeConnections = Int32,
            idleConnections   = Int32,
            totalCreated      = Int64,
            closed            = Bool
        })
    }

    instance Eq[PoolStats] {
        pub def eq(a: PoolStats, b: PoolStats): Bool =
            let PoolStats.PoolStats(x) = a;
            let PoolStats.PoolStats(y) = b;
            x#maxConnections == y#maxConnections and
            x#activeConnections == y#activeConnections and
            x#idleConnections == y#idleConnections and
            x#totalCreated == y#totalCreated and
            x#closed == y#closed
    }

    // --- PoolConfig Constructors, Accessors & Builders ---

    ///
    /// Default pool settings:
    /// - up to 10 connections, 2 pre-warmed idle connections
    /// - 5s acquire timeout
    /// - 2s liveness validation timeout, checked only after 30s idle (`validationIntervalMs`)
    /// - 10m idle eviction (`idleTimeoutMs`), 30m max connection lifetime (`maxLifetimeMs`)
    ///
    pub def defaultConfig(): PoolConfig =
        PoolConfig.PoolConfig({
            maxConnections       = 10,
            minIdle              = 2,
            acquireTimeoutMs     = 5000i64,
            validationTimeoutSec = 2,
            validationIntervalMs = 30000i64,
            idleTimeoutMs        = 600000i64,
            maxLifetimeMs        = 1800000i64
        })

    pub def config(maxConns: Int32): PoolConfig =
        let safeMax = Int32.max(1, maxConns);
        defaultConfig()
            |> withMaxConnections(safeMax)
            |> withMinIdle(Int32.min(2, safeMax))

    pub def maxConnections(cfg: PoolConfig): Int32       = let PoolConfig.PoolConfig(r) = cfg; r#maxConnections
    pub def minIdle(cfg: PoolConfig): Int32              = let PoolConfig.PoolConfig(r) = cfg; r#minIdle
    pub def acquireTimeoutMs(cfg: PoolConfig): Int64     = let PoolConfig.PoolConfig(r) = cfg; r#acquireTimeoutMs
    pub def validationTimeoutSec(cfg: PoolConfig): Int32 = let PoolConfig.PoolConfig(r) = cfg; r#validationTimeoutSec
    pub def validationIntervalMs(cfg: PoolConfig): Int64 = let PoolConfig.PoolConfig(r) = cfg; r#validationIntervalMs
    pub def idleTimeoutMs(cfg: PoolConfig): Int64        = let PoolConfig.PoolConfig(r) = cfg; r#idleTimeoutMs
    pub def maxLifetimeMs(cfg: PoolConfig): Int64        = let PoolConfig.PoolConfig(r) = cfg; r#maxLifetimeMs

    pub def withMaxConnections(n: Int32, cfg: PoolConfig): PoolConfig =
        let PoolConfig.PoolConfig(r) = cfg;
        let safeMax = Int32.max(1, n);
        PoolConfig.PoolConfig({
            maxConnections = safeMax,
            minIdle        = Int32.min(r#minIdle, safeMax)
            | r
        })

    pub def withMinIdle(n: Int32, cfg: PoolConfig): PoolConfig =
        let PoolConfig.PoolConfig(r) = cfg;
        let safeMin = Int32.max(0, Int32.min(n, r#maxConnections));
        PoolConfig.PoolConfig({ minIdle = safeMin | r })

    pub def withAcquireTimeoutMs(ms: Int64, cfg: PoolConfig): PoolConfig =
        let PoolConfig.PoolConfig(r) = cfg;
        PoolConfig.PoolConfig({ acquireTimeoutMs = Int64.max(1i64, ms) | r })

    pub def withValidationTimeoutSec(secs: Int32, cfg: PoolConfig): PoolConfig =
        let PoolConfig.PoolConfig(r) = cfg;
        PoolConfig.PoolConfig({ validationTimeoutSec = Int32.max(0, secs) | r })

    ///
    /// Minimum idle duration (ms) before running `Connection.isValid` on borrow (default 30s).
    /// Avoids paying a network validation round-trip on every hot-path query. Set `0i64` to validate always.
    ///
    pub def withValidationIntervalMs(ms: Int64, cfg: PoolConfig): PoolConfig =
        let PoolConfig.PoolConfig(r) = cfg;
        PoolConfig.PoolConfig({ validationIntervalMs = Int64.max(0i64, ms) | r })

    ///
    /// Maximum time (ms) a connection may sit idle before eviction (default 10m; `0i64` disables).
    ///
    pub def withIdleTimeoutMs(ms: Int64, cfg: PoolConfig): PoolConfig =
        let PoolConfig.PoolConfig(r) = cfg;
        PoolConfig.PoolConfig({ idleTimeoutMs = Int64.max(0i64, ms) | r })

    ///
    /// Maximum total lifetime (ms) of any pooled connection before retirement (default 30m; `0i64` disables).
    ///
    pub def withMaxLifetimeMs(ms: Int64, cfg: PoolConfig): PoolConfig =
        let PoolConfig.PoolConfig(r) = cfg;
        PoolConfig.PoolConfig({ maxLifetimeMs = Int64.max(0i64, ms) | r })

    // --- PoolStats Constructor, Accessors & Serialization ---

    pub def makeStats(
        maxConns: Int32,
        activeConns: Int32,
        idleConns: Int32,
        totalCreated: Int64,
        closed: Bool
    ): PoolStats =
        PoolStats.PoolStats({
            maxConnections    = maxConns,
            activeConnections = activeConns,
            idleConnections   = idleConns,
            totalCreated      = totalCreated,
            closed            = closed
        })

    pub def statsMaxConnections(s: PoolStats): Int32 = let PoolStats.PoolStats(r) = s; r#maxConnections
    pub def activeConnections(s: PoolStats): Int32   = let PoolStats.PoolStats(r) = s; r#activeConnections
    pub def idleConnections(s: PoolStats): Int32     = let PoolStats.PoolStats(r) = s; r#idleConnections
    pub def totalCreated(s: PoolStats): Int64        = let PoolStats.PoolStats(r) = s; r#totalCreated
    pub def isClosed(s: PoolStats): Bool             = let PoolStats.PoolStats(r) = s; r#closed

    pub def statsToJson(s: PoolStats): Json =
        JObject(Map#{
            "maxConnections"    => ToJson.toJson(statsMaxConnections(s)),
            "activeConnections" => ToJson.toJson(activeConnections(s)),
            "idleConnections"   => ToJson.toJson(idleConnections(s)),
            "totalCreated"      => ToJson.toJson(totalCreated(s)),
            "closed"            => JBool(isClosed(s))
        })

    enum PooledConn {
        case PooledConn(Connection, Int64, Int64)
    }

    ///
    /// Opens a new `ConnectionPool`, pre-warming `minIdle(cfg)` connections
    /// so configuration or connectivity errors fail fast at startup.
    ///
    pub def open(
        cfg: PoolConfig,
        factory: Unit -> Result[String, Connection] \ IO
    ): Result[String, ConnectionPool] \ IO = {
        let maxConns = maxConnections(cfg);
        let minIdleCount = minIdle(cfg);
        let pool = ConnectionPool.ConnectionPool({
            config       = cfg,
            factory      = factory,
            permits      = new Semaphore(maxConns, true),
            idle         = new LinkedBlockingDeque(),
            activeMeta   = new ConcurrentHashMap(),
            closed       = new AtomicBoolean(false),
            activeCount  = new AtomicInteger(0),
            totalCreated = new AtomicLong(0i64)
        });
        match prewarm(minIdleCount, pool) {
            case Ok(()) => Ok(pool)
            case Err(msg) =>
                close(pool);
                Err(msg)
        }
    }

    def prewarm(remaining: Int32, pool: ConnectionPool): Result[String, Unit] \ IO =
        if (remaining <= 0)
            Ok(())
        else {
            let ConnectionPool.ConnectionPool(p) = pool;
            let openRes = try {
                (p#factory)()
            } catch {
                case ex: Throwable =>
                    close(pool);
                    throw ex
            };
            match openRes {
                case Err(msg) => Err(msg)
                case Ok(conn) =>
                    let now = System.currentTimeMillis();
                    let _ = p#totalCreated.incrementAndGet();
                    let _ = p#idle.offerFirst(PooledConn.PooledConn(conn, now, now));
                    prewarm(remaining - 1, pool)
            }
        }

    ///
    /// Borrows a healthy `java.sql.Connection` from `pool`, blocking the current virtual
    /// thread for up to `acquireTimeoutMs` if all permits are currently active.
    ///
    pub def borrow(pool: ConnectionPool): Result[(Kind, String), Connection] \ IO = {
        let ConnectionPool.ConnectionPool(p) = pool;
        if (p#closed.get())
            Err((Kind.ConnectionFailed, "Database connection pool is closed"))
        else {
            let timeoutMs = acquireTimeoutMs(p#config);
            let deadlineNanos = System.nanoTime() + Int64.max(0i64, timeoutMs) * 1000000i64;
            let acquireRes = try {
                Ok(p#permits.tryAcquire(timeoutMs, TimeUnit.MILLISECONDS))
            } catch {
                case _: InterruptedException =>
                    Thread.currentThread().interrupt();
                    Err("Interrupted while waiting for a database connection")
            };
            match acquireRes {
                case Err(intMsg) =>
                    Err((Kind.ConnectionFailed, intMsg))
                case Ok(false) =>
                    Err((Kind.ConnectionFailed, "Timed out waiting for a database connection after ${timeoutMs}ms"))
                case Ok(true) =>
                    if (p#closed.get()) {
                        p#permits.release();
                        Err((Kind.ConnectionFailed, "Database connection pool is closed"))
                    } else {
                        try {
                            let now = System.currentTimeMillis();
                            evictExpiredTail(p#config, now, p#idle);
                            match pollValidIdle(p#config, now, deadlineNanos, p#idle) {
                                case IdlePoll.Found(conn, createdAtMs) =>
                                    if (p#closed.get()) {
                                        safeClose(conn);
                                        p#permits.release();
                                        Err((Kind.ConnectionFailed, "Database connection pool is closed"))
                                    } else {
                                        let _ = p#activeMeta.put(conn, JLong.valueOf(createdAtMs));
                                        let _ = p#activeCount.incrementAndGet();
                                        Ok(conn)
                                    }
                                case IdlePoll.DeadlineExceeded =>
                                    p#permits.release();
                                    Err((Kind.ConnectionFailed, "Timed out validating idle database connections after ${timeoutMs}ms"))
                                case IdlePoll.Empty =>
                                    match (p#factory)() {
                                        case Ok(conn) =>
                                            if (p#closed.get()) {
                                                safeClose(conn);
                                                p#permits.release();
                                                Err((Kind.ConnectionFailed, "Database connection pool is closed"))
                                            } else {
                                                let createdAt = System.currentTimeMillis();
                                                let _ = p#activeMeta.put(conn, JLong.valueOf(createdAt));
                                                let _ = p#totalCreated.incrementAndGet();
                                                let _ = p#activeCount.incrementAndGet();
                                                Ok(conn)
                                            }
                                        case Err(msg) =>
                                            p#permits.release();
                                            Err((Kind.ConnectionFailed, msg))
                                    }
                            }
                        } catch {
                            case ex: Throwable =>
                                p#permits.release();
                                throw ex
                        }
                    }
            }
        }
    }

    ///
    /// Returns a healthy `conn` back to `pool` (or closes it if broken/closed/non-autocommit/past maxLifetime)
    /// and releases its semaphore permit. Idempotent if called more than once for the same checkout.
    ///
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

    ///
    /// Permanently closes a broken `conn` without returning it to the idle queue,
    /// releasing its permit so future callers can open a fresh replacement.
    /// Idempotent if called more than once for the same checkout.
    ///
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

    ///
    /// Borrows a connection, executes `f`, and guarantees the connection is returned
    /// (or evicted on `ConnectionFailed` / exception / `Throwable`) before returning.
    ///
    pub def withConnection(
        pool: ConnectionPool,
        f: Connection -> Result[(Kind, String), a] \ IO
    ): Result[(Kind, String), a] \ IO =
        match borrow(pool) {
            case Err(e) => Err(e)
            case Ok(conn) =>
                try {
                    let res = f(conn);
                    match res {
                        case Err((Kind.ConnectionFailed, _)) => evict(pool, conn)
                        case _                               => release(pool, conn)
                    };
                    res
                } catch {
                    case ex: Exception =>
                        evict(pool, conn);
                        let rawMsg = ex.getMessage();
                        Err((Kind.QueryFailed, if (Objects.isNull(rawMsg)) "Database operation failed" else rawMsg))
                    case ex: Throwable =>
                        evict(pool, conn);
                        throw ex
                }
        }

    ///
    /// Returns a live snapshot of pool utilization metrics.
    ///
    pub def stats(pool: ConnectionPool): PoolStats \ IO = {
        let ConnectionPool.ConnectionPool(p) = pool;
        makeStats(
            maxConnections(p#config),
            p#activeCount.get(),
            p#idle.size(),
            p#totalCreated.get(),
            p#closed.get()
        )
    }

    ///
    /// Marks the pool closed and closes all currently idle connections.
    /// Any currently borrowed connections will be closed automatically upon `release`.
    ///
    pub def close(pool: ConnectionPool): Unit \ IO = {
        let ConnectionPool.ConnectionPool(p) = pool;
        p#closed.set(true);
        drainAndClose(p#idle)
    }

    // --- Internal Helpers ---

    enum IdlePoll {
        case Found(Connection, Int64)
        case Empty
        case DeadlineExceeded
    }

    def isExpiredIdle(cfg: PoolConfig, nowMs: Int64, createdAtMs: Int64, lastUsedAtMs: Int64): Bool = {
        let maxLife = maxLifetimeMs(cfg);
        let idleTimeout = idleTimeoutMs(cfg);
        let pastMaxLife = maxLife > 0i64 and (nowMs - createdAtMs) >= maxLife;
        let pastIdle = idleTimeout > 0i64 and (nowMs - lastUsedAtMs) >= idleTimeout;
        pastMaxLife or pastIdle
    }

    def evictExpiredTail(
        cfg: PoolConfig,
        nowMs: Int64,
        deque: LinkedBlockingDeque[PooledConn]
    ): Unit \ IO = {
        let tail = deque.peekLast();
        if (Objects.isNull(tail)) {
            ()
        } else {
            let PooledConn.PooledConn(_, createdAtMs, lastUsedAtMs) = tail;
            if (isExpiredIdle(cfg, nowMs, createdAtMs, lastUsedAtMs)) {
                let removed = deque.pollLast();
                if (not Objects.isNull(removed)) {
                    let PooledConn.PooledConn(conn, rCreated, rLastUsed) = removed;
                    if (isExpiredIdle(cfg, nowMs, rCreated, rLastUsed)) {
                        safeClose(conn);
                        evictExpiredTail(cfg, nowMs, deque)
                    } else {
                        let offered = deque.offerLast(removed);
                        if (not offered) safeClose(conn) else ()
                    }
                } else ()
            } else ()
        }
    }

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

    def isHealthy(validationSecs: Int32, conn: Connection): Bool \ IO =
        try {
            if (conn.isClosed())
                false
            else if (validationSecs > 0)
                conn.isValid(validationSecs)
            else
                true
        } catch {
            case _: Throwable => false
        }

    def drainAndClose(deque: LinkedBlockingDeque[PooledConn]): Unit \ IO = {
        let entry = deque.pollFirst();
        if (Objects.isNull(entry))
            ()
        else {
            let PooledConn.PooledConn(conn, _, _) = entry;
            safeClose(conn);
            drainAndClose(deque)
        }
    }

    def safeClose(conn: Connection): Unit \ IO =
        try {
            if (not conn.isClosed()) conn.close() else ()
        } catch {
            case _: Throwable => ()
        }

}
