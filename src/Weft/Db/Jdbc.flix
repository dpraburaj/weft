pub mod Weft.Db.Jdbc {
    use Weft.Db
    use Weft.Db.ConnectionPool
    use Weft.DbError.Kind
    use Weft.Row
    use Weft.Sql.Dialect
    use Weft.SqlValue

    import java.util.Objects
    import java.lang.AutoCloseable
    import java.lang.Exception
    import java.lang.Throwable
    import java.math.BigDecimal
    import java.sql.Connection
    import java.sql.PreparedStatement
    import java.sql.ResultSet
    import java.sql.ResultSetMetaData
    import java.sql.SQLException
    import java.sql.Statement
    import java.sql.Types
    import java.util.concurrent.atomic.AtomicBoolean
    import java.util.concurrent.atomic.AtomicInteger
    import java.util.concurrent.locks.ReentrantLock

    ///
    /// Shared, driver-agnostic JDBC execution engine powering `Weft.Db.Sqlite`,
    /// `Weft.Db.Postgres`, and any custom pooled JDBC backend.
    ///
    /// Executes parameterized queries, updates, `INSERT` key retrieval, nested savepoint
    /// transactions with per-fiber connection pinning, and SQLSTATE error classification.
    ///

    ///
    /// Runs `f` with the `Weft.Db` effect handled by a pooled JDBC `ConnectionPool`.
    ///
    /// - Outside a transaction, every query/statement borrows a connection from `pool`,
    ///   executes in parallel with other virtual threads, and immediately returns it.
    /// - Inside `Db.transaction` / `Db.transactionHttp`, a dedicated connection is pinned
    ///   to the current execution scope for the duration of the transaction (with nested
    ///   `SAVEPOINT`s), and guaranteed to roll back and return to the pool even on abnormal exit.
    ///
    def runOnConn(
        pool: ConnectionPool,
        pinnedConn: Ref[Option[Connection], r],
        connBroken: Ref[Bool, r],
        action: Connection -> Result[(Kind, String), b] \ IO
    ): Result[(Kind, String), b] \ {Read[r], Write[r], IO} =
        match Ref.get(pinnedConn) {
            case Some(conn) =>
                let res = action(conn);
                match res {
                    case Err((Kind.ConnectionFailed, _)) => Ref.put(true, connBroken)
                    case _                                      => ()
                };
                res
            case None => ConnectionPool.withConnection(pool, action)
        }

    pub def runPooledDb(
        dialect: Dialect,
        boolAsInt: Bool,
        insertFn: (Connection, String, List[SqlValue]) -> Result[(Kind, String), Int64] \ IO,
        pool: ConnectionPool,
        f: Unit -> a \ ef
    ): a \ (ef - Db) + IO =
        region rc {
            let pinnedConn: Ref[Option[Connection], rc] = Ref.fresh(rc, None);
            let connBroken: Ref[Bool, rc] = Ref.fresh(rc, false);
            let txDepth: Ref[Int32, rc] = Ref.fresh(rc, 0);

            def evictOuterConn(conn: Connection): Unit \ {Write[rc], IO} = {
                Ref.put(None, pinnedConn);
                Ref.put(false, connBroken);
                Ref.put(0, txDepth);
                ConnectionPool.evict(pool, conn)
            };

            def finishOuterConn(conn: Connection): Unit \ {Read[rc], Write[rc], IO} = {
                if (Ref.get(connBroken)) {
                    evictOuterConn(conn)
                } else {
                    Ref.put(None, pinnedConn);
                    Ref.put(false, connBroken);
                    Ref.put(0, txDepth);
                    ConnectionPool.release(pool, conn)
                }
            };

            def cleanupLeakedTx(): Unit \ {Read[rc], Write[rc], IO} =
                match Ref.get(pinnedConn) {
                    case None => ()
                    case Some(conn) =>
                        let (_, ok) = rollbackSavepoint(conn, 1, Ref.get(connBroken));
                        if (ok) finishOuterConn(conn) else evictOuterConn(conn)
                };

            let result = try {
                let out = run {
                    f()
                } with handler Db {
                    def rawDialect(k) =
                        k(dialect)

                    def rawQueryRows(sql, params, k) =
                        k(runOnConn(pool, pinnedConn, connBroken, conn -> doQuery(boolAsInt, conn, sql, params)))

                    def rawWriteQueryRows(sql, params, k) =
                        k(runOnConn(pool, pinnedConn, connBroken, conn -> doQuery(boolAsInt, conn, sql, params)))

                    def rawExecute(sql, params, k) =
                        k(runOnConn(pool, pinnedConn, connBroken, conn -> doExecute(boolAsInt, conn, sql, params)))

                    def rawInsertAndGetId(sql, params, k) =
                        k(runOnConn(pool, pinnedConn, connBroken, conn -> insertFn(conn, sql, params)))

                    def rawBeginTx(k) = {
                        let depth = Ref.get(txDepth);
                        let res = if (depth == 0) {
                            match ConnectionPool.borrow(pool) {
                                case Err(e) => Err(e)
                                case Ok(conn) =>
                                    try {
                                        match beginSavepoint(conn, 0) {
                                            case Ok(newDepth) =>
                                                Ref.put(Some(conn), pinnedConn);
                                                Ref.put(false, connBroken);
                                                Ref.put(newDepth, txDepth);
                                                Ok(())
                                            case Err((k2, msg, _)) =>
                                                ConnectionPool.evict(pool, conn);
                                                Err((k2, msg))
                                        }
                                    } catch {
                                        case ex: Throwable =>
                                            ConnectionPool.evict(pool, conn);
                                            throw ex
                                    }
                            }
                        } else {
                            match Ref.get(pinnedConn) {
                                case None =>
                                    Err((Kind.TransactionFailed, "Nested transaction missing pinned connection"))
                                case Some(conn) =>
                                    match beginSavepoint(conn, depth) {
                                        case Ok(newDepth) =>
                                            Ref.put(newDepth, txDepth);
                                            Ok(())
                                        case Err((k2, msg, broken)) =>
                                            if (broken) Ref.put(true, connBroken) else ();
                                            Err((k2, msg))
                                    }
                            }
                        };
                        k(res)
                    }

                    def rawCommitTx(k) = {
                        let depth = Ref.get(txDepth);
                        let nextDepth = Int32.max(0, depth - 1);
                        let res = match Ref.get(pinnedConn) {
                            case None =>
                                Err((Kind.TransactionFailed, "No active transaction to commit"))
                            case Some(conn) =>
                                try {
                                    match commitSavepoint(conn, depth) {
                                        case Ok(nd) =>
                                            if (nd == 0) finishOuterConn(conn) else Ref.put(nd, txDepth);
                                            Ok(())
                                        case Err((k2, msg, broken)) =>
                                            if (depth <= 1) {
                                                evictOuterConn(conn)
                                            } else {
                                                if (broken) Ref.put(true, connBroken) else ();
                                                Ref.put(nextDepth, txDepth)
                                            };
                                            Err((k2, msg))
                                    }
                                } catch {
                                    case ex: Throwable =>
                                        if (depth <= 1) evictOuterConn(conn) else Ref.put(nextDepth, txDepth);
                                        throw ex
                                }
                        };
                        k(res)
                    }

                    def rawRollbackTx(k) = {
                        let depth = Ref.get(txDepth);
                        match Ref.get(pinnedConn) {
                            case None => ()
                            case Some(conn) =>
                                let (nextDepth, ok) = rollbackSavepoint(conn, depth, Ref.get(connBroken));
                                if (depth <= 1) {
                                    if (ok) finishOuterConn(conn) else evictOuterConn(conn)
                                } else {
                                    if (not ok) Ref.put(true, connBroken) else ();
                                    Ref.put(nextDepth, txDepth)
                                }
                        };
                        k()
                    }
                };
                cleanupLeakedTx();
                out
            } catch {
                case ex: Throwable =>
                    cleanupLeakedTx();
                    throw ex
            };
            result
        }

    def runSingleConnAction(
        conn: Connection,
        connBroken: Ref[Bool, r],
        action: Connection -> Result[(Kind, String), b] \ IO
    ): Result[(Kind, String), b] \ {Write[r], IO} = {
        let res = action(conn);
        match res {
            case Err((Kind.ConnectionFailed, _)) => Ref.put(true, connBroken)
            case _                               => ()
        };
        res
    }

    ///
    /// Runs `f` inside a single outer transaction borrowed from `pool` (`autoCommit = false`,
    /// `depth = 1`) so every `Db.transaction` / `Db.transactionHttp` inside `f` executes as a
    /// nested `SAVEPOINT`, and unconditionally rolls back the outer transaction when `f` exits
    /// (whether on normal return, Flix effect abort, or JVM `Throwable`).
    ///
    /// Ideal for ultra-fast (<2ms) isolated database tests against real PostgreSQL/SQLite.
    ///
    pub def runSingleConnRollbackTx(
        dialect: Dialect,
        boolAsInt: Bool,
        insertFn: (Connection, String, List[SqlValue]) -> Result[(Kind, String), Int64] \ IO,
        pool: ConnectionPool,
        f: Unit -> a \ ef
    ): a \ (ef - Db) + IO =
        match ConnectionPool.borrow(pool) {
            case Err(borrowErr) =>
                run {
                    f()
                } with handler Db {
                    def rawDialect(k)                 = k(dialect)
                    def rawQueryRows(_, _, k)         = k(Err(borrowErr))
                    def rawWriteQueryRows(_, _, k)    = k(Err(borrowErr))
                    def rawExecute(_, _, k)           = k(Err(borrowErr))
                    def rawInsertAndGetId(_, _, k)    = k(Err(borrowErr))
                    def rawBeginTx(k)                 = k(Err(borrowErr))
                    def rawCommitTx(k)                = k(Err(borrowErr))
                    def rawRollbackTx(k)              = k()
                }
            case Ok(conn) =>
                match beginSavepoint(conn, 0) {
                    case Err((k2, msg, _)) =>
                        ConnectionPool.evict(pool, conn);
                        let err = (k2, msg);
                        run {
                            f()
                        } with handler Db {
                            def rawDialect(k)                 = k(dialect)
                            def rawQueryRows(_, _, k)         = k(Err(err))
                            def rawWriteQueryRows(_, _, k)    = k(Err(err))
                            def rawExecute(_, _, k)           = k(Err(err))
                            def rawInsertAndGetId(_, _, k)    = k(Err(err))
                            def rawBeginTx(k)                 = k(Err(err))
                            def rawCommitTx(k)                = k(Err(err))
                            def rawRollbackTx(k)              = k()
                        }
                    case Ok(_) =>
                        region rc {
                            let connBroken: Ref[Bool, rc] = Ref.fresh(rc, false);
                            let txDepth: Ref[Int32, rc] = Ref.fresh(rc, 1);

                            def cleanupOuter(): Unit \ {Read[rc], IO} = {
                                let (_, ok) = rollbackSavepoint(conn, 1, Ref.get(connBroken));
                                if (ok and not Ref.get(connBroken))
                                    ConnectionPool.release(pool, conn)
                                else
                                    ConnectionPool.evict(pool, conn)
                            };

                            try {
                                let out = run {
                                    f()
                                } with handler Db {
                                    def rawDialect(k) =
                                        k(dialect)

                                    def rawQueryRows(sql, params, k) =
                                        k(runSingleConnAction(conn, connBroken, c -> doQuery(boolAsInt, c, sql, params)))

                                    def rawWriteQueryRows(sql, params, k) =
                                        k(runSingleConnAction(conn, connBroken, c -> doQuery(boolAsInt, c, sql, params)))

                                    def rawExecute(sql, params, k) =
                                        k(runSingleConnAction(conn, connBroken, c -> doExecute(boolAsInt, c, sql, params)))

                                    def rawInsertAndGetId(sql, params, k) =
                                        k(runSingleConnAction(conn, connBroken, c -> insertFn(c, sql, params)))

                                    def rawBeginTx(k) = {
                                        let depth = Ref.get(txDepth);
                                        let res = match beginSavepoint(conn, depth) {
                                            case Ok(newDepth) =>
                                                Ref.put(newDepth, txDepth);
                                                Ok(())
                                            case Err((k2, msg, broken)) =>
                                                if (broken) Ref.put(true, connBroken) else ();
                                                Err((k2, msg))
                                        };
                                        k(res)
                                    }

                                    def rawCommitTx(k) = {
                                        let depth = Ref.get(txDepth);
                                        let res = if (depth <= 1) {
                                            Ok(())
                                        } else {
                                            match commitSavepoint(conn, depth) {
                                                case Ok(nd) =>
                                                    Ref.put(nd, txDepth);
                                                    Ok(())
                                                case Err((k2, msg, broken)) =>
                                                    if (broken) Ref.put(true, connBroken) else ();
                                                    Ref.put(Int32.max(1, depth - 1), txDepth);
                                                    Err((k2, msg))
                                            }
                                        };
                                        k(res)
                                    }

                                    def rawRollbackTx(k) = {
                                        let depth = Ref.get(txDepth);
                                        if (depth <= 1) {
                                            ()
                                        } else {
                                            let (nd, ok) = rollbackSavepoint(conn, depth, Ref.get(connBroken));
                                            if (not ok) Ref.put(true, connBroken) else ();
                                            Ref.put(Int32.max(1, nd), txDepth)
                                        };
                                        k()
                                    }
                                };
                                cleanupOuter();
                                out
                            } catch {
                                case ex: Throwable =>
                                    cleanupOuter();
                                    throw ex
                            }
                        }
                }
        }

    ///
    /// Reusable pinned outer-transaction session borrowed from a `ConnectionPool`,
    /// allowing multi-request E2E tests to share one uncommitted outer transaction across
    /// all HTTP requests and roll back in <1ms when the test finishes.
    ///
    pub enum RollbackSession {
        case RollbackSession(
            ConnectionPool,
            Connection,
            ReentrantLock,
            AtomicInteger,
            AtomicBoolean
        )
    }

    pub def openRollbackSession(pool: ConnectionPool): Result[(Kind, String), RollbackSession] \ IO =
        match ConnectionPool.borrow(pool) {
            case Err(e) => Err(e)
            case Ok(conn) =>
                match beginSavepoint(conn, 0) {
                    case Err((k2, msg, _)) =>
                        ConnectionPool.evict(pool, conn);
                        Err((k2, msg))
                    case Ok(_) =>
                        Ok(RollbackSession.RollbackSession(
                            pool,
                            conn,
                            new ReentrantLock(),
                            new AtomicInteger(1),
                            new AtomicBoolean(false)
                        ))
                }
        }

    pub def closeRollbackSession(
        session: RollbackSession,
        afterRollback: Connection -> Unit \ IO
    ): Unit \ IO = {
        let RollbackSession.RollbackSession(pool, conn, lock, _, broken) = session;
        lock.lock();
        try {
            let isBroken = broken.get();
            let (_, ok) = rollbackSavepoint(conn, 1, isBroken);
            if (ok and not isBroken) {
                let postOk = try {
                    afterRollback(conn);
                    true
                } catch {
                    case _: Throwable => false
                };
                if (postOk) ConnectionPool.release(pool, conn)
                else ConnectionPool.evict(pool, conn)
            } else {
                ConnectionPool.evict(pool, conn)
            };
            lock.unlock()
        } catch {
            case ex: Throwable =>
                ConnectionPool.evict(pool, conn);
                lock.unlock();
                throw ex
        }
    }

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

    ///
    /// Handles `Weft.Db` against an open `RollbackSession`, converting every nested
    /// `Db.transaction` / `Db.transactionHttp` into a `SAVEPOINT` while keeping standalone
    /// statements error-isolated via an automatic statement savepoint.
    ///
    pub def runOnRollbackSession(
        dialect: Dialect,
        boolAsInt: Bool,
        insertFn: (Connection, String, List[SqlValue]) -> Result[(Kind, String), Int64] \ IO,
        session: RollbackSession,
        f: Unit -> a \ ef
    ): a \ (ef - Db) + IO = {
        let RollbackSession.RollbackSession(_, conn, lock, depthAtom, brokenAtom) = session;
        let entryDepth = Int32.max(1, depthAtom.get());
        let cleanupLeakedSavepoints = () -> {
            lock.lock();
            try {
                def unwind(): Unit \ IO = {
                    let cur = depthAtom.get();
                    if (cur > entryDepth) {
                        let (nd, ok) = rollbackSavepoint(conn, cur, brokenAtom.get());
                        if (not ok) brokenAtom.set(true) else ();
                        depthAtom.set(Int32.max(entryDepth, nd));
                        if (nd < cur and nd > entryDepth) unwind() else ()
                    } else ()
                };
                unwind();
                lock.unlock()
            } catch {
                case ex: Throwable =>
                    lock.unlock();
                    throw ex
            }
        };
        try {
            let out = run {
                f()
            } with handler Db {
                def rawDialect(k) =
                    k(dialect)

                def rawQueryRows(sql, params, k) =
                    k(runOnSessionStmt(conn, lock, depthAtom, brokenAtom, c -> doQuery(boolAsInt, c, sql, params)))

                def rawWriteQueryRows(sql, params, k) =
                    k(runOnSessionStmt(conn, lock, depthAtom, brokenAtom, c -> doQuery(boolAsInt, c, sql, params)))

                def rawExecute(sql, params, k) =
                    k(runOnSessionStmt(conn, lock, depthAtom, brokenAtom, c -> doExecute(boolAsInt, c, sql, params)))

                def rawInsertAndGetId(sql, params, k) =
                    k(runOnSessionStmt(conn, lock, depthAtom, brokenAtom, c -> insertFn(c, sql, params)))

                def rawBeginTx(k) = {
                    lock.lock();
                    let res = try {
                        let d = depthAtom.get();
                        match beginSavepoint(conn, d) {
                            case Ok(nd) =>
                                depthAtom.set(nd);
                                Ok(())
                            case Err((k2, msg, broken)) =>
                                if (broken) brokenAtom.set(true) else ();
                                Err((k2, msg))
                        }
                    } catch {
                        case ex: Throwable =>
                            lock.unlock();
                            throw ex
                    };
                    lock.unlock();
                    k(res)
                }

                def rawCommitTx(k) = {
                    lock.lock();
                    let res = try {
                        let d = depthAtom.get();
                        if (d <= 1) {
                            Ok(())
                        } else {
                            match commitSavepoint(conn, d) {
                                case Ok(nd) =>
                                    depthAtom.set(Int32.max(1, nd));
                                    Ok(())
                                case Err((k2, msg, broken)) =>
                                    if (broken) brokenAtom.set(true) else ();
                                    depthAtom.set(Int32.max(1, d - 1));
                                    Err((k2, msg))
                            }
                        }
                    } catch {
                        case ex: Throwable =>
                            lock.unlock();
                            throw ex
                    };
                    lock.unlock();
                    k(res)
                }

                def rawRollbackTx(k) = {
                    lock.lock();
                    try {
                        let d = depthAtom.get();
                        if (d <= 1) {
                            ()
                        } else {
                            let (nd, ok) = rollbackSavepoint(conn, d, brokenAtom.get());
                            if (not ok) brokenAtom.set(true) else ();
                            depthAtom.set(Int32.max(1, nd))
                        };
                        lock.unlock()
                    } catch {
                        case ex: Throwable =>
                            lock.unlock();
                            throw ex
                    };
                    k()
                }
            };
            cleanupLeakedSavepoints();
            out
        } catch {
            case ex: Throwable =>
                cleanupLeakedSavepoints();
                throw ex
        }
    }

    // --- Shared Savepoint Transaction Primitives ---

    ///
    /// Begins a top-level transaction (`depth == 0`, disabling auto-commit) or creates
    /// nested `SAVEPOINT _weft_sp_${depth}` (`depth > 0`).
    ///
    /// Returns `Ok(newDepth)` on success, or `Err((Kind.TransactionFailed, msg, isConnBroken))`
    /// on `SQLException`. Non-SQL `Throwable`s propagate unchanged.
    ///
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

    ///
    /// Commits a top-level transaction (`depth <= 1`) or releases nested savepoint
    /// `_weft_sp_${depth - 1}` (`depth > 1`).
    ///
    /// On `SQLException`: rolls back the outer transaction (or rolls back & releases the
    /// failed savepoint) and returns `Err((Kind.TransactionFailed, msg, isConnBroken))`.
    /// On non-SQL `Throwable`: rolls back an outer transaction before rethrowing.
    ///
    pub def commitSavepoint(
        conn: Connection,
        depth: Int32
    ): Result[(Kind, String, Bool), Int32] \ IO = {
        let nextDepth = Int32.max(0, depth - 1);
        try {
            if (depth <= 1) {
                conn.commit();
                conn.setAutoCommit(true);
                Ok(0)
            } else {
                execRaw(conn, "RELEASE SAVEPOINT _weft_sp_${nextDepth}");
                Ok(nextDepth)
            }
        } catch {
            case ex: SQLException =>
                if (depth <= 1) {
                    try { conn.rollback() } catch { case _: Throwable => () };
                    safeRestoreAutoCommit(conn);
                    Err((Kind.TransactionFailed, "Failed to commit transaction: ${ex.getMessage()}", true))
                } else {
                    let rbOk = try {
                        execRaw(conn, "ROLLBACK TO SAVEPOINT _weft_sp_${nextDepth}");
                        true
                    } catch { case _: Throwable => false };
                    let relOk = try {
                        execRaw(conn, "RELEASE SAVEPOINT _weft_sp_${nextDepth}");
                        true
                    } catch { case _: Throwable => false };
                    let (k, _) = classifySqlException(ex);
                    let broken = (k == Kind.ConnectionFailed) or (not rbOk) or (not relOk);
                    Err((Kind.TransactionFailed, "Failed to commit transaction: ${ex.getMessage()}", broken))
                }
            case ex: Throwable =>
                if (depth <= 1) {
                    try { conn.rollback() } catch { case _: Throwable => () };
                    safeRestoreAutoCommit(conn)
                } else ();
                throw ex
        }
    }

    ///
    /// Rolls back a top-level transaction (`depth <= 1`, restoring auto-commit) or rolls back
    /// and releases nested savepoint `_weft_sp_${depth - 1}` (`depth > 1`).
    ///
    /// Returns `(nextDepth, ok)` where `ok` is `true` if rollback & auto-commit restore
    /// succeeded cleanly, or `false` if skipped (`skipOuterRollback`) or an exception occurred.
    ///
    pub def rollbackSavepoint(
        conn: Connection,
        depth: Int32,
        skipOuterRollback: Bool
    ): (Int32, Bool) \ IO = {
        let nextDepth = Int32.max(0, depth - 1);
        try {
            if (depth <= 1) {
                if (not skipOuterRollback) {
                    conn.rollback();
                    conn.setAutoCommit(true)
                } else ();
                (0, not skipOuterRollback)
            } else {
                execRaw(conn, "ROLLBACK TO SAVEPOINT _weft_sp_${nextDepth}");
                execRaw(conn, "RELEASE SAVEPOINT _weft_sp_${nextDepth}");
                (nextDepth, true)
            }
        } catch {
            case _: Throwable =>
                if (depth <= 1) safeRestoreAutoCommit(conn) else ();
                (nextDepth, false)
        }
    }

    // --- Resource-Bracketing Helpers ---

    def bracketPs(
        boolAsInt: Bool,
        mkPs: Unit -> PreparedStatement \ IO,
        params: List[SqlValue],
        f: PreparedStatement -> a \ ef
    ): Result[(Kind, String), a] \ ef + IO =
        try {
            let ps = mkPs();
            try {
                bindParams(boolAsInt, ps, params);
                let out = f(ps);
                safeClose(checked_cast(ps));
                Ok(out)
            } catch {
                case ex: SQLException =>
                    safeClose(checked_cast(ps));
                    Err(classifySqlException(ex))
                case ex: Throwable =>
                    safeClose(checked_cast(ps));
                    throw ex
            }
        } catch {
            case ex: SQLException => Err(classifySqlException(ex))
        }

    def withPrepared(
        boolAsInt: Bool,
        conn: Connection,
        sql: String,
        params: List[SqlValue],
        f: PreparedStatement -> a \ ef
    ): Result[(Kind, String), a] \ ef + IO =
        bracketPs(boolAsInt, () -> conn.prepareStatement(sql), params, f)

    def withPreparedKeys(
        boolAsInt: Bool,
        conn: Connection,
        sql: String,
        params: List[SqlValue],
        f: PreparedStatement -> a \ ef
    ): Result[(Kind, String), a] \ ef + IO =
        bracketPs(boolAsInt, () -> conn.prepareStatement(sql, Statement.RETURN_GENERATED_KEYS), params, f)

    def withResultSet(rs: ResultSet, f: ResultSet -> a \ ef): a \ ef + IO =
        try {
            let out = f(rs);
            safeClose(checked_cast(rs));
            out
        } catch {
            case ex: Throwable =>
                safeClose(checked_cast(rs));
                throw ex
        }

    def withStatement(conn: Connection, f: Statement -> a \ ef): a \ ef + IO = {
        let stmt = conn.createStatement();
        try {
            let out = f(stmt);
            safeClose(checked_cast(stmt));
            out
        } catch {
            case ex: Throwable =>
                safeClose(checked_cast(stmt));
                throw ex
        }
    }

    def readFirstInt64(rs: ResultSet): Int64 \ IO =
        if (rs.next()) rs.getLong(1) else 0i64

    ///
    /// Reads a generated integer ID from a `RETURNING` or `getGeneratedKeys()` `ResultSet`.
    /// When multiple columns are present (e.g., PostgreSQL `RETURN_GENERATED_KEYS` -> `RETURNING *`),
    /// prefers a column labeled `"id"` (case-insensitive), then the first integer-typed column,
    /// before falling back to column 1.
    ///
    pub def readGeneratedId(rs: ResultSet): Int64 \ IO =
        if (not rs.next()) {
            0i64
        } else {
            let meta = rs.getMetaData();
            let count = meta.getColumnCount();
            if (count <= 1) {
                rs.getLong(1)
            } else {
                def findIdCol(i: Int32): Option[Int32] \ IO =
                    if (i > count) None
                    else {
                        let lbl = meta.getColumnLabel(i);
                        if (not Objects.isNull(lbl) and String.toLowerCase(lbl) == "id") Some(i)
                        else findIdCol(i + 1)
                    };
                def findNumericCol(i: Int32): Option[Int32] \ IO =
                    if (i > count) None
                    else {
                        let ct = meta.getColumnType(i);
                        if (ct == Types.BIGINT or ct == Types.INTEGER or ct == Types.SMALLINT or ct == Types.TINYINT)
                            Some(i)
                        else
                            findNumericCol(i + 1)
                    };
                let targetCol = match findIdCol(1) {
                    case Some(idx) => idx
                    case None      => Option.getWithDefault(1, findNumericCol(1))
                };
                rs.getLong(targetCol)
            }
        }

    // --- Statement & Query Execution ---

    pub def doQuery(
        boolAsInt: Bool,
        conn: Connection,
        sql: String,
        params: List[SqlValue]
    ): Result[(Kind, String), List[Row]] \ IO =
        withPrepared(boolAsInt, conn, sql, params, ps ->
            withResultSet(ps.executeQuery(), readAllRows)
        )

    pub def doExecute(
        boolAsInt: Bool,
        conn: Connection,
        sql: String,
        params: List[SqlValue]
    ): Result[(Kind, String), Int32] \ IO =
        withPrepared(boolAsInt, conn, sql, params, ps -> ps.executeUpdate())

    pub def doInsertAndGetIdSqlite(
        conn: Connection,
        sql: String,
        params: List[SqlValue]
    ): Result[(Kind, String), Int64] \ IO =
        if (hasReturningClause(sql)) {
            withPrepared(true, conn, sql, params, ps ->
                withResultSet(ps.executeQuery(), readGeneratedId)
            )
        } else {
            match withPrepared(true, conn, sql, params, ps -> ps.executeUpdate()) {
                case Err(e) => Err(e)
                case Ok(affected) =>
                    if (affected <= 0)
                        Ok(0i64)
                    else
                        try {
                            Ok(withStatement(conn, idStmt ->
                                withResultSet(idStmt.executeQuery("SELECT last_insert_rowid()"), readFirstInt64)
                            ))
                        } catch {
                            case ex: SQLException => Err(classifySqlException(ex))
                        }
            }
        }

    ///
    /// PostgreSQL `insertAndGetId`: supports both explicit `INSERT ... RETURNING id`
    /// statements (via `executeQuery`) and standard `INSERT INTO ...` statements
    /// (via `Statement.RETURN_GENERATED_KEYS` / `getGeneratedKeys`).
    ///
    pub def doInsertAndGetIdPostgres(
        conn: Connection,
        sql: String,
        params: List[SqlValue]
    ): Result[(Kind, String), Int64] \ IO =
        if (hasReturningClause(sql)) {
            withPrepared(false, conn, sql, params, ps ->
                withResultSet(ps.executeQuery(), readGeneratedId)
            )
        } else {
            withPreparedKeys(false, conn, sql, params, ps -> {
                let affected = ps.executeUpdate();
                if (affected <= 0) 0i64
                else withResultSet(ps.getGeneratedKeys(), readGeneratedId)
            })
        }

    pub def execRaw(conn: Connection, sql: String): Unit \ IO =
        withStatement(conn, stmt -> { let _ = stmt.execute(sql); () })

    pub def safeClose(c: AutoCloseable): Unit \ IO =
        if (Objects.isNull(c)) ()
        else try { c.close() } catch { case _: Throwable => () }

    pub def safeCloseStmt(stmt: Statement): Unit \ IO = safeClose(checked_cast(stmt))

    pub def safeClosePs(ps: PreparedStatement): Unit \ IO = safeClose(checked_cast(ps))

    pub def safeCloseRs(rs: ResultSet): Unit \ IO = safeClose(checked_cast(rs))

    pub def safeRestoreAutoCommit(conn: Connection): Unit \ IO =
        try { conn.setAutoCommit(true) } catch { case _: Throwable => () }

    pub def bindParams(boolAsInt: Bool, ps: PreparedStatement, params: List[SqlValue]): Unit \ IO = {
        def loop(idx: Int32, rest: List[SqlValue]): Unit \ IO = match rest {
            case Nil => ()
            case v :: tl =>
                match v {
                    case SqlValue.SqlNull     => ps.setNull(idx, Types.NULL)
                    case SqlValue.SqlInt(i)   => ps.setInt(idx, i)
                    case SqlValue.SqlInt64(i) => ps.setLong(idx, i)
                    case SqlValue.SqlFloat(f) => ps.setDouble(idx, f)
                    case SqlValue.SqlText(s)  => ps.setString(idx, s)
                    case SqlValue.SqlBool(b)  =>
                        if (boolAsInt) ps.setInt(idx, if (b) 1 else 0) else ps.setBoolean(idx, b)
                    case SqlValue.SqlBlob(bs) => region rc {
                        ps.setBytes(idx, Vector.toArray(rc, bs))
                    }
                };
                loop(idx + 1, tl)
        };
        loop(1, params)
    }

    pub def readAllRows(rs: ResultSet): List[Row] \ IO = {
        let meta = rs.getMetaData();
        let colCount = meta.getColumnCount();
        def loopRows(acc: List[Row]): List[Row] \ IO = {
            if (rs.next()) {
                let row = readSingleRow(rs, meta, colCount);
                loopRows(row :: acc)
            } else {
                List.reverse(acc)
            }
        };
        loopRows(Nil)
    }

    def readSingleRow(rs: ResultSet, meta: ResultSetMetaData, colCount: Int32): Row \ IO = {
        def loopCols(idx: Int32, acc: List[(String, SqlValue)]): List[(String, SqlValue)] \ IO = {
            if (idx > colCount)
                acc
            else {
                let colName = meta.getColumnLabel(idx);
                let obj = rs.getObject(idx);
                let sqlVal = if (Objects.isNull(obj))
                    SqlValue.SqlNull
                else
                    match obj.getClass().getName() {
                        case "java.lang.Byte"       => SqlValue.SqlInt(rs.getInt(idx))
                        case "java.lang.Short"      => SqlValue.SqlInt(rs.getInt(idx))
                        case "java.lang.Integer"    => SqlValue.SqlInt(rs.getInt(idx))
                        case "java.lang.Long"       => SqlValue.SqlInt64(rs.getLong(idx))
                        case "java.lang.Double"     => SqlValue.SqlFloat(rs.getDouble(idx))
                        case "java.lang.Float"      => SqlValue.SqlFloat(rs.getDouble(idx))
                        case "java.math.BigDecimal" =>
                            let bd: BigDecimal = unchecked_cast(obj as BigDecimal);
                            let stripped = bd.stripTrailingZeros();
                            if (stripped.scale() <= 0) {
                                try {
                                    SqlValue.SqlInt64(stripped.longValueExact())
                                } catch {
                                    case _: Exception => SqlValue.SqlFloat(bd.doubleValue())
                                }
                            } else {
                                SqlValue.SqlFloat(bd.doubleValue())
                            }
                        case "java.lang.Boolean"    => SqlValue.SqlBool(rs.getBoolean(idx))
                        case "[B"                   =>
                            let bs = rs.getBytes(idx);
                            if (Objects.isNull(bs)) SqlValue.SqlNull
                            else SqlValue.SqlBlob(unsafe Read[Global] as IO { Array.toVector(bs) })
                        case _                      => SqlValue.SqlText(rs.getString(idx))
                    };
                loopCols(idx + 1, (colName, sqlVal) :: acc)
            }
        };
        Row.fromList(List.reverse(loopCols(1, Nil)))
    }

    ///
    /// Classifies JDBC `SQLException`s using standard SQLSTATE codes (PostgreSQL, MySQL, etc.)
    /// with message fallback for SQLite.
    ///
    pub def classifySqlException(ex: SQLException): (Kind, String) \ IO = {
        let rawMsg = ex.getMessage();
        let msg = if (Objects.isNull(rawMsg)) "SQL error" else rawMsg;
        let stateObj = ex.getSQLState();
        let state = if (Objects.isNull(stateObj)) "" else stateObj;
        let upper = String.toUpperCase(msg);
        let isSqliteOrUnknownState = String.isEmpty(state) or Int32.bitwiseAnd(ex.getErrorCode(), 255) == 19;
        if (String.startsWith({prefix = "23"}, state) or (isSqliteOrUnknownState and String.contains({substr = "CONSTRAINT"}, upper)))
            (Kind.ConstraintViolation, msg)
        else if (String.startsWith({prefix = "08"}, state) or state == "57P01" or state == "57P02" or state == "57P03")
            (Kind.ConnectionFailed, msg)
        else if (String.startsWith({prefix = "40"}, state))
            (Kind.TransactionFailed, msg)
        else
            (Kind.QueryFailed, msg)
    }

    ///
    /// Returns `true` if `sql` has a top-level `RETURNING` clause outside string literals
    /// (`'...'`, `E'...'`, `$tag$...$tag$`), quoted identifiers (`"..."`), SQL comments
    /// (`-- ...`, nested `/* ... */`), and parenthesized subqueries/CTEs.
    ///
    pub def hasReturningClause(sql: String): Bool = {
        let len = String.length(sql);
        def isIdentChar(c: Char): Bool =
            (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_';
        def isTagStart(c: Char): Bool =
            (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_';
        def matchDollarTag(idx: Int32): Option[String] =
            if (idx >= len or String.charAt(idx, sql) != '$') None
            else if (idx + 1 < len and String.charAt(idx + 1, sql) == '$') Some("$$")
            else if (idx + 1 < len and isTagStart(String.charAt(idx + 1, sql))) {
                def scan(j: Int32): Option[String] =
                    if (j >= len) None
                    else {
                        let ch = String.charAt(j, sql);
                        if (ch == '$') Some(String.slice({start = idx}, {end = j + 1}, sql))
                        else if (isIdentChar(ch)) scan(j + 1)
                        else None
                    };
                scan(idx + 2)
            } else None;
        def startsWithAt(idx: Int32, needle: String): Bool = {
            let nLen = String.length(needle);
            if (idx + nLen > len) false
            else String.slice({start = idx}, {end = idx + nLen}, sql) == needle
        };
        def matchReturningAt(idx: Int32): Bool =
            if (idx + 9 > len) false
            else {
                let beforeOk = idx == 0 or not isIdentChar(String.charAt(idx - 1, sql));
                let afterOk = idx + 9 == len or not isIdentChar(String.charAt(idx + 9, sql));
                beforeOk and afterOk and String.toUpperCase(String.slice({start = idx}, {end = idx + 9}, sql)) == "RETURNING"
            };
        def loop(
            i: Int32,
            inSingle: Bool,
            escapeSingle: Bool,
            inDouble: Bool,
            inLineComment: Bool,
            blockDepth: Int32,
            dollarTag: Option[String],
            parenDepth: Int32
        ): Bool =
            if (i >= len) false
            else match dollarTag {
                case Some(tag) =>
                    if (startsWithAt(i, tag))
                        loop(i + String.length(tag), false, false, false, false, 0, None, parenDepth)
                    else
                        loop(i + 1, false, false, false, false, 0, Some(tag), parenDepth)
                case None =>
                    let ch = String.charAt(i, sql);
                    if (inLineComment) {
                        if (ch == '\n') loop(i + 1, false, false, false, false, 0, None, parenDepth)
                        else loop(i + 1, false, false, false, true, 0, None, parenDepth)
                    } else if (blockDepth > 0) {
                        if (ch == '/' and i + 1 < len and String.charAt(i + 1, sql) == '*')
                            loop(i + 2, false, false, false, false, blockDepth + 1, None, parenDepth)
                        else if (ch == '*' and i + 1 < len and String.charAt(i + 1, sql) == '/')
                            loop(i + 2, false, false, false, false, blockDepth - 1, None, parenDepth)
                        else
                            loop(i + 1, false, false, false, false, blockDepth, None, parenDepth)
                    } else if (inSingle) {
                        if (escapeSingle and ch == '\\' and i + 1 < len)
                            loop(i + 2, true, true, false, false, 0, None, parenDepth)
                        else if (ch == '\'' and i + 1 < len and String.charAt(i + 1, sql) == '\'')
                            loop(i + 2, true, escapeSingle, false, false, 0, None, parenDepth)
                        else if (ch == '\'')
                            loop(i + 1, false, false, false, false, 0, None, parenDepth)
                        else
                            loop(i + 1, true, escapeSingle, false, false, 0, None, parenDepth)
                    } else if (inDouble) {
                        if (ch == '"' and i + 1 < len and String.charAt(i + 1, sql) == '"')
                            loop(i + 2, false, false, true, false, 0, None, parenDepth)
                        else if (ch == '"')
                            loop(i + 1, false, false, false, false, 0, None, parenDepth)
                        else
                            loop(i + 1, false, false, true, false, 0, None, parenDepth)
                    } else if (ch == '-' and i + 1 < len and String.charAt(i + 1, sql) == '-') {
                        loop(i + 2, false, false, false, true, 0, None, parenDepth)
                    } else if (ch == '/' and i + 1 < len and String.charAt(i + 1, sql) == '*') {
                        loop(i + 2, false, false, false, false, 1, None, parenDepth)
                    } else if ((ch == 'E' or ch == 'e') and i + 1 < len and String.charAt(i + 1, sql) == '\'' and
                               (i == 0 or not isIdentChar(String.charAt(i - 1, sql)))) {
                        loop(i + 2, true, true, false, false, 0, None, parenDepth)
                    } else if (ch == '\'') {
                        loop(i + 1, true, false, false, false, 0, None, parenDepth)
                    } else if (ch == '"') {
                        loop(i + 1, false, false, true, false, 0, None, parenDepth)
                    } else if (ch == '$') {
                        match matchDollarTag(i) {
                            case Some(tag) => loop(i + String.length(tag), false, false, false, false, 0, Some(tag), parenDepth)
                            case None      => loop(i + 1, false, false, false, false, 0, None, parenDepth)
                        }
                    } else if (ch == '(') {
                        loop(i + 1, false, false, false, false, 0, None, parenDepth + 1)
                    } else if (ch == ')') {
                        loop(i + 1, false, false, false, false, 0, None, Int32.max(0, parenDepth - 1))
                    } else if (parenDepth == 0 and (ch == 'R' or ch == 'r') and matchReturningAt(i)) {
                        true
                    } else {
                        loop(i + 1, false, false, false, false, 0, None, parenDepth)
                    }
            };
        loop(0, false, false, false, false, 0, None, 0)
    }

}
