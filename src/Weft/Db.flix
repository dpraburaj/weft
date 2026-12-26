pub mod Weft.Db {
    use Time.Clock
    use Weft.Db
    use Weft.DbError
    use Weft.DbError.Kind
    use Weft.HttpError
    use Weft.Random
    use Weft.Row
    use Weft.Sql.Dialect
    use Weft.SqlValue
    use Weft.Tracing

    import java.lang.Throwable

    ///
    /// Driver-agnostic algebraic effect for relational database operations.
    ///
    /// Low-level operations return `Result[(Kind, String), a]` so that `DbError`
    /// is always raised at the call site (inside any enclosing `Db.transaction`,
    /// `Db.transactionHttp`, `DbError.runToResult`, or `Middleware.dbErrorToHttp`).
    ///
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

    ///
    /// Returns the active SQL `Dialect` (`Sqlite`, `Postgres`, or `Standard`) of the current `Db` backend.
    ///
    pub def dialect(): Dialect \ Db =
        Db.rawDialect()

    ///
    /// Runs a parameterized query and returns all matching rows.
    ///
    pub def queryRows(sql: String, params: List[SqlValue]): List[Row] \ {Db, DbError} =
        unwrapDb(Db.rawQueryRows(sql, params))

    ///
    /// Runs a write statement returning rows (`INSERT`/`UPDATE`/`DELETE ... RETURNING ...`),
    /// always routing to the writer connection (safe on WAL-pooled SQLite outside transactions).
    ///
    pub def writeQueryRows(sql: String, params: List[SqlValue]): List[Row] \ {Db, DbError} =
        unwrapDb(Db.rawWriteQueryRows(sql, params))

    pub def writeQueryMap(sql: String, params: List[SqlValue], decode: Row -> a \ ef): List[a] \ {Db, DbError} + ef =
        writeQueryRows(sql, params) |> List.map(decode)

    pub def writeQueryOneMap(sql: String, params: List[SqlValue], decode: Row -> a \ ef): Option[a] \ {Db, DbError} + ef =
        match writeQueryRows(sql, params) {
            case r :: _ => Some(decode(r))
            case Nil    => None
        }

    ///
    /// Executes a parameterized SQL statement and returns the affected row count.
    ///
    pub def execute(sql: String, params: List[SqlValue]): Int32 \ {Db, DbError} =
        unwrapDb(Db.rawExecute(sql, params))

    ///
    /// Executes a parameterized `INSERT` statement and returns the generated row ID.
    ///
    pub def insertAndGetId(sql: String, params: List[SqlValue]): Int64 \ {Db, DbError} =
        unwrapDb(Db.rawInsertAndGetId(sql, params))

    pub def beginTx(): Unit \ {Db, DbError} =
        unwrapDb(Db.rawBeginTx())

    pub def commitTx(): Unit \ {Db, DbError} =
        unwrapDb(Db.rawCommitTx())

    pub def rollbackTx(): Unit \ Db =
        Db.rawRollbackTx()

    ///
    /// Runs a parameterized query with no bind parameters.
    ///
    pub def querySql(sql: String): List[Row] \ {Db, DbError} =
        queryRows(sql, Nil)

    ///
    /// Runs a parameterized query and decodes every row using `decode`.
    ///
    pub def queryMap(sql: String, params: List[SqlValue], decode: Row -> a \ ef): List[a] \ {Db, DbError} + ef =
        queryRows(sql, params) |> List.map(decode)

    ///
    /// Runs a parameterized query and returns the first row, if any.
    ///
    pub def queryOne(sql: String, params: List[SqlValue]): Option[Row] \ {Db, DbError} =
        match queryRows(sql, params) {
            case r :: _ => Some(r)
            case Nil    => None
        }

    ///
    /// Runs a parameterized query and decodes the first row, if any.
    ///
    pub def queryOneMap(sql: String, params: List[SqlValue], decode: Row -> a \ ef): Option[a] \ {Db, DbError} + ef =
        match queryOne(sql, params) {
            case Some(r) => Some(decode(r))
            case None    => None
        }

    ///
    /// Executes a SQL statement with no bind parameters.
    ///
    pub def executeSql(sql: String): Int32 \ {Db, DbError} =
        execute(sql, Nil)

    ///
    /// Runs a quick health-check query (`SELECT 1`) against the active `Db`.
    ///
    pub def ping(): Unit \ {Db, DbError} = {
        let _ = querySql("SELECT 1");
        ()
    }

    ///
    /// Runs a parameterized query returning the first column of the first row as `Int64`.
    /// Useful for `SELECT COUNT(*)`, `SELECT MAX(id)`, etc.
    ///
    pub def queryScalarInt64(sql: String, params: List[SqlValue]): Option[Int64] \ {Db, DbError} =
        Option.flatMap(Row.firstInt64, queryOne(sql, params))

    def rethrow(ex: Throwable): a =
        unsafe IO { throw ex }

    ///
    /// Runs `f` inside a database transaction (or nested `SAVEPOINT`) that commits on `Ok(v)`
    /// and automatically rolls back on a domain `Err(e)`, `DbError`, or JVM `Throwable`.
    ///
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

    ///
    /// Runs `f` inside a database transaction (or a nested `SAVEPOINT` when already in a tx).
    /// Commits automatically on normal return; rolls back on `DbError` or JVM `Throwable`.
    ///
    pub def transaction(f: Unit -> a \ ef): a \ ef + {Db, DbError} =
        match transactionResult(() -> Ok(f())) {
            case Ok(v)  => v
            case Err(_) => unreachable!()
        }

    ///
    /// Runs `f` inside a database transaction (or nested `SAVEPOINT`) that automatically
    /// rolls back on `DbError`, `Abort`, or JVM `Throwable`.
    ///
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

    ///
    /// Runs `f` inside a database transaction (or nested `SAVEPOINT`) that automatically
    /// rolls back on `DbError`, `HttpError`, or JVM `Throwable`.
    ///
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

    ///
    /// Runs `f` inside a database transaction (or nested `SAVEPOINT`) that automatically
    /// rolls back on `DbError`, `HttpError`, `Abort`, or JVM `Throwable`.
    ///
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

    ///
    /// Pure mock handler for `Db` — useful for unit testing SQL-calling code with zero `IO`.
    ///
    pub def runMock(
        onQuery: (String, List[SqlValue]) -> List[Row] \ efq,
        onExecute: (String, List[SqlValue]) -> Int32 \ efe,
        onInsert: (String, List[SqlValue]) -> Int64 \ efi,
        f: Unit -> a \ ef
    ): a \ (ef - Db) + efq + efe + efi =
        runMockWithDialect(Dialect.Standard, onQuery, onExecute, onInsert, f)

    pub def runMockWithDialect(
        d: Dialect,
        onQuery: (String, List[SqlValue]) -> List[Row] \ efq,
        onExecute: (String, List[SqlValue]) -> Int32 \ efe,
        onInsert: (String, List[SqlValue]) -> Int64 \ efi,
        f: Unit -> a \ ef
    ): a \ (ef - Db) + efq + efe + efi =
        run {
            f()
        } with handler Db {
            def rawDialect(k)                     = k(d)
            def rawQueryRows(sql, params, k)      = k(Ok(onQuery(sql, params)))
            def rawWriteQueryRows(sql, params, k) = k(Ok(onQuery(sql, params)))
            def rawExecute(sql, params, k)        = k(Ok(onExecute(sql, params)))
            def rawInsertAndGetId(sql, params, k) = k(Ok(onInsert(sql, params)))
            def rawBeginTx(k)                     = k(Ok(()))
            def rawCommitTx(k)                    = k(Ok(()))
            def rawRollbackTx(k)                  = k()
        }

    ///
    /// Wraps `f` in `Tracing.traceDb`, emitting child `"client"` spans for every SQL
    /// query, write, and transaction performed via `Weft.Db`.
    ///
    pub def withTracing(f: Unit -> a \ ef): a \ ef + {Db, Tracing, Clock, Random} =
        Tracing.traceDb(f)

}
