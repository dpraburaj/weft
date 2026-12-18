pub mod Weft.DbTest {
    use Time.Clock
    use Weft.Body
    use Weft.ClientRequest
    use Weft.ClientResponse
    use Weft.Db
    use Weft.Db.Sqlite
    use Weft.Db.SqliteConfig
    use Weft.Db.SqliteDb
    use Weft.DbError
    use Weft.Email
    use Weft.Headers
    use Weft.HttpClient
    use Weft.JobError
    use Weft.JobRegistry
    use Weft.JobStore
    use Weft.JobWorker
    use Weft.Mailer
    use Weft.WorkerConfig

    import java.io.{File => JFile}
    import java.lang.System

    ///
    /// Opens a real pooled SQLite WAL database in `java.io.tmpdir`, runs `f(db)`,
    /// and guarantees closing the pool and cleaning up `.db`, `.db-wal`, and `.db-shm` files.
    ///
    pub def withTempWalDb(
        prefix: String,
        readPoolSize: Int32,
        f: SqliteDb -> a \ {IO, Assert}
    ): a \ {IO, Assert} = {
        let tmpDir = System.getProperty("java.io.tmpdir");
        let dbFile = new JFile(tmpDir, "${prefix}-${System.nanoTime()}.db");
        let dbPath = dbFile.getAbsolutePath();
        let cfg = SqliteConfig.file(dbPath) |> SqliteConfig.withReadPoolSize(Int32.max(1, readPoolSize));
        match Sqlite.open(cfg) {
            case Err(msg) =>
                cleanupSqliteFiles(dbPath);
                Assert.fail("Failed to open pooled WAL SQLite DB at '${dbPath}': ${msg}");
                unreachable!()
            case Ok(db) =>
                let result = f(db);
                Sqlite.close(db);
                cleanupSqliteFiles(dbPath);
                result
        }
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
        reg: JobRegistry[{Mailer, HttpClient, Clock, JobError}]
    ): (List[Email], List[ClientRequest]) \ IO = {
        let cfg = WorkerConfig.default();
        let mockResp = ClientResponse.make(200, Headers.empty(), Body.text("{\"ok\":true}"));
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
    /// Like `drainJobsRecording`, allowing applications whose `JobRegistry` requires custom domain
    /// effects (e.g., `WebhookStore`) to discharge them via `dischargeExtra` inside the SQLite context.
    ///
    pub def drainJobsRecordingWith(
        db: SqliteDb,
        reg: JobRegistry[ef + {Mailer, HttpClient, Clock, JobError}],
        dischargeExtra: (Unit -> (List[Email], List[ClientRequest]) \ ef + {JobStore, Db, DbError, Clock, Logger}) -> (List[Email], List[ClientRequest]) \ {JobStore, Db, DbError, Clock, Logger}
    ): (List[Email], List[ClientRequest]) \ IO = {
        let cfg = WorkerConfig.default();
        let mockResp = ClientResponse.make(200, Headers.empty(), Body.text("{\"ok\":true}"));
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
