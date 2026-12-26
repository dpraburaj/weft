mod LiveEdge {
    use Features.Accounts
    use Features.Catalog
    use Features.Checkout
    use Shared.Domain.Product
    use Shared.Schema
    use Time.Clock
    use weft::Weft.Admin.Audit
    use weft::Weft.App
    use weft::Weft.BehaviorUi
    use weft::Weft.Crypto
    use weft::Weft.Db
    use weft::Weft.Db.Sqlite
    use weft::Weft.Db.Sqlite.{Db => SqliteDb}
    use weft::Weft.DbError
    use weft::Weft.Env
    use weft::Weft.Health
    use weft::Weft.Health.DrainState
    use weft::Weft.HttpClient
    use weft::Weft.HttpClient.JdkHttpClient
    use weft::Weft.HttpError
    use weft::Weft.JobError
    use weft::Weft.JobQueue
    use weft::Weft.JobStore
    use weft::Weft.JobWorker
    use weft::Weft.Mailer
    use weft::Weft.Method
    use weft::Weft.Metrics
    use weft::Weft.Migration
    use weft::Weft.Random
    use weft::Weft.RateLimiter
    use weft::Weft.Request
    use weft::Weft.ScheduleStore
    use weft::Weft.Scheduler
    use weft::Weft.Server
    use weft::Weft.ServerConfig
    use weft::Weft.SessionStore
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.TableCodec
    use weft::Weft.Tracing
    use weft::Weft.Validate
    use weft::Weft.ValidationError
    use weft::Weft.WorkerHandle

    // ANCHOR: production_config
    pub type alias BootConfig = {
        appEnv        = String,
        port          = Int32,
        dbPath        = String,
        sessionSecret = String,
        webhookSecret = String,
        webhookTarget = String
    }

    pub def loadConfig(): Result[String, BootConfig] \ Sys.Env = {
        let appEnv = Env.getOrDefault("APP_ENV", "development");
        let port = Env.getIntOrDefault("PORT", 8080);
        let dbPath = Env.getOrDefault("SQLITE_PATH", "data/weft_desk.db");
        let devSecret = "dev-only-weft-desk-session-secret-32b";
        let sessionSecret = Env.getOrDefault("SESSION_SECRET", devSecret);
        let webhookSecret = Env.getOrDefault("WEBHOOK_SECRET", "whsec_weft_desk_dev");
        let webhookTarget = Env.getOrDefault("OUTGOING_WEBHOOK_URL", "http://127.0.0.1:9999/hooks/orders");

        match Validate.toResult(() -> {
            Validate.check(port >= 1 and port <= 65535, "PORT", "must be between 1 and 65535");
            if (appEnv == "production") {
                Validate.check(sessionSecret != devSecret, "SESSION_SECRET", "must not use default dev secret in production");
                let _ = Validate.minLength("SESSION_SECRET", 24, sessionSecret);
                ()
            } else ()
        }) {
            case Err(errs) => Err(ValidationError.summary(errs))
            case Ok(()) =>
                Ok({
                    appEnv        = appEnv,
                    port          = port,
                    dbPath        = dbPath,
                    sessionSecret = sessionSecret,
                    webhookSecret = webhookSecret,
                    webhookTarget = webhookTarget
                })
        }
    }
    // ANCHOR_END: production_config

    pub def seedCatalogIfEmpty(): Unit \ {Db, DbError} = {
        let tc = Schema.productsTable();
        let existing = TableCodec.read(tc) |> TableCodec.fetchAll(tc);
        if (List.isEmpty(existing)) {
            let p1: Product = { id = 0i64, slug = "cnc-macropad", title = "CNC Rotary Macropad", priceCents = 8000i64, stock = 10, active = true };
            let p2: Product = { id = 0i64, slug = "usbc-dac-amp", title = "Studio USB-C DAC", priceCents = 5000i64, stock = 15, active = true };
            let _ = TableCodec.insertRow(tc, p1) |> Insert.insertAndGetId;
            let _ = TableCodec.insertRow(tc, p2) |> Insert.insertAndGetId;
            ()
        } else ()
    }

    // ANCHOR: wire_live_app
    pub def wireSqliteApp(
        db: SqliteDb,
        drainState: DrainState,
        sessionSecret: String,
        webhookSecret: String,
        pbkdf2Iterations: Int32
    ): App[IO] \ IO = {
        let metricsStore = Metrics.makeInMemory();
        let app = DeskApp.build(sessionSecret, pbkdf2Iterations);
        let readiness = Health.empty() |> Health.checkSqlite("sqlite", db);

        let coreIo: App[IO] = req ->
            if (Request.method(req) == Method.Get and Request.path(req) == "/readyz") {
                if (Health.isDraining(drainState))
                    Health.makeReport(false, true, Nil) |> Health.reportToResponse
                else
                    Clock.runWithIO(() -> Health.evaluate(readiness)) |> Health.reportToResponse
            } else {
                run { app(req) }
                    with Checkout.runWithDb
                    with Catalog.runWithDb
                    with Accounts.runWithDb
                    with Checkout.runSandboxGateway(webhookSecret)
                    with SessionStore.runWithDb
                    with JobQueue.runWithDb
                    with JobStore.runWithDb
                    with RateLimiter.runWithDb
                    with Metrics.runInMemory(metricsStore)
                    with Tracing.runLogging
                    with Sqlite.runWith(db)
                    with DbError.runToHttpErrorSafe
                    with HttpError.runAsHtml
                    with Random.runWithSecureRandom
                    with Clock.runWithIO
                    with Logger.runWithIO
            };

        BehaviorUi.serve(DeskApp.behaviorPortal(), coreIo)
    }
    // ANCHOR_END: wire_live_app

    pub def runWorkerStep(
        db: SqliteDb,
        httpClient: JdkHttpClient,
        webhookTarget: String,
        webhookSecret: String
    ): Bool \ IO = {
        let reg = JobWorker.emptyRegistry()
            |> Checkout.registerJobs(webhookTarget, webhookSecret)
            |> JobWorker.withMiddleware(h -> j -> HttpClient.withTracing(() -> h(j)));
        let workerCfg = JobWorker.defaultConfig();
        let res = run {
            Mailer.runLogging(() -> JobWorker.runNextTraced(workerCfg, reg))
        } with JobStore.runWithDb
          with Sqlite.runWith(db)
          with DbError.runToResult
          with HttpClient.runWithJdkClient(httpClient)
          with Tracing.runLogging
          with Random.runWithSecureRandom
          with Clock.runWithIO
          with Logger.runWithIO;
        Result.getWithDefault(false, res)
    }
}

