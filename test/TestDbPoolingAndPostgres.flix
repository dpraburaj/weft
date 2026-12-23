mod TestDbPoolingAndPostgres {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Weft.Behavior
    use Weft.BehaviorRunner
    use Weft.Cache
    use Weft.Db
    use Weft.Db.ConnectionPool
    use Weft.Db.Jdbc
    use Weft.Db.Postgres
    use Weft.Db.Sqlite
    use Weft.DbError
    use Weft.DbError.Kind
    use Weft.DbTest
    use Weft.Job
    use Weft.JobQueue
    use Util.Json.FromJson
    use Util.Json.Json.{JObject, JString}
    use Weft.JobStore
    use Weft.Migration
    use Weft.RateLimiter
    use Weft.Response
    use Weft.Row
    use Weft.ScheduleStore
    use Weft.Session
    use Weft.SessionStore
    use Weft.Sql.Dialect
    use Weft.Sql.Insert
    use Weft.Sql.Query
    use Weft.Sql.Schema
    use Weft.SqlValue

    import java.io.{File => JFile}
    import java.lang.Runnable
    import java.lang.System
    import java.lang.Thread
    import java.sql.SQLException
    import java.util.Objects
    import java.util.Properties
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.TimeUnit
    import org.sqlite.JDBC

    def makeTempDbPath(tag: String): String \ IO = {
        let dir = System.getProperty("java.io.tmpdir");
        let f = new JFile(dir, "weft-${tag}-${System.nanoTime()}.db");
        f.getAbsolutePath()
    }

    def cleanupSqliteFiles(path: String): Unit \ IO = {
        let _ = (new JFile(path)).delete();
        let _ = (new JFile("${path}-wal")).delete();
        let _ = (new JFile("${path}-shm")).delete();
        ()
    }

    // =========================================================================
    // 1. Generic ConnectionPool: Pre-warm, Borrow/Release, Timeout, Discard, Stats
    // =========================================================================

    @Test
    def testConnectionPoolLifecycleTimeoutDiscardAndStats(): Unit \ {Assert, IO} = {
        let dbPath = makeTempDbPath("pool");
        let jdbcUrl = "jdbc:sqlite:${dbPath}";
        let factory = () -> {
            let driver = new JDBC();
            let conn = driver.connect(jdbcUrl, new Properties());
            Ok(conn)
        };
        let cfg = ConnectionPool.config(2)
            |> ConnectionPool.withMinIdle(1)
            |> ConnectionPool.withAcquireTimeoutMs(80i64)
            |> ConnectionPool.withValidationTimeoutSec(0);

        match ConnectionPool.open(cfg, factory) {
            case Err(msg) =>
                cleanupSqliteFiles(dbPath);
                Assert.fail("Failed to open ConnectionPool: ${msg}")
            case Ok(pool) =>
                let s0 = ConnectionPool.stats(pool);
                assertEq(expected = 2, ConnectionPool.statsMaxConnections(s0));
                assertEq(expected = 0, ConnectionPool.activeConnections(s0));
                assertEq(expected = 1, ConnectionPool.idleConnections(s0));
                assertEq(expected = 1i64, ConnectionPool.totalCreated(s0));
                assertFalse(ConnectionPool.isClosed(s0));
                assertEq(expected = Ok(2), FromJson.decodeAtKey("maxConnections", ConnectionPool.statsToJson(s0)));

                // Borrow 2 connections (reuses 1 pre-warmed, creates 1 new)
                let c1 = match ConnectionPool.borrow(pool) {
                    case Ok(c) => c
                    case Err((_, e)) => Assert.fail("Borrow 1 failed: ${e}"); unreachable!()
                };
                let c2 = match ConnectionPool.borrow(pool) {
                    case Ok(c) => c
                    case Err((_, e)) => Assert.fail("Borrow 2 failed: ${e}"); unreachable!()
                };
                let s1 = ConnectionPool.stats(pool);
                assertEq(expected = 2, ConnectionPool.activeConnections(s1));
                assertEq(expected = 0, ConnectionPool.idleConnections(s1));
                assertEq(expected = 2i64, ConnectionPool.totalCreated(s1));

                // 3rd borrow times out cleanly
                match ConnectionPool.borrow(pool) {
                    case Err((Kind.ConnectionFailed, msg)) =>
                        assertTrue(String.contains({substr = "Timed out"}, msg))
                    case _ =>
                        Assert.fail("Expected ConnectionFailed timeout when pool exhausted")
                };

                // Release c1 -> returned to idle and reused on next borrow (totalCreated stays 2)
                ConnectionPool.release(pool, c1);
                assertEq(expected = 1, ConnectionPool.activeConnections(ConnectionPool.stats(pool)));
                assertEq(expected = 1, ConnectionPool.idleConnections(ConnectionPool.stats(pool)));

                let c1Again = match ConnectionPool.borrow(pool) {
                    case Ok(c) => c
                    case Err((_, e)) => Assert.fail("Borrow reuse failed: ${e}"); unreachable!()
                };
                assertEq(expected = 2i64, ConnectionPool.totalCreated(ConnectionPool.stats(pool)));

                // Evict c2 -> closes it and frees permit so next borrow opens a fresh connection (#3)
                ConnectionPool.evict(pool, c2);
                let c3 = match ConnectionPool.borrow(pool) {
                    case Ok(c) => c
                    case Err((_, e)) => Assert.fail("Borrow replacement failed: ${e}"); unreachable!()
                };
                assertEq(expected = 3i64, ConnectionPool.totalCreated(ConnectionPool.stats(pool)));

                ConnectionPool.release(pool, c1Again);
                ConnectionPool.release(pool, c3);
                ConnectionPool.close(pool);
                assertTrue(ConnectionPool.isClosed(ConnectionPool.stats(pool)));

                // Closed pool rejects future borrows
                match ConnectionPool.borrow(pool) {
                    case Err((Kind.ConnectionFailed, _)) => ()
                    case _ => Assert.fail("Expected ConnectionFailed on closed pool")
                };
                cleanupSqliteFiles(dbPath)
        }
    }

    // =========================================================================
    // 2. Shared Pooled JDBC Engine: Pinning, Nested Savepoints, Leak Cleanup & SQLSTATE
    // =========================================================================

    @Test
    def testJdbcRunPooledDbTransactionsSavepointsLeakCleanupAndSqlState(): Unit \ {Assert, IO} = {
        // SQLSTATE classification unit checks (PostgreSQL & standard SQLSTATE codes)
        assertEq(
            expected = Kind.ConstraintViolation,
            fst(Jdbc.classifySqlException(new SQLException("duplicate key value violates unique constraint", "23505")))
        );
        assertEq(
            expected = Kind.ConnectionFailed,
            fst(Jdbc.classifySqlException(new SQLException("connection failure", "08006")))
        );
        assertEq(
            expected = Kind.TransactionFailed,
            fst(Jdbc.classifySqlException(new SQLException("could not serialize access", "40001")))
        );
        assertEq(
            expected = Kind.QueryFailed,
            fst(Jdbc.classifySqlException(new SQLException("undefined table", "42P01")))
        );

        let dbPath = makeTempDbPath("pooled-jdbc");
        let jdbcUrl = "jdbc:sqlite:${dbPath}";
        let factory = () -> {
            let driver = new JDBC();
            let conn = driver.connect(jdbcUrl, new Properties());
            let st = conn.createStatement();
            let _ = st.execute("PRAGMA journal_mode = WAL");
            let _ = st.execute("PRAGMA busy_timeout = 5000");
            Jdbc.safeCloseStmt(st);
            Ok(conn)
        };
        let cfg = ConnectionPool.config(4) |> ConnectionPool.withMinIdle(1) |> ConnectionPool.withValidationTimeoutSec(0);

        match ConnectionPool.open(cfg, factory) {
            case Err(msg) =>
                cleanupSqliteFiles(dbPath);
                Assert.fail("Failed to open pool: ${msg}")
            case Ok(pool) =>
                let res = DbError.runToResult(() ->
                    Jdbc.runPooledDb(Dialect.Sqlite, true, Jdbc.doInsertAndGetIdSqlite, pool, () -> {
                        let _ = Db.executeSql("CREATE TABLE accounts (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE)");
                        let id1 = Db.insertAndGetId("INSERT INTO accounts (name) VALUES (?)", SqlValue.text("alice") :: Nil);
                        assertEq(expected = 1i64, id1);

                        // Nested savepoint isolates inner duplicate-key error
                        Db.transaction(() -> {
                            let _ = Db.execute("INSERT INTO accounts (name) VALUES (?)", SqlValue.text("bob") :: Nil);
                            let innerErr = DbError.runToResult(() ->
                                Db.transaction(() -> {
                                    let _ = Db.execute("INSERT INTO accounts (name) VALUES (?)", SqlValue.text("charlie") :: Nil);
                                    let _ = Db.execute("INSERT INTO accounts (name) VALUES (?)", SqlValue.text("alice") :: Nil);
                                    ()
                                })
                            );
                            match innerErr {
                                case Err((Kind.ConstraintViolation, _)) => ()
                                case _ => Assert.fail("Expected ConstraintViolation inside nested savepoint")
                            };
                            let _ = Db.execute("INSERT INTO accounts (name) VALUES (?)", SqlValue.text("dave") :: Nil);
                            ()
                        });

                        let names = Db.queryMap("SELECT name FROM accounts ORDER BY name ASC", Nil, Row.requireString("name"));
                        assertEq(expected = "alice" :: "bob" :: "dave" :: Nil, names)
                    })
                );
                assertTrue(Result.isOk(res));

                // Uncommitted manual beginTx is automatically rolled back & returned on scope exit (zero leaks!)
                let _ = DbError.runToResult(() ->
                    Jdbc.runPooledDb(Dialect.Sqlite, true, Jdbc.doInsertAndGetIdSqlite, pool, () -> {
                        Db.beginTx();
                        let _ = Db.execute("INSERT INTO accounts (name) VALUES (?)", SqlValue.text("leaked") :: Nil);
                        ()
                    })
                );
                assertEq(expected = 0, ConnectionPool.activeConnections(ConnectionPool.stats(pool)));
                let namesAfter = DbError.runToResult(() ->
                    Jdbc.runPooledDb(Dialect.Sqlite, true, Jdbc.doInsertAndGetIdSqlite, pool, () ->
                        Db.queryMap("SELECT name FROM accounts ORDER BY name ASC", Nil, Row.requireString("name"))
                    )
                );
                assertEq(expected = Ok("alice" :: "bob" :: "dave" :: Nil), namesAfter);

                ConnectionPool.close(pool);
                cleanupSqliteFiles(dbPath)
        }
    }

    // =========================================================================
    // 3. SQLite WAL Concurrent Reader Pool (Parallel Reads During Open Write Tx!)
    // =========================================================================

    @Test
    def testSqliteWalConcurrentReaderPoolAndInTxReadYourWrites(): Unit \ {Assert, IO} = {
        let dbPath = makeTempDbPath("wal-readers");
        let cfg = Sqlite.fileConfig(dbPath) |> Sqlite.withReadPoolSize(4);

        match Sqlite.open(cfg) {
            case Err(msg) =>
                cleanupSqliteFiles(dbPath);
                Assert.fail("Failed to open WAL SQLite DB: ${msg}")
            case Ok(db) =>
                // Reader pool is active and ping succeeds
                match Sqlite.readerPoolStats(db) {
                    case None => Assert.fail("Expected WAL reader pool stats")
                    case Some(st) => assertEq(expected = 4, ConnectionPool.statsMaxConnections(st))
                };
                assertEq(expected = Ok(()), Sqlite.ping(db));

                // Seed initial row
                let seedRes = DbError.runToResult(() -> Sqlite.runWith(db, () -> {
                    let _ = Db.executeSql("CREATE TABLE items (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL)");
                    let _ = Db.execute("INSERT INTO items (title) VALUES (?)", SqlValue.text("initial") :: Nil);
                    ()
                }));
                assertTrue(Result.isOk(seedRes));

                // Open a write transaction on thread A and hold it open while thread B reads concurrently via WAL reader pool!
                let txStarted = new CountDownLatch(1);
                let readerDone = new CountDownLatch(1);
                let inTxCountRef = unsafe Write[Global] as IO { Ref.fresh(Global, 0) };
                let concurrentReadCountRef = unsafe Write[Global] as IO { Ref.fresh(Global, -1) };

                let writerTask = new Runnable {
                    def $run(_this: Runnable): Unit \ IO = {
                        let _ = DbError.runToResult(() -> Sqlite.runWith(db, () ->
                            Db.transaction(() -> {
                                let _ = Db.execute("INSERT INTO items (title) VALUES (?)", SqlValue.text("uncommitted") :: Nil);
                                // Inside the write tx, reads route to writer conn and see uncommitted row (count == 2)
                                let cnt = Db.queryOneMap("SELECT COUNT(*) AS c FROM items", Nil, Row.requireInt("c"))
                                    |> Option.getWithDefault(0);
                                unsafe Write[Global] as IO { Ref.put(cnt, inTxCountRef) };
                                txStarted.countDown();
                                // Wait for concurrent reader to finish BEFORE committing!
                                let _ = readerDone.await(5i64, TimeUnit.SECONDS);
                                ()
                            })
                        ));
                        ()
                    }
                };
                let writerThread = Thread.ofVirtual().start(writerTask);

                assertTrue(txStarted.await(5i64, TimeUnit.SECONDS));

                // Concurrent read on main thread runs through WAL reader pool WITHOUT blocking on writerThread's lock!
                // Because writer hasn't committed yet, WAL snapshot isolation returns count == 1!
                let readRes = DbError.runToResult(() -> Sqlite.runWith(db, () -> {
                    let cnt = Db.queryOneMap("SELECT COUNT(*) AS c FROM items", Nil, Row.requireInt("c"))
                        |> Option.getWithDefault(-1);
                    unsafe Write[Global] as IO { Ref.put(cnt, concurrentReadCountRef) }
                }));
                assertTrue(Result.isOk(readRes));
                readerDone.countDown();
                writerThread.join(5000i64);

                assertEq(expected = 2, unsafe Read[Global] as IO { Ref.get(inTxCountRef) });
                assertEq(expected = 1, unsafe Read[Global] as IO { Ref.get(concurrentReadCountRef) });

                // After commit, WAL reader pool observes both committed rows!
                let afterRes = DbError.runToResult(() -> Sqlite.runWith(db, () ->
                    Db.queryOneMap("SELECT COUNT(*) AS c FROM items", Nil, Row.requireInt("c"))
                        |> Option.getWithDefault(0)
                ));
                assertEq(expected = Ok(2), afterRes);

                Sqlite.close(db);
                cleanupSqliteFiles(dbPath)
        }
    }

    // =========================================================================
    // 4. PostgreSQL Config Parsing & Driver Error Handling
    // =========================================================================

    @Test
    def testPostgresConfigDatabaseUrlParsingAndDriverLoading(): Unit \ {Assert, IO} = {
        match Postgres.fromDatabaseUrl("postgres://alice:s3cr%3At@db.example.com:5433/weft_prod?sslmode=require") {
            case Err(e) => Assert.fail("Expected valid DATABASE_URL, got: ${e}")
            case Ok(cfg) =>
                assertEq(expected = "jdbc:postgresql://db.example.com:5433/weft_prod?sslmode=require", Postgres.jdbcUrl(cfg));
                assertEq(expected = "alice", Postgres.username(cfg));
                assertEq(expected = "s3cr:t", Postgres.password(cfg));
                assertEq(expected = Some("require"), Postgres.sslMode(cfg))
        };

        match Postgres.fromDatabaseUrl("postgresql://localhost/myapp") {
            case Err(e) => Assert.fail("Expected valid postgresql:// URL, got: ${e}")
            case Ok(cfg) =>
                assertEq(expected = "jdbc:postgresql://localhost:5432/myapp", Postgres.jdbcUrl(cfg));
                assertEq(expected = "", Postgres.username(cfg));
                assertEq(expected = None, Postgres.sslMode(cfg))
        };

        assertTrue(Result.isErr(Postgres.fromDatabaseUrl("mysql://localhost/app")));
        assertTrue(Result.isErr(Postgres.fromDatabaseUrl("postgres://localhost/")));

        let customCfg = Postgres.local("weft_dev", "postgres", "secret")
            |> Postgres.withMaxConnections(20)
            |> Postgres.withMinIdle(4)
            |> Postgres.withApplicationName("weft-api")
            |> Postgres.withSslMode("prefer");
        assertEq(expected = 20, ConnectionPool.maxConnections(Postgres.poolConfig(customCfg)));
        assertEq(expected = 4, ConnectionPool.minIdle(Postgres.poolConfig(customCfg)));
        assertEq(expected = "weft-api", Postgres.applicationName(customCfg));

        // Verify org.postgresql.Driver loads and returns clean Err against closed local port
        let unreachableCfg = Postgres.config("127.0.0.1", 1, "weft_nope", "postgres", "postgres")
            |> Postgres.withMinIdle(1)
            |> Postgres.withConnectTimeoutSec(1);
        match Postgres.open(unreachableCfg) {
            case Err(msg) =>
                assertTrue(String.contains({substr = "Failed to connect to PostgreSQL"}, msg))
            case Ok(db) =>
                Postgres.close(db);
                Assert.fail("Expected connection failure on closed port 1")
        }
    }

    // =========================================================================
    // 5. Live PostgreSQL Test Harness (`DbTest.withTemplatePostgres`, Rollback, Core Stores)
    // =========================================================================

    @Test
    def testPostgresLiveTemplateMigrationsStrictSchemaAndCoreStores(): Unit \ {Assert, IO} =
        if (not DbTest.hasPostgresTestSupport()) ()
        else {
            let notesDef = Schema.createTable("notes")
                |> Schema.column(Schema.idCol("id"))
                |> Schema.column(Schema.textCol("slug") |> Schema.notNull |> Schema.unique)
                |> Schema.column(Schema.textCol("title") |> Schema.notNull)
                |> Schema.column(Schema.intCol("views") |> Schema.notNull |> Schema.defaultVal(0));

            let mig = Schema.toMigration(1, "create_notes", Dialect.Postgres, notesDef :: Nil, Nil);

            DbTest.withTemplatePostgres("weft-core-pg-test", 4, db -> {
                let initRes = run {
                    let _ = Migration.runAll(mig :: Nil);
                    SessionStore.initSchema();
                    JobStore.initSchema();
                    Cache.initSchema();
                    RateLimiter.initSchema();
                    ScheduleStore.initSchema();
                    let _ = Insert.table("notes")
                        |> Insert.set("slug", "seeded-note")
                        |> Insert.set("title", "Seeded")
                        |> Insert.set("views", 10)
                        |> Insert.execute;
                    ()
                } with Postgres.runWith(db)
                  with DbError.runToResult;
                match initRes {
                    case Ok(())        => ()
                    case Err((_, msg)) => Assert.fail("Template init failed: ${msg}")
                }
            }, db -> {
                let res = run {
                    // 1. Strict schema drift check on real PostgreSQL
                    DbTest.assertSchemaStrict(notesDef :: Nil);

                    // 2. Seeded row present + insertAndGetId + unique ConstraintViolation
                    assertEq(expected = 1i64, Query.table("notes") |> Query.count);
                    let newId = Insert.table("notes")
                        |> Insert.set("slug", "pg-note-2")
                        |> Insert.set("title", "Hello PG")
                        |> Insert.set("views", 3)
                        |> Insert.insertAndGetId;
                    assertTrue(newId >= 2i64);

                    let dupRes = DbError.runToResult(() ->
                        Insert.table("notes")
                            |> Insert.set("slug", "pg-note-2")
                            |> Insert.set("title", "Dup")
                            |> Insert.execute
                    );
                    match dupRes {
                        case Err((Kind.ConstraintViolation, _)) => ()
                        case other => Assert.fail("Expected ConstraintViolation on PG duplicate unique slug, got: ${other}")
                    };

                    // 3. Weft core DB stores on real PostgreSQL (including FOR UPDATE SKIP LOCKED JobStore!)
                    let job = Weft.TestEffects.runFixedClock(1735689600000i64, () ->
                        JobStore.runWithDb(() ->
                            JobQueue.runWithStore(() -> {
                                let j = JobQueue.dispatch("email.send", JObject(Map#{"to" => JString("ada@example.com")}));
                                let claimed = JobStore.claimNext("default", 1735689600000i64);
                                assertTrue(Option.nonEmpty(claimed));
                                let secondClaim = JobStore.claimNext("default", 1735689600000i64);
                                assertTrue(Option.isEmpty(secondClaim));
                                j
                            })
                        )
                    );
                    assertTrue(Job.id(job) >= 1i64);

                    Cache.runWithDb(() ->
                        Weft.TestEffects.runFixedClock(1735689600000i64, () -> {
                            Cache.put("k1", "v1", 60000i64);
                            assertEq(expected = Some("v1"), Cache.get("k1"))
                        })
                    );

                    let rlDec = RateLimiter.runWithDb(() ->
                        RateLimiter.hit("ip:1.2.3.4", 2, 60000i64, 1735689600000i64)
                    );
                    assertTrue(RateLimiter.isAllowed(rlDec));

                    ScheduleStore.runWithDb(() -> {
                        ScheduleStore.recordRun("cleanup", 1735689600000i64);
                        assertEq(expected = Some(1735689600000i64), ScheduleStore.getLastRun("cleanup"))
                    });

                    SessionStore.runWithDb(() -> {
                        let sData = Session.makeData("sess-pg-1", Map.empty(), Map.empty(), 1735689660000i64, 1735689600000i64, 1735689600000i64);
                        SessionStore.saveSession(sData);
                        assertTrue(Option.nonEmpty(SessionStore.loadSession("sess-pg-1", 1735689600000i64)))
                    })
                } with Postgres.runWith(db)
                  with DbError.runToResult;
                match res {
                    case Ok(())        => ()
                    case Err((_, msg)) => Assert.fail("Live PG test failed: ${msg}")
                }
            })
        }

    @Test
    def testPostgresLiveRollbackIsolationAndSavepoints(): Unit \ {Assert, IO} =
        if (not DbTest.hasPostgresTestSupport()) ()
        else {
            let itemsDef = Schema.createTable("rb_items")
                |> Schema.column(Schema.idCol("id"))
                |> Schema.column(Schema.textCol("name") |> Schema.notNull);
            let mig = Schema.toMigration(1, "create_rb_items", Dialect.Postgres, itemsDef :: Nil, Nil);

            let setup = db -> {
                let r = run {
                    let _ = Migration.runAll(mig :: Nil);
                    let _ = Insert.table("rb_items") |> Insert.set("name", "base") |> Insert.execute;
                    ()
                } with Postgres.runWith(db) with DbError.runToResult;
                match r {
                    case Ok(())        => ()
                    case Err((_, msg)) => Assert.fail("Rollback template setup failed: ${msg}")
                }
            };

            // Run 1: inserts inside nested Db.transaction savepoint (committed inner + rolled-back inner)
            DbTest.withPostgresRollback("weft-core-pg-rollback", setup, db -> {
                let r = run {
                    Db.transaction(() -> {
                        let _ = Insert.table("rb_items") |> Insert.set("name", "ephemeral-1") |> Insert.execute;
                        ()
                    });
                    let _ = Db.transactionResult(() -> {
                        let _ = Insert.table("rb_items") |> Insert.set("name", "rolled-back-inner") |> Insert.execute;
                        Err("abort inner savepoint")
                    });
                    assertEq(expected = 2i64, Query.table("rb_items") |> Query.count)
                } with Postgres.runInRollbackTx(db)
                  with DbError.runToResult;
                match r {
                    case Ok(())        => ()
                    case Err((_, msg)) => Assert.fail("Rollback run 1 failed: ${msg}")
                }
            });

            // Run 2 on the SAME shared DB: confirms Run 1's outer transaction rolled back completely!
            DbTest.withPostgresRollback("weft-core-pg-rollback", setup, db -> {
                let r = run {
                    assertEq(expected = 1i64, Query.table("rb_items") |> Query.count)
                } with Postgres.runInRollbackTx(db)
                  with DbError.runToResult;
                match r {
                    case Ok(())        => ()
                    case Err((_, msg)) => Assert.fail("Rollback run 2 failed: ${msg}")
                }
            })
        }

    @Test
    def testPostgresLiveRollbackSessionSequenceResetAndErrorIsolation(): Unit \ {Assert, IO} =
        if (not DbTest.hasPostgresTestSupport()) ()
        else {
            // RollbackSession: persists across multiple calls, recovers from standalone SQL errors (no 25P02!),
            // and resets PostgreSQL sequences back to exact post-setup IDs between runs!
            let uniqDef = Schema.createTable("rb_seq_items")
                |> Schema.column(Schema.idCol("id"))
                |> Schema.column(Schema.textCol("code") |> Schema.notNull |> Schema.unique);
            let uniqMig = Schema.toMigration(1, "create_rb_seq_items", Dialect.Postgres, uniqDef :: Nil, Nil);
            let seqSetup = db -> {
                let r = run {
                    let _ = Migration.runAll(uniqMig :: Nil);
                    ()
                } with Postgres.runWith(db) with DbError.runToResult;
                match r {
                    case Ok(())        => ()
                    case Err((_, msg)) => Assert.fail("Seq template setup failed: ${msg}")
                }
            };

            DbTest.withPostgresRollbackSession("weft-core-pg-rb-seq", seqSetup, (_db, sess) -> {
                let r1 = run {
                    Insert.table("rb_seq_items") |> Insert.set("code", "A") |> Insert.insertAndGetId
                } with Postgres.runOnRollbackSession(sess) with DbError.runToResult;
                assertEq(expected = Ok(1i64), r1);

                // Standalone duplicate insert fails with ConstraintViolation WITHOUT aborting outer tx!
                let rDup = run {
                    Insert.table("rb_seq_items") |> Insert.set("code", "A") |> Insert.execute
                } with Postgres.runOnRollbackSession(sess) with DbError.runToResult;
                match rDup {
                    case Err((Kind.ConstraintViolation, _)) => ()
                    case other => Assert.fail("Expected ConstraintViolation, got: ${other}")
                };

                // Subsequent query on the SAME session still sees row #1 (no 25P02 aborted transaction!)
                let r2 = run {
                    Query.table("rb_seq_items") |> Query.count
                } with Postgres.runOnRollbackSession(sess) with DbError.runToResult;
                assertEq(expected = Ok(1i64), r2)
            });

            // Next test gets BOTH empty table AND sequence reset back to 1i64!
            DbTest.withPostgresRollbackSession("weft-core-pg-rb-seq", seqSetup, (_db, sess) -> {
                let rNext = run {
                    assertEq(expected = 0i64, Query.table("rb_seq_items") |> Query.count);
                    Insert.table("rb_seq_items") |> Insert.set("code", "A") |> Insert.insertAndGetId
                } with Postgres.runOnRollbackSession(sess) with DbError.runToResult;
                assertEq(expected = Ok(1i64), rNext)
            })
        }

    @Test
    def testBehaviorRunnerMakeRealSingleBackend(): Unit \ {Assert, IO} = {
        let tmpDir = "${System.getProperty("java.io.tmpdir")}/weft-real-only-beh-${System.nanoTime()}";
        let runner = BehaviorRunner.makeReal(sc ->
            sc({ backend = BehaviorRunner.Backend.Real, nowMs = 1735689600000i64 }, _req -> Response.text("ok"))
        ) |> BehaviorRunner.withDir(tmpDir);
        runner |> BehaviorRunner.record("System", "Operator", "Real-only behavior runner records cleanly", (_ctx, app) -> {
            let res = app(Weft.Request.get("/ping"));
            assertEq(expected = 200, Response.statusCode(res))
        });
        let loaded = Behavior.loadAll(tmpDir);
        assertEq(expected = 1, List.length(loaded));
        match loaded {
            case rec :: Nil =>
                assertFalse(rec#pureRan);
                assertTrue(rec#realRan);
                assertTrue(rec#realPassed);
                assertTrue(Behavior.isPassing(rec))
            case _ => Assert.fail("Expected 1 recorded real-only behavior")
        };
        let d = new JFile(tmpDir);
        let files = d.listFiles();
        if (not Objects.isNull(files)) {
            unsafe Read[Global] as IO {
                Array.forEach(f -> { let _ = f.delete(); () }, files)
            }
        } else ();
        let _ = d.delete();
        ()
    }

}
