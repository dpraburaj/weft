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
    pub def open(cfg: Config): Result[String, Db] \ IO = {
        let Config.Config(c) = cfg;
        match openRawConnection(c#jdbcUrl, c#foreignKeys, c#busyTimeoutMs, c#walMode, false) {
            case Err(msg) => Err(msg)
            case Ok(writerConn) =>
                let isMemory = String.contains({substr = ":memory:"}, c#jdbcUrl);
                if (c#walMode and c#readPoolSize > 0 and not isMemory) {
                    let poolCfg = ConnectionPool.config(c#readPoolSize)
                        |> ConnectionPool.withMinIdle(Int32.min(2, c#readPoolSize))
                        |> ConnectionPool.withValidationTimeoutSec(0);
                    match ConnectionPool.open(poolCfg, () ->
                        openRawConnection(c#jdbcUrl, c#foreignKeys, c#busyTimeoutMs, false, true)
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

            def unlockMany(n: Int32): Unit \ IO =
                if (n <= 0) ()
                else {
                    try { lock.unlock() } catch { case _: Throwable => () };
                    unlockMany(n - 1)
                };

            def finishStep(nextDepth: Int32): Unit \ {Read[rc], Write[rc], IO} = {
                setTxDepth(nextDepth);
                if (nextDepth == 0) Ref.put(false, inTx) else ();
                Ref.transform(n -> Int32.max(0, n - 1), heldLocks);
                lock.unlock()
            };

            def cleanupLeakedTx(): Unit \ {Read[rc], Write[rc], IO} = {
                let held = Ref.get(heldLocks);
                if (held > 0) {
                    Ref.put(0, heldLocks);
                    Ref.put(false, inTx);
                    let _ = Jdbc.rollbackSavepoint(conn, 1, false);
                    setTxDepth(0);
                    unlockMany(held)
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
                        let res = match (Ref.get(inTx), readerPoolOpt) {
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
    ): Result[String, Connection] \ IO =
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
                    if (enableWal) {
                        let _ = stmt.execute("PRAGMA journal_mode = WAL");
                        ()
                    } else ();
                    if (queryOnly) {
                        let _ = stmt.execute("PRAGMA query_only = ON");
                        ()
                    } else ();
                    Jdbc.safeClose(checked_cast(stmt));
                    Ok(conn)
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

    def isReadOnlySql(sql: String): Bool = {
        let trimmed = String.toUpperCase(String.trim(sql));
        if (String.startsWith({prefix = "SELECT"}, trimmed) or
            String.startsWith({prefix = "VALUES"}, trimmed) or
            String.startsWith({prefix = "EXPLAIN"}, trimmed)) {
            true
        } else if (String.startsWith({prefix = "WITH"}, trimmed)) {
            not (String.contains({substr = "INSERT "}, trimmed) or
                 String.contains({substr = "UPDATE "}, trimmed) or
                 String.contains({substr = "DELETE "}, trimmed) or
                 String.contains({substr = "REPLACE "}, trimmed))
        } else if (String.startsWith({prefix = "PRAGMA"}, trimmed)) {
            not String.contains({substr = "="}, trimmed)
        } else {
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
