pub mod Weft.Db.Sqlite {
    use Weft.Db.ConnectionPool
    use Weft.Db.ConnectionPool.PoolStats
    use Weft.Db.Jdbc
    use Weft.Db.Sqlite.Config
    use Weft.Db.Sqlite.Db
    use Weft.DbError
    use Weft.DbError.Kind
    use Weft.Sql.Dialect

    import java.util.Objects
    import java.lang.Exception
    import java.lang.Throwable
    import java.sql.Connection
    import java.sql.SQLException
    import java.util.Properties
    import java.util.concurrent.atomic.AtomicInteger
    import java.util.concurrent.locks.ReentrantLock
    import org.sqlite.JDBC

    ///
    /// Thread-safe handle to a SQLite database with:
    /// - a dedicated writer connection guarded by `ReentrantLock` (with nested savepoint tracking)
    /// - an optional concurrent WAL read-only `ConnectionPool` so concurrent virtual threads
    ///   execute `SELECT` queries in parallel without contending on the writer lock!
    ///
    pub enum Db {
        case Db(ReentrantLock, Connection, AtomicInteger, Option[ConnectionPool])
    }

    ///
    /// Configuration for opening a SQLite database connection (with optional concurrent
    /// WAL reader connection pool for file-backed databases).
    ///
    pub enum Config {
        case Config({
            jdbcUrl       = String,
            walMode       = Bool,
            foreignKeys   = Bool,
            busyTimeoutMs = Int32,
            readPoolSize  = Int32
        })
    }

    // --- Configuration Constructors, Accessors & Builders ---

    ///
    /// Configures an in-memory SQLite database (`jdbc:sqlite::memory:`).
    /// Uses a single shared connection (`readPoolSize = 0`) because `:memory:` databases
    /// are scoped per connection. Ideal for fast, isolated integration tests.
    ///
    pub def inMemoryConfig(): Config =
        Config.Config({
            jdbcUrl       = "jdbc:sqlite::memory:",
            walMode       = false,
            foreignKeys   = true,
            busyTimeoutMs = 5000,
            readPoolSize  = 0
        })

    ///
    /// Configures a persistent file-backed SQLite database (`jdbc:sqlite:<path>`),
    /// with WAL mode, foreign keys, and a 4-connection concurrent WAL reader pool enabled by default.
    ///
    pub def fileConfig(path: String): Config =
        Config.Config({
            jdbcUrl       = "jdbc:sqlite:${path}",
            walMode       = true,
            foreignKeys   = true,
            busyTimeoutMs = 5000,
            readPoolSize  = 4
        })

    pub def jdbcUrl(cfg: Config): String     = let Config.Config(r) = cfg; r#jdbcUrl
    pub def walMode(cfg: Config): Bool       = let Config.Config(r) = cfg; r#walMode
    pub def foreignKeys(cfg: Config): Bool   = let Config.Config(r) = cfg; r#foreignKeys
    pub def busyTimeoutMs(cfg: Config): Int32 = let Config.Config(r) = cfg; r#busyTimeoutMs
    pub def readPoolSize(cfg: Config): Int32 = let Config.Config(r) = cfg; r#readPoolSize