def main(): Unit \ IO = {
    use Shared.Schema;
    use Time.Clock;
    use weft::Weft.Admin.Audit;
    use weft::Weft.Crypto;
    use weft::Weft.Db;
    use weft::Weft.Db.Sqlite;
    use weft::Weft.DbError;
    use weft::Weft.Env;
    use weft::Weft.Health;
    use weft::Weft.HttpClient;
    use weft::Weft.JobStore;
    use weft::Weft.JobWorker;
    use weft::Weft.Migration;
    use weft::Weft.RateLimiter;
    use weft::Weft.ScheduleStore;
    use weft::Weft.Scheduler;
    use weft::Weft.Server;
    use weft::Weft.ServerConfig;
    use weft::Weft.SessionStore;
    use weft::Weft.Sql.Schema.{verifyAllStrict => verifySchema};
    use weft::Weft.WorkerHandle;

    match Env.runWithSystem(LiveEdge.loadConfig) {
        case Err(cfgErr) =>
            println("Startup configuration invalid:\n${cfgErr}")
        case Ok(cfg) =>
            let sqliteCfg = Sqlite.fileConfig(cfg#dbPath)
                |> Sqlite.withReadPoolSize(4)
                |> Sqlite.withBusyTimeoutMs(5000);
            match Sqlite.open(sqliteCfg) {
                case Err(dbErr) => println("SQLite open failed: ${dbErr}")
                case Ok(db) =>
                    let initRes = run {
                        let _ = Migration.runAll(Schema.migrations(Db.dialect()));
                        SessionStore.initSchema();
                        RateLimiter.initSchema();
                        JobStore.initSchema();
                        ScheduleStore.initSchema();
                        Audit.initSchema();
                        LiveEdge.seedCatalogIfEmpty();
                        verifySchema(Schema.allTableDefs(), Nil)
                    } with Sqlite.runWith(db)
                      with DbError.runToResult;

                    match initRes {
                        case Err((_, msg))   => println("DB migration failed: ${msg}"); Sqlite.close(db)
                        case Ok(Err(drifts)) => println("Schema drift: ${String.intercalate(", ", drifts)}"); Sqlite.close(db)
                        case Ok(Ok(())) =>
                            let drainState = Health.makeDrainState();
                            let jdkHttp = HttpClient.makeJdk();
                            let workerCfg = JobWorker.defaultConfig();
                            let workerHandle = JobWorker.startBackground(workerCfg, () ->
                                LiveEdge.runWorkerStep(db, jdkHttp, cfg#webhookTarget, cfg#webhookSecret)
                            );
                            let sched = DeskApp.maintenanceScheduler();
                            let schedHandle = Scheduler.startBackground(60000i64, () -> {
                                let tickRes = run {
                                    Scheduler.tick(sched)
                                } with ScheduleStore.runWithDb
                                  with SessionStore.runWithDb
                                  with RateLimiter.runWithDb
                                  with JobStore.runWithDb
                                  with Sqlite.runWith(db)
                                  with DbError.runToResult
                                  with Clock.runWithIO
                                  with Logger.runWithIO;
                                Result.getWithDefault(Nil, tickRes)
                            });

                            let ioApp = LiveEdge.wireSqliteApp(
                                db, drainState, cfg#sessionSecret, cfg#webhookSecret, Crypto.defaultPasswordIterations()
                            );
                            let srvCfg = ServerConfig.local(cfg#port)
                                |> ServerConfig.withShutdownGraceSeconds(5);

                            println("Weft Desk (${cfg#appEnv}) running on http://127.0.0.1:${cfg#port}");
                            println("  Behaviors: http://127.0.0.1:${cfg#port}/_behaviors");
                            println("  Swagger:   http://127.0.0.1:${cfg#port}/_docs/swagger");

                            let hooks =
                                (() -> Health.markDraining(drainState)) ::
                                (() -> WorkerHandle.stop(schedHandle)) ::
                                (() -> WorkerHandle.stop(workerHandle)) ::
                                (() -> HttpClient.closeJdk(jdkHttp)) ::
                                (() -> Sqlite.close(db)) ::
                                Nil;
                            let _ = Server.serveWithShutdown(srvCfg, hooks, ioApp);
                            ()
                    }
            }
    }
}
