pub mod Weft.DbTest {
    use Time.Clock
    use Weft.Body
    use Weft.Db
    use Weft.Db.Jdbc.RollbackSession
    use Weft.Db.Postgres
    use Weft.Db.Postgres.{Db => PostgresDb}
    use Weft.Db.Sqlite
    use Weft.Db.Sqlite.{Db => SqliteDb}
    use Weft.DbError
    use Weft.Email
    use Weft.Headers
    use Weft.HttpClient
    use Weft.HttpClient.ClientRequest
    use Weft.Internal.PgTestServer
    use Weft.JobError
    use Weft.JobStore
    use Weft.JobWorker
    use Weft.JobWorker.Registry
    use Weft.Mailer
    use Weft.Migration
    use Weft.Sql.Schema
    use Weft.Sql.Schema.IndexDef
    use Weft.Sql.Schema.TableDef

    import java.io.{File => JFile}
    import java.lang.System
    import java.lang.Throwable

    ///
    /// Opens a real pooled SQLite WAL database in `java.io.tmpdir`, runs `f(db)`,
    /// and guarantees closing the pool and cleaning up `.db`, `.db-wal`, and `.db-shm` files
    /// even when `f(db)` fails an `Assert` or throws a JVM `Throwable`.
    ///
    pub def withTempWalDb(
        prefix: String,
        readPoolSize: Int32,
        f: SqliteDb -> a \ {IO, Assert}
    ): a \ {IO, Assert} = {
        let tmpDir = System.getProperty("java.io.tmpdir");
        let dbFile = new JFile(tmpDir, "${prefix}-${System.nanoTime()}.db");
        let dbPath = dbFile.getAbsolutePath();
        let cfg = Sqlite.fileConfig(dbPath) |> Sqlite.withReadPoolSize(Int32.max(1, readPoolSize));
        match Sqlite.open(cfg) {
            case Err(msg) =>
                cleanupSqliteFiles(dbPath);
                Assert.fail("Failed to open pooled WAL SQLite DB at '${dbPath}': ${msg}");
                unreachable!()
            case Ok(db) =>
                let outcome: Result[Throwable, Result[RichString, a]] = try {
                    Ok(run {
                        Ok(f(db))
                    } with handler Assert {
                        def assert(cond, msg, k) =
                            if (cond) {
                                Assert.assert(true, msg);
                                k()
                            } else {
                                Err(msg)
                            }
                    })
                } catch {
                    case ex: Throwable => Err(ex)
                };
                Sqlite.close(db);
                cleanupSqliteFiles(dbPath);
                match outcome {
                    case Err(ex)         => throw ex
                    case Ok(Ok(res))     => res
                    case Ok(Err(msg))    =>
                        Assert.assert(false, msg);
                        unreachable!()
                }
        }
    }

    ///
    /// Opens an in-memory SQLite DB, runs `migrations`, and passes the ready `SqliteDb` to `f`,
    /// failing `Assert` cleanly if open or migration fails (eliminating test-harness boilerplate).
    ///
    pub def withMigratedSqlite(
        migrations: List[Migration],
        f: SqliteDb -> a \ {IO, Assert}
    ): a \ {IO, Assert} =
        match Sqlite.withInMemory(db -> {
            let migRes = run {
                let _ = Migration.runAll(migrations);
                ()
            } with Sqlite.runWith(db)
              with DbError.runToResult;
            match migRes {
                case Err((_, msg)) =>
                    Assert.fail("Migration failed in test DB: ${msg}");
                    unreachable!()
                case Ok(()) =>
                    f(db)
            }
        }) {
            case Ok(v)    => v
            case Err(msg) =>
                Assert.fail("Failed to open in-memory SQLite DB: ${msg}");
                unreachable!()
        }