    pub def withWalMode(enabled: Bool, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ walMode = enabled | r })

    pub def withForeignKeys(enabled: Bool, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ foreignKeys = enabled | r })

    pub def withBusyTimeoutMs(ms: Int32, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ busyTimeoutMs = ms | r })

    ///
    /// Sets the number of concurrent read-only WAL connections (`0` disables the reader pool
    /// and routes all reads through the writer connection).
    ///
    pub def withReadPoolSize(n: Int32, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ readPoolSize = Int32.max(0, n) | r })

    ///
    /// Opens a SQLite database connection and applies configured PRAGMAs
    /// (`foreign_keys`, `busy_timeout`, and optionally `journal_mode = WAL`).
    ///
    /// For file-backed WAL databases with `readPoolSize > 0`, also opens a concurrent
    /// read-only `ConnectionPool` (`PRAGMA query_only = ON`) so concurrent virtual threads
    /// run `SELECT` queries in parallel without blocking on the writer lock.
    ///
    def isMemoryOrTempUrl(jdbcUrl: String): Bool = {
        let low = String.toLowerCase(String.trim(jdbcUrl));
        low == "jdbc:sqlite:" or
        String.contains({substr = ":memory:"}, low) or
        String.contains({substr = "mode=memory"}, low)
    }

    pub def open(cfg: Config): Result[String, Db] \ IO = {
        let Config.Config(c) = cfg;
        let isMemory = isMemoryOrTempUrl(c#jdbcUrl);
        let wantWal = c#walMode and not isMemory;
        match openRawConnection(c#jdbcUrl, c#foreignKeys, c#busyTimeoutMs, wantWal, false) {
            case Err(msg) => Err(msg)
            case Ok((writerConn, walActive)) =>
                if (walActive and c#readPoolSize > 0 and not isMemory) {
                    let poolCfg = ConnectionPool.config(c#readPoolSize)
                        |> ConnectionPool.withMinIdle(Int32.min(2, c#readPoolSize))
                        |> ConnectionPool.withValidationTimeoutSec(0);
                    match ConnectionPool.open(poolCfg, () ->
                        Result.map(fst, openRawConnection(c#jdbcUrl, c#foreignKeys, c#busyTimeoutMs, false, true))
                    ) {
                        case Ok(readerPool) =>
                            Ok(Db.Db(new ReentrantLock(), writerConn, new AtomicInteger(0), Some(readerPool)))
                        case Err(poolErr) =>
                            Jdbc.safeClose(checked_cast(writerConn));
                            Err("Failed to initialize SQLite WAL reader pool: ${poolErr}")
                    }
                } else {
                    Ok(Db.Db(new ReentrantLock(), writerConn, new AtomicInteger(0), None))
                }
        }
    }

    ///
    /// Opens a SQLite database with `cfg`, passes it to `f`, and guarantees `close(db)`
    /// even if `f` throws a JVM `Throwable` (such as an `AssertionError`).
    ///
    pub def withOpen(cfg: Config, f: Db -> a \ ef): Result[String, a] \ (ef + IO) =
        match open(cfg) {
            case Err(msg) => Err(msg)
            case Ok(db) =>
                let res = try {
                    f(db)
                } catch {
                    case ex: Throwable =>
                        close(db);
                        throw ex
                };
                close(db);
                Ok(res)
        }

    ///
    /// Opens a fresh in-memory SQLite database (`Sqlite.inMemoryConfig()`), passes it to `f`,
    /// and guarantees `close(db)` on exit or error. Ideal for integration tests.
    ///
    pub def withInMemory(f: Db -> a \ ef): Result[String, a] \ (ef + IO) =
        withOpen(inMemoryConfig(), f)

    ///
    /// Closes the SQLite writer connection and any WAL reader connection pool.
    ///
    pub def close(db: Db): Unit \ IO = {
        let Db.Db(lock, conn, _, readerPoolOpt) = db;
        match readerPoolOpt {
            case Some(rp) => ConnectionPool.close(rp)
            case None     => ()
        };
        lock.lock();
        try {
            if (not conn.isClosed()) {
                conn.close()
            } else ();
            lock.unlock()
        } catch {
            case _: Exception => lock.unlock()
            case ex: Throwable =>
                lock.unlock();
                throw ex
        }
    }

    ///
    /// Returns live statistics for the WAL concurrent reader pool, if enabled.
    ///
    pub def readerPoolStats(db: Db): Option[PoolStats] \ IO = {
        let Db.Db(_, _, _, readerPoolOpt) = db;
        Option.map(ConnectionPool.stats, readerPoolOpt)
    }

    ///
    /// Executes a lightweight `SELECT 1` liveness check against `db`.
    ///
    pub def ping(db: Db): Result[String, Unit] \ IO = {
        let res = run {
            Weft.Db.ping()
        } with runWith(db)
          with DbError.runToResult;
        Result.mapErr(snd, res)
    }

    ///
    /// Opens a SQLite database, executes `f` with the `Weft.Db` effect handled by SQLite,
    /// and ensures connections are closed afterward (even on `DbError`).
    ///
    pub def withDb(cfg: Config, f: Unit -> a \ ef): Result[String, a] \ (ef - Weft.Db) + {DbError, IO} =
        match open(cfg) {
            case Err(msg) => Err(msg)
            case Ok(db) =>
                let res = try {
                    run {
                        Ok(runWith(db, f))
                    } with handler DbError {
                        def raise(kind, msg, _k) = {
                            close(db);
                            DbError.raise(kind, msg)
                        }
                    }
                } catch {
                    case ex: Throwable =>
                        close(db);
                        throw ex
                };
                close(db);
                res
        }

    ///
    /// Handles the `Weft.Db` effect against the given `Sqlite.Db`.
    ///
    /// - Writes and transactions serialize safely on the dedicated writer connection
    ///   with nested `SAVEPOINT` support.
    /// - Outside a transaction, `queryRows` runs concurrently on the WAL reader pool
    ///   (when enabled) without waiting for the writer lock.
    /// - Inside a transaction, `queryRows` automatically routes to the pinned writer
    ///   connection so reads observe uncommitted writes within the same transaction.
    ///
    pub def runWith(db: Db, f: Unit -> a \ ef): a \ (ef - Weft.Db) + IO = {
        let Db.Db(lock, conn, txDepth, readerPoolOpt) = db;
        region rc {
            let inTx = Ref.fresh(rc, false);
            let heldLocks = Ref.fresh(rc, 0);

            def getTxDepth(): Int32 \ IO =
                txDepth.get();

            def setTxDepth(n: Int32): Unit \ IO =
                txDepth.set(n);

            def finishStep(nextDepth: Int32): Unit \ {Read[rc], Write[rc], IO} = {
                setTxDepth(nextDepth);
                let nextHeld = Int32.max(0, Ref.get(heldLocks) - 1);
                Ref.put(nextHeld, heldLocks);
                if (nextHeld == 0) Ref.put(false, inTx) else ();
                lock.unlock()
            };

            def cleanupLeakedTx(): Unit \ {Read[rc], Write[rc], IO} = {
                // Only roll back transactions/savepoints started by THIS runWith scope,
                // preserving any outer transaction on the same thread (re-entrant runWith safety).
                def unwind(rem: Int32): Unit \ {Read[rc], Write[rc], IO} =
                    if (rem <= 0) ()
                    else {
                        let depth = getTxDepth();
                        let (nextDepth, _) = Jdbc.rollbackSavepoint(conn, depth, false);
                        setTxDepth(nextDepth);
                        try { lock.unlock() } catch { case _: Throwable => () };
                        unwind(rem - 1)
                    };
                let held = Ref.get(heldLocks);
                if (held > 0) {
                    Ref.put(0, heldLocks);
                    Ref.put(false, inTx);
                    unwind(held)
                } else {
                    ()
                }
            };

            try {
                let out = run {
                    f()
                } with handler Weft.Db {
                    def rawDialect(k) =
                        k(Dialect.Sqlite)

                    def rawQueryRows(sql, params, k) = {
                        let activeWriterTx = Ref.get(inTx) or lock.isHeldByCurrentThread();
                        let res = match (activeWriterTx, readerPoolOpt) {
                            case (false, Some(rp)) if isReadOnlySql(sql) =>
                                ConnectionPool.withConnection(rp, rConn -> Jdbc.doQuery(true, rConn, sql, params))
                            case _ =>
                                execLocked(lock, () -> Jdbc.doQuery(true, conn, sql, params))
                        };
                        k(res)
                    }

                    def rawWriteQueryRows(sql, params, k) =
                        k(execLocked(lock, () -> Jdbc.doQuery(true, conn, sql, params)))

                    def rawExecute(sql, params, k) =
                        k(execLocked(lock, () -> Jdbc.doExecute(true, conn, sql, params)))

                    def rawInsertAndGetId(sql, params, k) =
                        k(execLocked(lock, () -> Jdbc.doInsertAndGetIdSqlite(conn, sql, params)))

                    def rawBeginTx(k) = {
                        lock.lock();
                        let beginRes = try {
                            match Jdbc.beginSavepoint(conn, getTxDepth()) {
                                case Ok(newDepth) =>
                                    setTxDepth(newDepth);
                                    Ref.put(true, inTx);
                                    Ref.transform(n -> n + 1, heldLocks);
                                    Ok(())
                                case Err((k2, msg, _)) =>
                                    lock.unlock();
                                    Err((k2, msg))
                            }
                        } catch {
                            case ex: Throwable =>
                                lock.unlock();
                                throw ex
                        };
                        k(beginRes)
                    }

                    def rawCommitTx(k) = {
                        if (Ref.get(heldLocks) <= 0) {
                            k(Err((Kind.TransactionFailed, "No active transaction to commit")))
                        } else {
                            let depth = getTxDepth();
                            let nextDepth = Int32.max(0, depth - 1);
                            let commitRes = try {
                                match Jdbc.commitSavepoint(conn, depth) {
                                    case Ok(nd) =>
                                        finishStep(nd);
                                        Ok(())
                                    case Err((k2, msg, _)) =>
                                        finishStep(nextDepth);
                                        Err((k2, msg))
                                }
                            } catch {
                                case ex: Throwable =>
                                    finishStep(nextDepth);
                                    throw ex
                            };
                            k(commitRes)
                        }
                    }

                    def rawRollbackTx(k) = {
                        if (Ref.get(heldLocks) <= 0) {
                            k()
                        } else {
                            let (nextDepth, _) = Jdbc.rollbackSavepoint(conn, getTxDepth(), false);
                            finishStep(nextDepth);
                            k()
                        }
                    }
                };
                cleanupLeakedTx();
                out
            } catch {
                case ex: Throwable =>
                    cleanupLeakedTx();
                    throw ex
            }
        }
    }

    // --- Internal Helpers ---

    def openRawConnection(
        jdbcUrl: String,
        foreignKeys: Bool,
        busyTimeoutMs: Int32,
        enableWal: Bool,
        queryOnly: Bool
    ): Result[String, (Connection, Bool)] \ IO =
        try {
            let driver = new JDBC();
            let conn = driver.connect(jdbcUrl, new Properties());
            if (Objects.isNull(conn)) {
                Err("Invalid SQLite JDBC URL: ${jdbcUrl}")
            } else {
                let stmt = conn.createStatement();
                try {
                    if (foreignKeys) {
                        let _ = stmt.execute("PRAGMA foreign_keys = ON");
                        ()
                    } else ();
                    if (busyTimeoutMs > 0) {
                        let _ = stmt.execute("PRAGMA busy_timeout = ${busyTimeoutMs}");
                        ()
                    } else ();
                    let walActive = if (enableWal) {
                        let rs = stmt.executeQuery("PRAGMA journal_mode = WAL");
                        let mode = try {
                            if (rs.next()) {
                                let m = rs.getString(1);
                                if (Objects.isNull(m)) "" else String.toLowerCase(String.trim(m))
                            } else ""
                        } catch {
                            case ex: Throwable =>
                                Jdbc.safeCloseRs(rs);
                                throw ex
                        };
                        Jdbc.safeCloseRs(rs);
                        mode == "wal"
                    } else false;
                    if (queryOnly) {
                        let _ = stmt.execute("PRAGMA query_only = ON");
                        ()
                    } else ();
                    Jdbc.safeClose(checked_cast(stmt));
                    Ok((conn, walActive))
                } catch {
                    case ex: SQLException =>
                        Jdbc.safeClose(checked_cast(stmt));
                        Jdbc.safeClose(checked_cast(conn));
                        Err("Failed to configure SQLite PRAGMAs (${jdbcUrl}): ${ex.getMessage()}")
                    case ex: Throwable =>
                        Jdbc.safeClose(checked_cast(stmt));
                        Jdbc.safeClose(checked_cast(conn));
                        throw ex
                }
            }
        } catch {
            case ex: SQLException => Err("Failed to open SQLite database (${jdbcUrl}): ${ex.getMessage()}")
        }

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

    ///
    /// Returns `true` when `sql` is guaranteed read-only and safe to route to the
    /// `PRAGMA query_only = ON` WAL reader pool.
    ///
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

    def execLocked(lock: ReentrantLock, action: Unit -> Result[(Kind, String), a] \ IO): Result[(Kind, String), a] \ IO = {
        lock.lock();
        try {
            let r = action();
            lock.unlock();
            r
        } catch {
            case ex: Exception =>
                lock.unlock();
                let raw = ex.getMessage();
                Err((Kind.QueryFailed, if (Objects.isNull(raw)) "SQLite operation failed" else raw))
            case ex: Throwable =>
                lock.unlock();
                throw ex
        }
    }

}
