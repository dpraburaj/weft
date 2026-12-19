pub mod Weft.DbTest {
    use Time.Clock
    use Weft.Body
    use Weft.Db
    use Weft.Db.Sqlite
    use Weft.Db.Sqlite.{Db => SqliteDb}
    use Weft.DbError
    use Weft.Email
    use Weft.Headers
    use Weft.HttpClient
    use Weft.HttpClient.ClientRequest
    use Weft.JobError
    use Weft.JobStore
    use Weft.JobWorker
    use Weft.JobWorker.Registry
    use Weft.Mailer
    use Weft.Migration
    use Weft.Sql.Schema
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
}