    ///
    /// Asserts every `TableDef` matches the active live database (`Db.dialect()`).
    ///
    pub def assertSchema(tables: List[TableDef]): Unit \ {Db, DbError, Assert} =
        match Schema.verifyAll(tables) {
            case Ok(())    => ()
            case Err(errs) =>
                let bulletList = errs |> List.map(e -> "  - ${e}") |> String.intercalate("\n");
                Assert.fail("Schema drift detected (${List.length(errs)} mismatch(es)):\n${bulletList}")
        }

    ///
    /// Strict two-way live schema assertion (automatically ignores `sqlite_*` and `_weft_*` internal tables).
    ///
    pub def assertSchemaStrict(tables: List[TableDef]): Unit \ {Db, DbError, Assert} =
        assertSchemaStrictIgnoring(tables, Nil)

    ///
    /// Strict two-way live schema assertion with an additional list of ignored table names.
    ///
    pub def assertSchemaStrictIgnoring(tables: List[TableDef], ignoreTables: List[String]): Unit \ {Db, DbError, Assert} =
        match Schema.verifyAllStrict(tables, ignoreTables) {
            case Ok(())    => ()
            case Err(errs) =>
                let bulletList = errs |> List.map(e -> "  - ${e}") |> String.intercalate("\n");
                Assert.fail("Strict schema drift detected (${List.length(errs)} mismatch(es)):\n${bulletList}")
        }

    ///
    /// Asserts that `Schema.diff(tables, indexes, ignoreTables)` produces zero pending changes
    /// against the live database, failing with both the diff report and the synthesized Flix
    /// migration snippet when drift exists.
    ///
    pub def assertNoSchemaDiff(
        tables: List[TableDef],
        indexes: List[IndexDef],
        ignoreTables: List[String]
    ): Unit \ {Db, DbError, Assert} = {
        let d = Schema.diff(tables, indexes, ignoreTables);
        if (Schema.diffIsEmpty(d))
            ()
        else {
            let report = Schema.formatDiffReport(d);
            let snippet = Schema.renderDiffMigrationFlix(0, "sync_schema", d);
            Assert.fail("${report}\n\nSuggested migration:\n${snippet}")
        }
    }

    ///
    /// Convenience wrapper over `assertNoSchemaDiff` accepting `(TableDef, List[IndexDef])`
    /// pairs from `TableCodec.toTableSpec`.
    ///
    pub def assertNoSpecDiff(
        specs: List[(TableDef, List[IndexDef])],
        ignoreTables: List[String]
    ): Unit \ {Db, DbError, Assert} = {
        let tables = List.map(fst, specs);
        let indexes = List.flatMap(snd, specs);
        assertNoSchemaDiff(tables, indexes, ignoreTables)
    }

    ///
    /// Deletes a SQLite database file and its `-wal` / `-shm` sidecar files if present.
    ///
    pub def cleanupSqliteFiles(dbPath: String): Unit \ IO = {
        let _ = (new JFile(dbPath)).delete();
        let _ = (new JFile("${dbPath}-wal")).delete();
        let _ = (new JFile("${dbPath}-shm")).delete();
        ()
    }

    ///
    /// Drains all queued jobs in `db` using `Mailer.runRecording` and `HttpClient.runRecording`
    /// (with a synthetic `200 OK` HTTP mock response), returning `(sentEmails, sentHttpRequests)`.
    ///
    pub def drainJobsRecording(
        db: SqliteDb,
        reg: Registry[{Mailer, HttpClient, Clock, JobError}]
    ): (List[Email], List[ClientRequest]) \ IO = {
        let cfg = JobWorker.defaultConfig();
        let mockResp = HttpClient.makeResponse(200, Headers.empty(), Body.text("{\"ok\":true}"));
        let res = run {
            let ((_, emails), reqs) =
                HttpClient.runRecording(_ -> Ok(mockResp), () ->
                    Mailer.runRecording(() -> JobWorker.drain(cfg, reg))
                );
            (emails, reqs)
        } with JobStore.runWithDb
          with Sqlite.runWith(db)
          with DbError.runToResult
          with Clock.runWithIO
          with Logger.runWithIO;
        match res {
            case Ok(pair) => pair
            case Err(_)   => (Nil, Nil)
        }
    }

