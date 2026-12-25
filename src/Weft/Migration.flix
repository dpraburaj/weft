pub mod Weft.Migration {
    use Weft.Crypto
    use Weft.Db
    use Weft.DbError
    use Weft.DbError.Kind
    use Weft.Migration
    use Weft.Row
    use Weft.Sql.Dialect
    use Weft.SqlValue

    ///
    /// A versioned SQL schema migration with optional `downSql` rollback support and
    /// SHA-256 checksum drift verification.
    ///
    pub enum Migration {
        case Migration({
            version = Int32,
            name    = String,
            sql     = String,
            downSql = Option[String]
        })
    }

    pub def make(version: Int32, name: String, sql: String): Migration =
        Migration.Migration({ version = version, name = name, sql = sql, downSql = None })

    ///
    /// Creates a reversible migration with both `upSql` and `downSql` rollback statements.
    ///
    pub def makeReversible(version: Int32, name: String, upSql: String, downSql: String): Migration =
        Migration.Migration({ version = version, name = name, sql = upSql, downSql = Some(downSql) })

    ///
    /// Attaches rollback `downSql` to an existing `Migration`.
    ///
    pub def withDown(downSql: String, m: Migration): Migration =
        let Migration.Migration(r) = m;
        Migration.Migration({ downSql = Some(downSql) | r })

    pub def version(m: Migration): Int32          = let Migration.Migration(r) = m; r#version
    pub def name(m: Migration): String            = let Migration.Migration(r) = m; r#name
    pub def sql(m: Migration): String             = let Migration.Migration(r) = m; r#sql
    pub def downSql(m: Migration): Option[String] = let Migration.Migration(r) = m; r#downSql

    ///
    /// Returns the SHA-256 hex digest of `sql(m)` for migration checksum drift detection.
    ///
    pub def checksum(m: Migration): String =
        Crypto.sha256Hex(sql(m))

    def ensureMigrationsTable(): Unit \ {Db, DbError} = {
        let _ = Db.executeSql(
            "CREATE TABLE IF NOT EXISTS _weft_migrations (" +
            "version INTEGER PRIMARY KEY, " +
            "name TEXT NOT NULL, " +
            "checksum TEXT, " +
            "applied_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)"
        );
        // Upgrade older `_weft_migrations` tables lacking the `checksum` column safely.
        // Wrapped in a nested `Db.transaction` (SAVEPOINT when already in a transaction)
        // so PostgreSQL does not abort an enclosing `runAllPostgres` transaction when
        // the column already exists!
        let _ = DbError.runToResult(() ->
            Db.transaction(() ->
                Db.executeSql("ALTER TABLE _weft_migrations ADD COLUMN checksum TEXT")
            )
        );
        ()
    }

    ///
    /// Applies all pending migrations in ascending `version` order, tracking applied
    /// versions and SHA-256 checksums in `_weft_migrations`. Safe and idempotent on startup.
    ///
    /// Automatically acquires a transaction-scoped `pg_advisory_xact_lock` when running
    /// against `Dialect.Postgres` so simultaneous container startups serialize DDL cleanly.
    ///
    /// Returns the list of newly applied migration versions.
    ///
    pub def runAll(migrations: List[Migration]): List[Int32] \ {Db, DbError} =
        match Db.dialect() {
            case Dialect.Postgres =>
                Db.transaction(() -> {
                    let _ = Db.querySql("SELECT pg_advisory_xact_lock(728391042)");
                    runPending(migrations)
                })
            case _ =>
                runPending(migrations)
        }

    def checkNoDuplicateVersions(migrations: List[Migration]): Unit \ DbError = {
        let _ = List.foldLeft((seen, m) -> {
            let v = version(m);
            match Map.get(v, seen) {
                case Some(prevName) =>
                    DbError.migrationFailed("Duplicate migration version ${v}: '${prevName}' and '${name(m)}'")
                case None =>
                    Map.insert(v, name(m), seen)
            }
        }, Map.empty(), migrations);
        ()
    }

    def runPending(migrations: List[Migration]): List[Int32] \ {Db, DbError} = {
        checkNoDuplicateVersions(migrations);
        ensureMigrationsTable();
        let appliedRows = Db.querySql("SELECT version FROM _weft_migrations");
        let appliedSet = List.foldLeft((acc, row) -> {
            let v = Row.requireInt("version", row);
            Set.insert(v, acc)
        }, Set.empty(), appliedRows);

        let sorted = List.sortBy(version, migrations);
        let pending = List.filter(m -> not Set.memberOf(version(m), appliedSet), sorted);

        List.filterMap(m -> {
            let v = version(m);
            let sum = checksum(m);
            let attempt = DbError.runToResult(() ->
                Db.transaction(() -> {
                    let alreadyApplied = Option.nonEmpty(
                        Db.queryOne(
                            "SELECT version FROM _weft_migrations WHERE version = ?",
                            SqlValue.int(v) :: Nil
                        )
                    );
                    if (alreadyApplied) {
                        None
                    } else {
                        let stmts = splitStatements(sql(m));
                        List.forEach(stmt -> {
                            let _ = Db.executeSql(stmt);
                            ()
                        }, stmts);
                        let _ = Db.execute(
                            "INSERT INTO _weft_migrations (version, name, checksum) VALUES (?, ?, ?)",
                            SqlValue.int(v) :: SqlValue.text(name(m)) :: SqlValue.text(sum) :: Nil
                        );
                        Some(v)
                    }
                })
            );
            match attempt {
                case Ok(appliedOpt) => appliedOpt
                case Err((Kind.ConstraintViolation, msg)) =>
                    let nowRecorded = Option.nonEmpty(
                        Db.queryOne(
                            "SELECT version FROM _weft_migrations WHERE version = ?",
                            SqlValue.int(v) :: Nil
                        )
                    );
                    if (nowRecorded) None else DbError.raise(Kind.ConstraintViolation, msg)
                case Err((kind, msg)) =>
                    DbError.raise(kind, msg)
            }
        }, pending)
    }

    ///
    /// Verifies that every previously applied migration's stored SHA-256 checksum matches
    /// the current SQL in `migrations`, detecting accidental edits to applied migrations.
    ///
    /// Returns `Ok(())` when clean, or `Err(mismatches)` listing each drifted migration.
    ///
    pub def verifyChecksums(migrations: List[Migration]): Result[List[String], Unit] \ {Db, DbError} = {
        ensureMigrationsTable();
        let byVersion = List.foldLeft((acc, m) -> Map.insert(version(m), m, acc), Map.empty(), migrations);
        let rows = Db.querySql("SELECT version, name, checksum FROM _weft_migrations ORDER BY version ASC");
        let drifts = List.filterMap(row -> {
            let v = Row.requireInt("version", row);
            let storedSumOpt = Row.optionalString("checksum", row);
            match (Map.get(v, byVersion), storedSumOpt) {
                case (Some(m), Some(stored)) if not String.isEmpty(stored) =>
                    let current = checksum(m);
                    if (stored == current) None
                    else Some("Migration v${v} (${name(m)}) checksum drift: expected ${stored}, got ${current}")
                case _ => None
            }
        }, rows);
        if (List.isEmpty(drifts)) Ok(()) else Err(drifts)
    }

    ///
    /// Returns the sorted list of currently applied migration version numbers.
    ///
    pub def appliedVersions(): List[Int32] \ {Db, DbError} = {
        ensureMigrationsTable();
        Db.queryMap("SELECT version FROM _weft_migrations ORDER BY version ASC", Nil, Row.requireInt("version"))
    }

    ///
    /// Returns the sorted list of migration versions in `migrations` that have not yet been applied.
    ///
    pub def pendingVersions(migrations: List[Migration]): List[Int32] \ {Db, DbError} = {
        let applied = List.toSet(appliedVersions());
        migrations
            |> List.sortBy(version)
            |> List.map(version)
            |> List.filter(v -> not Set.memberOf(v, applied))
    }

    ///
    /// Rolls back the single most recently applied migration using its `downSql`.
    /// Raises `DbError` if the migration definition or its `downSql` is missing.
    /// Returns `Some(rolledBackVersion)` or `None` if no migrations are applied.
    ///
    pub def rollbackLast(migrations: List[Migration]): Option[Int32] \ {Db, DbError} = {
        ensureMigrationsTable();
        let latestOpt = Db.queryOneMap(
            "SELECT version FROM _weft_migrations ORDER BY version DESC LIMIT 1",
            Nil,
            Row.requireInt("version")
        );
        match latestOpt {
            case None => None
            case Some(v) =>
                rollbackOne(v, migrations);
                Some(v)
        }
    }

    ///
    /// Rolls back all applied migrations with `version > targetVersion` in descending order,
    /// returning the list of rolled-back version numbers.
    ///
    pub def rollbackTo(targetVersion: Int32, migrations: List[Migration]): List[Int32] \ {Db, DbError} = {
        ensureMigrationsTable();
        let toUndo = Db.queryMap(
            "SELECT version FROM _weft_migrations WHERE version > ? ORDER BY version DESC",
            SqlValue.int(targetVersion) :: Nil,
            Row.requireInt("version")
        );
        List.map(v -> {
            rollbackOne(v, migrations);
            v
        }, toUndo)
    }

    def rollbackOne(v: Int32, migrations: List[Migration]): Unit \ {Db, DbError} =
        match List.find(m -> version(m) == v, migrations) {
            case None =>
                DbError.raise(Kind.MigrationFailed, "Cannot roll back migration v${v}: definition not provided")
            case Some(m) =>
                match downSql(m) {
                    case None =>
                        DbError.raise(Kind.MigrationFailed, "Cannot roll back migration v${v} (${name(m)}): no downSql defined")
                    case Some(down) =>
                        Db.transaction(() -> {
                            let stmts = splitStatements(down);
                            List.forEach(stmt -> {
                                let _ = Db.executeSql(stmt);
                                ()
                            }, stmts);
                            let _ = Db.execute(
                                "DELETE FROM _weft_migrations WHERE version = ?",
                                SqlValue.int(v) :: Nil
                            );
                            ()
                        })
                }
        }

    ///
    /// Splits a multi-statement SQL migration safely without splitting inside:
    /// - single-quoted string literals (`'a;b'`, `'it''s'`)
    /// - double-quoted identifiers (`"col;name"`)
    /// - PostgreSQL dollar-quoted strings (`$$ ... $$`, `$body$ ... $body$`)
    /// - line (`-- ...`) and block (`/* ... */`) comments
    /// - `BEGIN ... END` compound blocks (e.g. `CREATE TRIGGER ... BEGIN ...; END;`)
    ///
    pub def splitStatements(rawSql: String): List[String] = {
        let len = String.length(rawSql);
        def isWordChar(c: Char): Bool =
            Char.isLetterOrDigit(c) or c == '_';

        def matchKeywordAt(i: Int32, kw: String): Bool = {
            let kwLen = String.length(kw);
            if (i + kwLen > len)
                false
            else {
                let prevOk = i == 0 or not isWordChar(String.charAt(i - 1, rawSql));
                let nextOk = i + kwLen == len or not isWordChar(String.charAt(i + kwLen, rawSql));
                prevOk and nextOk and
                    String.toUpperCase(String.slice({start = i}, {end = i + kwLen}, rawSql)) == kw
            }
        };

        // Checks whether index `i` begins a PostgreSQL dollar-quote delimiter (`$$` or `$tag$`),
        // returning `Some(delimiter)` (including both `$` signs) if valid.
        def matchDollarTagAt(i: Int32): Option[String] =
            if (i >= len or String.charAt(i, rawSql) != '$')
                None
            else {
                def scan(j: Int32): Option[String] =
                    if (j >= len)
                        None
                    else {
                        let ch = String.charAt(j, rawSql);
                        if (ch == '$')
                            Some(String.slice({start = i}, {end = j + 1}, rawSql))
                        else if (isWordChar(ch) and (j > i + 1 or not Char.isAsciiDigit(ch)))
                            scan(j + 1)
                        else
                            None
                    };
                scan(i + 1)
            };

        def startsWithAt(i: Int32, needle: String): Bool = {
            let nLen = String.length(needle);
            if (i + nLen > len) false
            else String.slice({start = i}, {end = i + nLen}, rawSql) == needle
        };

        def isWsChar(c: Char): Bool = c == ' ' or c == '\t' or c == '\n' or c == '\r';

        def skipWsFrom(i: Int32): Int32 =
            if (i < len and isWsChar(String.charAt(i, rawSql))) skipWsFrom(i + 1) else i;

        def isTxBeginAt(i: Int32): Bool = {
            let afterBegin = skipWsFrom(i + 5);
            if (afterBegin >= len) true
            else if (String.charAt(afterBegin, rawSql) == ';') true
            else
                matchKeywordAt(afterBegin, "TRANSACTION") or
                matchKeywordAt(afterBegin, "DEFERRED") or
                matchKeywordAt(afterBegin, "IMMEDIATE") or
                matchKeywordAt(afterBegin, "EXCLUSIVE") or
                matchKeywordAt(afterBegin, "WORK")
        };

        def hasExecutableSql(chunk: String): Bool = {
            let cLen = String.length(chunk);
            def skipLine(j: Int32): Int32 =
                if (j >= cLen) cLen
                else if (String.charAt(j, chunk) == '\n') j + 1
                else skipLine(j + 1);
            def skipBlock(j: Int32, depth: Int32): Int32 =
                if (j >= cLen or depth <= 0) j
                else if (String.charAt(j, chunk) == '/' and j + 1 < cLen and String.charAt(j + 1, chunk) == '*')
                    skipBlock(j + 2, depth + 1)
                else if (String.charAt(j, chunk) == '*' and j + 1 < cLen and String.charAt(j + 1, chunk) == '/')
                    skipBlock(j + 2, depth - 1)
                else
                    skipBlock(j + 1, depth);
            def scan(j: Int32): Bool =
                if (j >= cLen) false
                else {
                    let ch = String.charAt(j, chunk);
                    if (isWsChar(ch)) scan(j + 1)
                    else if (ch == '-' and j + 1 < cLen and String.charAt(j + 1, chunk) == '-') scan(skipLine(j + 2))
                    else if (ch == '/' and j + 1 < cLen and String.charAt(j + 1, chunk) == '*') scan(skipBlock(j + 2, 1))
                    else true
                };
            scan(0)
        };

        def loop(
            i: Int32,
            stmtStart: Int32,
            inSingle: Bool,
            escapeSingle: Bool,
            inDouble: Bool,
            inLineComment: Bool,
            blockDepth: Int32,
            dollarTag: Option[String],
            beginDepth: Int32,
            caseDepth: Int32,
            acc: List[String]
        ): List[String] = {
            if (i >= len) {
                let tail = String.trim(String.slice({start = stmtStart}, {end = len}, rawSql));
                let finalAcc = if (String.isEmpty(tail) or not hasExecutableSql(tail)) acc else tail :: acc;
                List.reverse(finalAcc)
            } else {
                match dollarTag {
                    case Some(tag) =>
                        if (startsWithAt(i, tag))
                            loop(i + String.length(tag), stmtStart, false, false, false, false, 0, None, beginDepth, caseDepth, acc)
                        else
                            loop(i + 1, stmtStart, false, false, false, false, 0, Some(tag), beginDepth, caseDepth, acc)
                    case None =>
                        let c = String.charAt(i, rawSql);
                        if (inLineComment) {
                            if (c == '\n')
                                loop(i + 1, stmtStart, false, false, false, false, 0, None, beginDepth, caseDepth, acc)
                            else
                                loop(i + 1, stmtStart, false, false, false, true, 0, None, beginDepth, caseDepth, acc)
                        } else if (blockDepth > 0) {
                            if (c == '/' and i + 1 < len and String.charAt(i + 1, rawSql) == '*')
                                loop(i + 2, stmtStart, false, false, false, false, blockDepth + 1, None, beginDepth, caseDepth, acc)
                            else if (c == '*' and i + 1 < len and String.charAt(i + 1, rawSql) == '/')
                                loop(i + 2, stmtStart, false, false, false, false, blockDepth - 1, None, beginDepth, caseDepth, acc)
                            else
                                loop(i + 1, stmtStart, false, false, false, false, blockDepth, None, beginDepth, caseDepth, acc)
                        } else if (inSingle) {
                            if (escapeSingle and c == '\\' and i + 1 < len)
                                loop(i + 2, stmtStart, true, true, false, false, 0, None, beginDepth, caseDepth, acc)
                            else if (c == '\'' and i + 1 < len and String.charAt(i + 1, rawSql) == '\'')
                                loop(i + 2, stmtStart, true, escapeSingle, false, false, 0, None, beginDepth, caseDepth, acc)
                            else if (c == '\'')
                                loop(i + 1, stmtStart, false, false, false, false, 0, None, beginDepth, caseDepth, acc)
                            else
                                loop(i + 1, stmtStart, true, escapeSingle, false, false, 0, None, beginDepth, caseDepth, acc)
                        } else if (inDouble) {
                            if (c == '"' and i + 1 < len and String.charAt(i + 1, rawSql) == '"')
                                loop(i + 2, stmtStart, false, false, true, false, 0, None, beginDepth, caseDepth, acc)
                            else if (c == '"')
                                loop(i + 1, stmtStart, false, false, false, false, 0, None, beginDepth, caseDepth, acc)
                            else
                                loop(i + 1, stmtStart, false, false, true, false, 0, None, beginDepth, caseDepth, acc)
                        } else if (c == '-' and i + 1 < len and String.charAt(i + 1, rawSql) == '-') {
                            loop(i + 2, stmtStart, false, false, false, true, 0, None, beginDepth, caseDepth, acc)
                        } else if (c == '/' and i + 1 < len and String.charAt(i + 1, rawSql) == '*') {
                            loop(i + 2, stmtStart, false, false, false, false, 1, None, beginDepth, caseDepth, acc)
                        } else if ((c == 'E' or c == 'e') and i + 1 < len and String.charAt(i + 1, rawSql) == '\'' and
                                   (i == 0 or not isWordChar(String.charAt(i - 1, rawSql)))) {
                            loop(i + 2, stmtStart, true, true, false, false, 0, None, beginDepth, caseDepth, acc)
                        } else if (c == '\'') {
                            loop(i + 1, stmtStart, true, false, false, false, 0, None, beginDepth, caseDepth, acc)
                        } else if (c == '"') {
                            loop(i + 1, stmtStart, false, false, true, false, 0, None, beginDepth, caseDepth, acc)
                        } else if (c == '$') {
                            match matchDollarTagAt(i) {
                                case Some(tag) =>
                                    loop(i + String.length(tag), stmtStart, false, false, false, false, 0, Some(tag), beginDepth, caseDepth, acc)
                                case None =>
                                    loop(i + 1, stmtStart, false, false, false, false, 0, None, beginDepth, caseDepth, acc)
                            }
                        } else if (matchKeywordAt(i, "BEGIN") and not isTxBeginAt(i)) {
                            loop(i + 5, stmtStart, false, false, false, false, 0, None, beginDepth + 1, caseDepth, acc)
                        } else if (beginDepth > 0 and matchKeywordAt(i, "CASE")) {
                            loop(i + 4, stmtStart, false, false, false, false, 0, None, beginDepth, caseDepth + 1, acc)
                        } else if (beginDepth > 0 and matchKeywordAt(i, "END")) {
                            if (caseDepth > 0)
                                loop(i + 3, stmtStart, false, false, false, false, 0, None, beginDepth, caseDepth - 1, acc)
                            else
                                loop(i + 3, stmtStart, false, false, false, false, 0, None, beginDepth - 1, 0, acc)
                        } else if (c == ';' and beginDepth == 0) {
                            let chunk = String.trim(String.slice({start = stmtStart}, {end = i}, rawSql));
                            let nextAcc = if (String.isEmpty(chunk) or not hasExecutableSql(chunk)) acc else chunk :: acc;
                            loop(i + 1, i + 1, false, false, false, false, 0, None, 0, 0, nextAcc)
                        } else {
                            loop(i + 1, stmtStart, false, false, false, false, 0, None, beginDepth, caseDepth, acc)
                        }
                }
            }
        };
        loop(0, 0, false, false, false, false, 0, None, 0, 0, Nil)
    }

}
