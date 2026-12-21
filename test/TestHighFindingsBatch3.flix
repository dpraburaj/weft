mod TestHighFindingsBatch3 {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Weft.Db
    use Weft.Db.Jdbc
    use Weft.Db.Postgres
    use Weft.Db.Sqlite
    use Weft.DbError
    use Weft.Migration
    use Weft.Page
    use Weft.Row
    use Weft.Sql.Dialect
    use Weft.Sql.Dialect.SqlType
    use Weft.Sql.Expr.SortDir
    use Weft.Sql.Query
    use Weft.Sql.Schema
    use Weft.SqlValue

    def runMemDb(f: Unit -> a \ ef): Result[(DbError.Kind, String), a] \ (ef - {Db, DbError}) + IO =
        match Sqlite.open(Sqlite.inMemoryConfig()) {
            case Err(msg) => Err((DbError.Kind.ConnectionFailed, msg))
            case Ok(db) =>
                let res = run {
                    Sqlite.runWith(db, f)
                } with DbError.runToResult;
                Sqlite.close(db);
                res
        }

    @Test
    def testRowFirstInt64AndInsertAndGetIdFixes(): Unit \ {Assert, IO} = {
        let res = runMemDb(() -> {
            let _ = Db.executeSql("CREATE TABLE items (id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT UNIQUE, label TEXT)");

            // Row.firstInt64 must read true SQL column 1, not alphabetically first column!
            let _ = Db.executeSql("INSERT INTO items (code, label) VALUES ('a', 'first'), ('b', 'second')");
            let r = Db.queryOne("SELECT 99 AS z_total, 1 AS a_active", Nil);
            assertEq(expected = Some(99i64), Option.flatMap(Row.firstInt64, r));

            // doInsertAndGetIdSqlite: ON CONFLICT DO NOTHING must return 0 (not stale last_insert_rowid())
            let id1 = Db.insertAndGetId(
                "INSERT INTO items (code, label) VALUES (?, ?) ON CONFLICT(code) DO NOTHING",
                SqlValue.text("c") :: SqlValue.text("third") :: Nil
            );
            assertTrue(id1 > 0i64);

            let dupId = Db.insertAndGetId(
                "INSERT INTO items (code, label) VALUES (?, ?) ON CONFLICT(code) DO NOTHING",
                SqlValue.text("c") :: SqlValue.text("duplicate") :: Nil
            );
            assertEq(expected = 0i64, dupId);

            // INSERT ... RETURNING id works cleanly via insertAndGetId on SQLite too
            let retId = Db.insertAndGetId(
                "INSERT INTO items (code, label) VALUES (?, ?) RETURNING id",
                SqlValue.text("d") :: SqlValue.text("fourth") :: Nil
            );
            assertTrue(retId > id1);

            // RETURNING * where non-id text column is column 1 still picks the "id" column
            let _ = Db.executeSql("CREATE TABLE widgets (name TEXT, id INTEGER PRIMARY KEY AUTOINCREMENT)");
            let widgetId = Db.insertAndGetId(
                "INSERT INTO widgets (name) VALUES (?) RETURNING *",
                SqlValue.text("alpha") :: Nil
            );
            assertEq(expected = 1i64, widgetId);
            ()
        });
        assertTrue(Result.isOk(res))
    }

    @Test
    def testHasReturningClauseEdgeCases(): Unit \ Assert = {
        assertTrue(Jdbc.hasReturningClause("INSERT INTO t (x) VALUES (?) RETURNING id"));
        assertTrue(Jdbc.hasReturningClause("INSERT INTO t (x) VALUES (?) RETURNING(id)"));
        assertTrue(Jdbc.hasReturningClause("INSERT INTO t (x) VALUES (?)\nRETURNING *"));
        // Inside comments, literals, dollar quotes, or CTE parentheses must NOT trigger
        assertFalse(Jdbc.hasReturningClause("INSERT INTO t (x) VALUES ('returning id')"));
        assertFalse(Jdbc.hasReturningClause("INSERT INTO t (x) VALUES (E'it\\'s returning id')"));
        assertFalse(Jdbc.hasReturningClause("INSERT INTO t (x) VALUES ($$returning id$$)"));
        assertFalse(Jdbc.hasReturningClause("INSERT INTO t (x) VALUES (?) -- returning id"));
        assertFalse(Jdbc.hasReturningClause("INSERT INTO t (x) VALUES (?) /* /* nested */ returning id */"));
        assertFalse(Jdbc.hasReturningClause("WITH d AS (DELETE FROM old RETURNING id) INSERT INTO t (x) SELECT id FROM d"));
        // Outer RETURNING after CTE RETURNING DOES trigger
        assertTrue(Jdbc.hasReturningClause("WITH d AS (DELETE FROM old RETURNING id) INSERT INTO t (x) SELECT id FROM d RETURNING id"))
    }

    @Test
    def testSqliteReentrantRunWithAndReadOnlyClassifier(): Unit \ {Assert, IO} = {
        // Read-only SQL classification with comments, CTEs, and PRAGMAs
        assertTrue(Sqlite.isReadOnlySql("-- leading comment\nSELECT 1"));
        assertTrue(Sqlite.isReadOnlySql("/* block comment */\n-- line comment\nSELECT * FROM t"));
        assertTrue(Sqlite.isReadOnlySql("WITH cte AS (SELECT 1) SELECT * FROM cte"));
        assertFalse(Sqlite.isReadOnlySql("WITH cte AS (SELECT 1) DELETE\nFROM t"));
        assertFalse(Sqlite.isReadOnlySql("WITH cte AS (SELECT 1) UPDATE\tt SET x = 1"));
        assertFalse(Sqlite.isReadOnlySql("WITH cte AS (SELECT 1) INSERT INTO t VALUES (1)"));
        assertFalse(Sqlite.isReadOnlySql("PRAGMA wal_checkpoint(FULL)"));
        assertFalse(Sqlite.isReadOnlySql("PRAGMA journal_mode = DELETE"));

        // Re-entrant Sqlite.runWith inside an active transaction:
        // inner reads see uncommitted outer writes, and inner savepoint rollback must NOT nuke outer tx!
        match Sqlite.open(Sqlite.inMemoryConfig()) {
            case Err(e) => Assert.fail("open failed: ${e}")
            case Ok(db) =>
                let res = run {
                    Sqlite.runWith(db, () -> {
                        let _ = Db.executeSql("CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL)");
                        Db.transaction(() -> {
                            let _ = Db.execute("INSERT INTO notes (body) VALUES (?)", SqlValue.text("outer") :: Nil);
                            // Re-entrant runWith on same thread
                            let seenInInner = Sqlite.runWith(db, () -> {
                                let cnt = Db.queryScalarInt64("SELECT COUNT(*) FROM notes", Nil);
                                // Start an inner tx that fails and rolls back only its own savepoint
                                let innerErr = DbError.runToResult(() ->
                                    Db.transaction(() -> {
                                        let _ = Db.execute("INSERT INTO notes (body) VALUES (?)", SqlValue.text("inner-rolled-back") :: Nil);
                                        DbError.raise(DbError.Kind.QueryFailed, "abort inner")
                                    })
                                );
                                assertTrue(Result.isErr(innerErr));
                                cnt
                            });
                            assertEq(expected = Some(1i64), seenInInner);
                            let _ = Db.execute("INSERT INTO notes (body) VALUES (?)", SqlValue.text("outer-after") :: Nil);
                            ()
                        });
                        Db.queryMap("SELECT body FROM notes ORDER BY id", Nil, Row.requireString("body"))
                    })
                } with DbError.runToResult;
                Sqlite.close(db);
                assertEq(expected = Ok("outer" :: "outer-after" :: Nil), res)
        };

        // Shared in-memory URI (mode=memory) must not try to open a broken WAL reader pool
        let memUriCfg = Sqlite.fileConfig("file:weft_batch3_mem?mode=memory&cache=shared");
        match Sqlite.open(memUriCfg) {
            case Err(e) => Assert.fail("open mode=memory failed: ${e}")
            case Ok(db) =>
                let check = run {
                    Sqlite.runWith(db, () -> {
                        let _ = Db.executeSql("CREATE TABLE t (x INTEGER)");
                        let _ = Db.executeSql("INSERT INTO t (x) VALUES (7)");
                        Db.queryScalarInt64("SELECT x FROM t", Nil)
                    })
                } with DbError.runToResult;
                Sqlite.close(db);
                assertEq(expected = Ok(Some(7i64)), check)
        }
    }

    @Test
    def testPostgresDatabaseUrlParsingAndOverridePrecedence(): Unit \ Assert = {
        // Underscore hostname (Docker Compose service names)
        match Postgres.fromDatabaseUrl("postgres://app:secret@pg_primary:5432/mydb") {
            case Err(e) => Assert.fail("underscore host rejected: ${e}")
            case Ok(cfg) =>
                assertEq(expected = "jdbc:postgresql://pg_primary:5432/mydb", Postgres.jdbcUrl(cfg));
                assertEq(expected = "app", Postgres.username(cfg));
                assertEq(expected = "secret", Postgres.password(cfg))
        };

        // Multi-host HA URL
        match Postgres.fromDatabaseUrl("postgresql://u:p@db1:5432,db2:5432/prod?targetServerType=primary") {
            case Err(e) => Assert.fail("multi-host rejected: ${e}")
            case Ok(cfg) =>
                assertEq(expected = "jdbc:postgresql://db1:5432,db2:5432/prod?targetServerType=primary", Postgres.jdbcUrl(cfg))
        };

        // Encoded '?' in database name must remain percent-encoded (no JDBC parameter injection)
        match Postgres.fromDatabaseUrl("postgres://u:p@db.local:5432/app%3Fsslmode%3Ddisable") {
            case Err(e) => Assert.fail("encoded dbname rejected: ${e}")
            case Ok(cfg) =>
                assertEq(expected = "jdbc:postgresql://db.local:5432/app%3Fsslmode%3Ddisable", Postgres.jdbcUrl(cfg))
        };

        // Builder overrides strip conflicting query params from jdbcUrl so driver won't silently ignore them
        match Postgres.fromDatabaseUrl("postgres://u:p@db.local:5432/app?sslmode=disable&ApplicationName=old&connectTimeout=1&prepareThreshold=5") {
            case Err(e) => Assert.fail("parse failed: ${e}")
            case Ok(cfg) =>
                let overridden = cfg
                    |> Postgres.withSslMode("verify-full")
                    |> Postgres.withApplicationName("weft-prod")
                    |> Postgres.withConnectTimeoutSec(15);
                assertEq(expected = "jdbc:postgresql://db.local:5432/app?prepareThreshold=5", Postgres.jdbcUrl(overridden));
                assertEq(expected = Some("verify-full"), Postgres.sslMode(overridden));
                assertEq(expected = "weft-prod", Postgres.applicationName(overridden));
                assertEq(expected = 15, Postgres.connectTimeoutSec(overridden))
        }
    }

    @Test
    def testMigrationSplitStatementsEdgeCases(): Unit \ Assert = {
        // Transaction BEGIN; ... COMMIT; must split cleanly (not treat BEGIN as a trigger block)
        let txStmts = Migration.splitStatements("BEGIN TRANSACTION; INSERT INTO a VALUES (1); COMMIT; SELECT 1;");
        assertEq(expected = 4, List.length(txStmts));

        // Trigger with CASE ... END inside BEGIN ... END must stay a single statement!
        let trigSql =
            "CREATE TRIGGER tr_upd AFTER UPDATE ON items BEGIN " +
            "UPDATE audit SET kind = CASE WHEN NEW.x > 0 THEN 'pos' ELSE 'neg' END; " +
            "INSERT INTO log VALUES (NEW.id); " +
            "END; " +
            "CREATE INDEX idx_items ON items(x);";
        let trigStmts = Migration.splitStatements(trigSql);
        assertEq(expected = 2, List.length(trigStmts));

        // E'...' backslash-escaped quotes, nested block comments, and trailing comment-only chunk
        let trickySql =
            "SELECT E'it\\'s; fine'; /* outer /* inner ; */ still comment */ SELECT 2; -- trailing comment only";
        let trickyStmts = Migration.splitStatements(trickySql);
        assertEq(expected = 2, List.length(trickyStmts))
    }

    @Test
    def testSchemaVerifyWildcardEscapingCompositePkAndQualifiedName(): Unit \ {Assert, IO} = {
        let res = runMemDb(() -> {
            // User table matching unescaped LIKE '_weft_%' or 'sqlite_%' MUST be flagged by verifyAllStrict!
            let _ = Db.executeSql("CREATE TABLE aweftXdata (id INTEGER PRIMARY KEY)");
            let _ = Db.executeSql("CREATE TABLE sqliteXlog (id INTEGER PRIMARY KEY)");
            let _ = Db.executeSql("CREATE TABLE memberships (org_id INTEGER, user_id INTEGER, PRIMARY KEY (org_id, user_id))");

            let membershipsDef = Schema.createTable("memberships")
                |> Schema.column(Schema.col("org_id", SqlType.Int))
                |> Schema.column(Schema.col("user_id", SqlType.Int))
                |> Schema.primaryKeyCols("org_id" :: "user_id" :: Nil);

            // Composite PK columns are implicitly NOT NULL in SQLite; Schema.verify must accept them
            assertEq(expected = Ok(()), Schema.verify(membershipsDef));

            // Schema-qualified table name (`main.memberships`) works cleanly
            let qualifiedDef = Schema.createTable("main.memberships")
                |> Schema.column(Schema.col("org_id", SqlType.Int))
                |> Schema.column(Schema.col("user_id", SqlType.Int))
                |> Schema.primaryKeyCols("org_id" :: "user_id" :: Nil);
            assertEq(expected = Ok(()), Schema.verify(qualifiedDef));

            // verifyAllStrict must report BOTH aweftXdata and sqliteXlog as unexpected tables!
            match Schema.verifyAllStrict(membershipsDef :: Nil, Nil) {
                case Ok(_) => Assert.fail("Expected unexpected tables aweftXdata and sqliteXlog to be reported")
                case Err(drifts) =>
                    let joined = String.intercalate("\n", drifts);
                    assertTrue(String.contains({substr = "aweftXdata"}, joined));
                    assertTrue(String.contains({substr = "sqliteXlog"}, joined))
            }
        });
        assertTrue(Result.isOk(res))
    }

    @Test
    def testPageOffsetQueryOffsetCompoundKeysetAndDialect(): Unit \ {Assert, IO} = {
        // Page.offset must not overflow to negative Int32
        assertEq(expected = Int32.maxValue(), Page.offset(100000000, 100));

        // Dialect.formatPlaceholders skips $$...$$, E'...', nested /* */, and preserves PG ?| / ?&
        let pgSql = Dialect.formatPlaceholders(
            Dialect.Postgres,
            "SELECT ?, $$is it?$$, E'it\\'s ?', /* /* ? */ ? */ data ?| ? AND data ?& ?"
        );
        assertEq(
            expected = "SELECT $1, $$is it?$$, E'it\\'s ?', /* /* ? */ ? */ data ?| $2 AND data ?& $3",
            pgSql
        );

        // Dialect.formatLiteralWith handles Postgres bytea and non-finite floats
        let blobLit = Dialect.formatLiteralWith(Dialect.Postgres, SqlValue.blob(Vector#{10i8, -1i8}));
        assertEq(expected = "E'\\\\x0aff'::bytea", blobLit);
        assertEq(expected = "NULL", Dialect.formatLiteralWith(Dialect.Postgres, SqlValue.float(Float64.nan())));
        assertEq(expected = "NULL", Dialect.formatLiteralWith(Dialect.Postgres, SqlValue.float(Float64.positiveInfinity())));

        // Execution tests on SQLite: bare offset without limit, compound with inner limit/orderBy,
        // keysetPaginateWith max perPage, and keysetPaginateTieBreakWith duplicate sort keys
        let res = runMemDb(() -> {
            let _ = Db.executeSql("CREATE TABLE events (id INTEGER PRIMARY KEY, ts INTEGER NOT NULL, label TEXT NOT NULL)");
            let _ = Db.executeSql("INSERT INTO events (id, ts, label) VALUES (1, 100, 'e1'), (2, 100, 'e2'), (3, 100, 'e3'), (4, 200, 'e4')");

            // Bare offset without limit compiles to `LIMIT -1 OFFSET ?` on SQLite
            let skipped = Query.table("events")
                |> Query.columns("id" :: Nil)
                |> Query.orderBy("id", SortDir.Asc)
                |> Query.offset(2)
                |> Query.fetchAllWith(Row.requireInt("id"));
            assertEq(expected = 3 :: 4 :: Nil, skipped);

            // Compound query where branches have their own ORDER BY / LIMIT executes cleanly on SQLite
            let branch1 = Query.table("events")
                |> Query.columns("id" :: Nil)
                |> Query.orderBy("id", SortDir.Asc)
                |> Query.limit(1);
            let branch2 = Query.table("events")
                |> Query.columns("id" :: Nil)
                |> Query.orderBy("id", SortDir.Desc)
                |> Query.limit(1);
            let combined = branch1
                |> Query.unionAll(branch2)
                |> Query.fetchAllWith(Row.requireInt("id"));
            assertEq(expected = 1 :: 4 :: Nil, combined);

            // keysetPaginateWith does not overflow when perPage == Int32.maxValue() and ignores stale offset
            let noneInt: Option[Int32] = None;
            let ksMax = Query.table("events")
                |> Query.offset(10)
                |> Query.keysetPaginateWith("id", SortDir.Asc, Int32.maxValue(), noneInt, i -> "${i}", Row.requireInt("id"));
            assertEq(expected = 1 :: 2 :: 3 :: 4 :: Nil, Page.keysetItems(ksMax));
            assertFalse(Page.keysetHasMore(ksMax));

            // keysetPaginateTieBreakWith does not skip duplicate `ts` rows across pages
            let nonePair: Option[(Int32, Int32)] = None;
            let p1 = Query.table("events")
                |> Query.keysetPaginateTieBreakWith(
                    "ts", "id", SortDir.Asc, 2, nonePair,
                    match (ts, id) -> "${ts}:${id}",
                    r -> (Row.requireInt("ts", r), Row.requireInt("id", r))
                );
            assertEq(expected = (100, 1) :: (100, 2) :: Nil, Page.keysetItems(p1));
            assertTrue(Page.keysetHasMore(p1));

            let p2 = Query.table("events")
                |> Query.keysetPaginateTieBreakWith(
                    "ts", "id", SortDir.Asc, 2, Some((100, 2)),
                    match (ts, id) -> "${ts}:${id}",
                    r -> (Row.requireInt("ts", r), Row.requireInt("id", r))
                );
            assertEq(expected = (100, 3) :: (200, 4) :: Nil, Page.keysetItems(p2));
            assertFalse(Page.keysetHasMore(p2));
            ()
        });
        assertTrue(Result.isOk(res));

        // Verify Query.fetchRows keeps '?' placeholders (not '$1') even under Dialect.Postgres JDBC
        region rc {
            let capturedSql = Ref.fresh(rc, "");
            let _ = run {
                Db.runMockWithDialect(
                    Dialect.Postgres,
                    (sql, _) -> { Ref.put(sql, capturedSql); Nil },
                    (_, _) -> 0,
                    (_, _) -> 0i64,
                    () -> Query.table("users") |> Query.whereEq("id", 42) |> Query.fetchRows
                )
            } with DbError.runToResult;
            assertEq(expected = "SELECT * FROM users WHERE id = ?", Ref.get(capturedSql))
        }
    }

}