    ///
    /// Like `drainJobsRecording`, allowing applications whose `JobWorker.Registry` requires custom domain
    /// effects (e.g., `WebhookStore`) to discharge them via `dischargeExtra` inside the SQLite context.
    ///
    pub def drainJobsRecordingWith(
        db: SqliteDb,
        reg: Registry[ef + {Mailer, HttpClient, Clock, JobError}],
        dischargeExtra: (Unit -> (List[Email], List[ClientRequest]) \ ef + {JobStore, Db, DbError, Clock, Logger}) -> (List[Email], List[ClientRequest]) \ {JobStore, Db, DbError, Clock, Logger}
    ): (List[Email], List[ClientRequest]) \ IO = {
        let cfg = JobWorker.defaultConfig();
        let mockResp = HttpClient.makeResponse(200, Headers.empty(), Body.text("{\"ok\":true}"));
        let res = run {
            dischargeExtra(() -> {
                let ((_, emails), reqs) =
                    HttpClient.runRecording(_ -> Ok(mockResp), () ->
                        Mailer.runRecording(() -> JobWorker.drain(cfg, reg))
                    );
                (emails, reqs)
            })
        } with JobStore.runWithDb
          with Sqlite.runWith(db)
          with DbError.runToResult
          with Clock.runWithIO
          with Logger.runWithIO;
        match res {
            case Ok(pair) => pair
            case Err(_)   => (Nil, Nil)
        }
    }

    ///
    /// Returns `true` when real PostgreSQL testing is available on this machine (either
    /// `TEST_DATABASE_URL` is configured or local `initdb`/`pg_ctl`/`postgres` binaries exist).
    ///
    pub def hasPostgresTestSupport(): Bool \ IO =
        PgTestServer.hasPostgresSupport()

    ///
    /// Runs `f(db)` against an isolated real PostgreSQL database (backed by `TEST_DATABASE_URL`
    /// if set, or an auto-started shared local PostgreSQL process tuned with `fsync=off`),
    /// cloned from a cached empty template DB and dropped automatically on exit.
    ///
    pub def withTestPostgres(
        f: PostgresDb -> a \ ef
    ): a \ ef + {IO, Assert} =
        PgTestServer.withClonedTemplateDb("_weft_empty", 4, _ -> (), f)

    ///
    /// Runs `migrations` once into a cached PostgreSQL template database identified by
    /// `templateKey`, then clones a fresh isolated database for each call to `f(db)`.
    ///
    pub def withMigratedPostgres(
        templateKey: String,
        migrations: List[Migration],
        f: PostgresDb -> a \ ef
    ): a \ ef + {IO, Assert} =
        withTemplatePostgres(templateKey, 4, db -> {
            let migRes = run {
                let _ = Migration.runAll(migrations);
                ()
            } with Postgres.runWith(db)
              with DbError.runToResult;
            match migRes {
                case Err((_, msg)) => Assert.fail("PostgreSQL migration failed in template '${templateKey}': ${msg}")
                case Ok(())        => ()
            }
        }, f)

    ///
    /// Runs `setup(templateDb)` **once** per JVM process for `templateKey` (e.g., migrations +
    /// seed data), then gives every test invocation its own isolated pooled PostgreSQL database
    /// cloned via `CREATE DATABASE ... TEMPLATE ...` (~15ms) and automatically dropped on exit.
    ///
    /// Supports full concurrency, multi-connection pooling, `FOR UPDATE SKIP LOCKED`,
    /// `JobWorker`, `Scheduler`, and parallel `flix test` execution with zero lock contention.
    ///
    pub def withTemplatePostgres(
        templateKey: String,
        poolSize: Int32,
        setup: PostgresDb -> Unit \ ef1,
        f: PostgresDb -> a \ ef2
    ): a \ ef1 + ef2 + {IO, Assert} =
        PgTestServer.withClonedTemplateDb(templateKey, poolSize, setup, f)

    ///
    /// Runs `f(db)` against a shared pooled PostgreSQL database initialized once per JVM from
    /// `templateKey`, designed to pair with `Postgres.runInRollbackTx(db, ...)` for sub-2ms
    /// single-connection outer-transaction rollback tests.
    ///
    pub def withPostgresRollback(
        templateKey: String,
        setup: PostgresDb -> Unit \ ef1,
        f: PostgresDb -> a \ ef2
    ): a \ ef1 + ef2 + {IO, Assert} =
        PgTestServer.withSharedRollbackDb(templateKey, 16, setup, f)

    ///
    /// Ultra-fast (<2ms overhead) PostgreSQL test runner for multi-request E2E suites:
    /// initializes a shared warm PostgreSQL database **once** per JVM for `templateKey`,
    /// pins a single outer transaction (`RollbackSession`) across every HTTP request in `f`,
    /// converts nested `Db.transaction` calls into `SAVEPOINT`s, and automatically rolls back
    /// all writes + resets any modified PostgreSQL sequences to their exact post-setup state on exit!
    ///
    pub def withPostgresRollbackSession(
        templateKey: String,
        setup: PostgresDb -> Unit \ ef1,
        f: (PostgresDb, RollbackSession) -> a \ ef2
    ): a \ ef1 + ef2 + {IO, Assert} =
        PgTestServer.withRollbackSession(templateKey, 16, setup, f)

    ///
    /// Drains all queued jobs in a PostgreSQL `db` using `Mailer.runRecording` and
    /// `HttpClient.runRecording` (with a synthetic `200 OK` HTTP mock response),
    /// returning `(sentEmails, sentHttpRequests)`.
    ///
    pub def drainJobsRecordingPostgres(
        db: PostgresDb,
        reg: Registry[{Mailer, HttpClient, Clock, JobError}]
    ): (List[Email], List[ClientRequest]) \ IO = {
        let cfg = JobWorker.defaultConfig();
        let mockResp = HttpClient.makeResponse(200, Headers.empty(), Body.text("{\"ok\":true}"));
        let res = run {
            let ((_, emails), reqs) =
                HttpClient.runRecording(_ -> Ok(mockResp), () ->
                    Mailer.runRecording(() -> JobWorker.drain(cfg, reg))
                );
            (emails, reqs)
        } with JobStore.runWithDb
          with Postgres.runWith(db)
          with DbError.runToResult
          with Clock.runWithIO
          with Logger.runWithIO;
        match res {
            case Ok(pair) => pair
            case Err(_)   => (Nil, Nil)
        }
    }

    ///
    /// Like `drainJobsRecordingPostgres`, allowing applications whose `JobWorker.Registry`
    /// requires custom domain effects (e.g., `WebhookStore`) to discharge them inside the
    /// PostgreSQL context.
    ///
    pub def drainJobsRecordingPostgresWith(
        db: PostgresDb,
        reg: Registry[ef + {Mailer, HttpClient, Clock, JobError}],
        dischargeExtra: (Unit -> (List[Email], List[ClientRequest]) \ ef + {JobStore, Db, DbError, Clock, Logger}) -> (List[Email], List[ClientRequest]) \ {JobStore, Db, DbError, Clock, Logger}
    ): (List[Email], List[ClientRequest]) \ IO = {
        let cfg = JobWorker.defaultConfig();
        let mockResp = HttpClient.makeResponse(200, Headers.empty(), Body.text("{\"ok\":true}"));
        let res = run {
            dischargeExtra(() -> {
                let ((_, emails), reqs) =
                    HttpClient.runRecording(_ -> Ok(mockResp), () ->
                        Mailer.runRecording(() -> JobWorker.drain(cfg, reg))
                    );
                (emails, reqs)
            })
        } with JobStore.runWithDb
          with Postgres.runWith(db)
          with DbError.runToResult
          with Clock.runWithIO
          with Logger.runWithIO;
        match res {
            case Ok(pair) => pair
            case Err(_)   => (Nil, Nil)
        }
    }
}
