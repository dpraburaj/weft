pub mod Support.DbHarness {
    use Features.Checkout.WebhookStore
    use Features.Payments.Drivers.SandboxDriver
    use Features.Payments.PaymentGateway
    use Shared.Schema
    use Support.Fixtures
    use Time.Clock
    use weft::Weft.App
    use weft::Weft.BehaviorUi
    use weft::Weft.Cache
    use weft::Weft.Db
    use weft::Weft.Db.Jdbc.RollbackSession
    use weft::Weft.Db.Postgres
    use weft::Weft.Db.Postgres.{Db => PostgresDb}
    use weft::Weft.DbError
    use weft::Weft.DbTest
    use weft::Weft.Email
    use weft::Weft.Health
    use weft::Weft.Health.DrainState
    use weft::Weft.HttpClient.ClientRequest
    use weft::Weft.HttpError
    use weft::Weft.JobQueue
    use weft::Weft.Layer
    use weft::Weft.Metrics
    use weft::Weft.Method
    use weft::Weft.PubSub
    use weft::Weft.Random
    use weft::Weft.RateLimiter
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Row
    use weft::Weft.SessionStore
    use weft::Weft.SqlValue
    use weft::Weft.StaticStore
    use weft::Weft.Storage
    use weft::Weft.StorageError
    use weft::Weft.TestSession
    use weft::Weft.Tracing

    def setupSeededTemplate(db: PostgresDb): Unit \ {IO, Assert} = {
        let initRes = run {
            Schema.initAndSeed(1000)
        } with Postgres.runWith(db)
          with DbError.runToResult
          with Random.runWithSecureRandom;
        match initRes {
            case Err((k, msg)) => Assert.fail("PostgreSQL seeded template init failed (${k}): ${msg}")
            case Ok(())        => ()
        }
    }

    def setupFreshTemplate(db: PostgresDb): Unit \ {IO, Assert} = {
        let initRes = run {
            Schema.initSchemaOnly()
        } with Postgres.runWith(db)
          with DbError.runToResult;
        match initRes {
            case Err((k, msg)) => Assert.fail("PostgreSQL fresh template init failed (${k}): ${msg}")
            case Ok(())        => ()
        }
    }

    pub def withTestEnv(f: (PostgresDb, App[IO]) -> Unit \ {IO, Assert}): Unit \ {IO, Assert} =
        withTestEnvDrain((db, _drain, app) -> f(db, app))

    pub def withTestEnvDrain(f: (PostgresDb, DrainState, App[IO]) -> Unit \ {IO, Assert}): Unit \ {IO, Assert} =
        DbTest.withPostgresRollbackSession("ecommerce-seeded", setupSeededTemplate, (db, session) -> {
            let drainState = Health.makeDrainState();
            let app = ShopApp.buildWithBaseUrl(Fixtures.testSecret(), 1000, Fixtures.testBaseUrl());
            let wired = wireRollbackTestApp(db, session, drainState, Fixtures.defaultStaticAssets(), app);
            f(db, drainState, wired)
        })

    pub def withPooledTestEnvDrain(f: (PostgresDb, DrainState, App[IO]) -> Unit \ {IO, Assert}): Unit \ {IO, Assert} =
        DbTest.withTemplatePostgres("ecommerce-seeded", 4, setupSeededTemplate, db -> {
            let drainState = Health.makeDrainState();
            let app = ShopApp.buildWithBaseUrl(Fixtures.testSecret(), 1000, Fixtures.testBaseUrl());
            let wired = wireTestApp(db, drainState, Fixtures.defaultStaticAssets(), app);
            f(db, drainState, wired)
        })

    pub def withFreshTestEnv(f: (PostgresDb, App[IO]) -> Unit \ {IO, Assert}): Unit \ {IO, Assert} =
        DbTest.withPostgresRollbackSession("ecommerce-fresh", setupFreshTemplate, (db, session) -> {
            let drainState = Health.makeDrainState();
            let app = ShopApp.buildWithBaseUrl(Fixtures.testSecret(), 1000, Fixtures.testBaseUrl());
            let wired = wireRollbackTestApp(db, session, drainState, Fixtures.defaultStaticAssets(), app);
            f(db, wired)
        })

    def wireRollbackPostgresAndIo(
        session: RollbackSession,
        app: App[{Db, DbError, HttpError, Random, Clock, Logger, IO}]
    ): App[IO] =
        app
            |> Layer.provide(Postgres.runOnRollbackSession(session))
            |> Layer.provide(DbError.runToHttpErrorSafe)
            |> Layer.provide(HttpError.runAsHtml)
            |> Layer.provide(Random.runWithSecureRandom)
            |> Layer.provide(Clock.runWithIO)
            |> Layer.provide(Logger.runWithIO)

    pub def wireRollbackTestApp(
        db: PostgresDb,
        session: RollbackSession,
        drainState: DrainState,
        staticAssets: Map[String, Vector[Int8]],
        app: App[ShopApp.ShopEffects]
    ): App[IO] \ IO = {
        let storageStore = Storage.makeInMemory();
        let metricsStore = Metrics.makeInMemory();
        let pubsubBroker = PubSub.makeInMemory();
        let commerceWired: App[{SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub, JobQueue, PaymentGateway}] =
            app
                |> LiveServer.wireExtendedCommerceDomain
                |> LiveServer.wireCatalogDomain
                |> LiveServer.wireCommerceDomain
                |> LiveServer.wireCartAndUser
                |> LiveServer.wireOrderStoreOnly
                |> LiveServer.wirePostOrderStores;

        let infraStep1: App[{Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, HttpError, PubSub, IO}] =
            commerceWired
                |> Layer.provide(SandboxDriver.runGateway(Fixtures.testPaymentWebhookSecret()))
                |> Layer.provide(SessionStore.runWithDb)
                |> Layer.provide(JobQueue.runWithDb)
                |> Layer.provide(Cache.runWithDb)
                |> Layer.provide(RateLimiter.runWithDb)
                |> Layer.provide(Storage.runInMemory(storageStore))
                |> Layer.provide(StorageError.runToHttpError);

        let infraWired: App[{Db, DbError, HttpError, Random, Clock, Logger, IO}] =
            infraStep1
                |> Layer.provide(PubSub.runInMemory(pubsubBroker))
                |> Layer.provide(Metrics.runInMemory(metricsStore))
                |> Layer.provide(Tracing.runNoop)
                |> Layer.provide(StaticStore.runPureWith(staticAssets));

        let wiredShopApp: App[IO] =
            infraWired |> wireRollbackPostgresAndIo(session);

        let readinessChecks = Health.empty() |> Health.checkPostgres("postgres", db);
        let baseApp: App[IO] = req -> {
            let m = Request.method(req);
            let p = Request.path(req);
            if (m == Method.Get and p == "/health")
                LiveServer.healthResponse(db)
            else if (m == Method.Get and p == "/readyz")
                LiveServer.readyzResponse(drainState, readinessChecks)
            else
                wiredShopApp(req)
        };
        BehaviorUi.serve(LiveServer.behaviorPortalUi(), baseApp)
    }

    pub def wireTestApp(
        db: PostgresDb,
        drainState: DrainState,
        staticAssets: Map[String, Vector[Int8]],
        app: App[ShopApp.ShopEffects]
    ): App[IO] \ IO = {
        let storageStore = Storage.makeInMemory();
        let metricsStore = Metrics.makeInMemory();
        let pubsubBroker = PubSub.makeInMemory();
        let commerceWired: App[{SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub, JobQueue, PaymentGateway}] =
            app
                |> LiveServer.wireExtendedCommerceDomain
                |> LiveServer.wireCatalogDomain
                |> LiveServer.wireCommerceDomain
                |> LiveServer.wireCartAndUser
                |> LiveServer.wireOrderStoreOnly
                |> LiveServer.wirePostOrderStores;

        let infraStep1: App[{Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, HttpError, PubSub, IO}] =
            commerceWired
                |> Layer.provide(SandboxDriver.runGateway(Fixtures.testPaymentWebhookSecret()))
                |> Layer.provide(SessionStore.runWithDb)
                |> Layer.provide(JobQueue.runWithDb)
                |> Layer.provide(Cache.runWithDb)
                |> Layer.provide(RateLimiter.runWithDb)
                |> Layer.provide(Storage.runInMemory(storageStore))
                |> Layer.provide(StorageError.runToHttpError);

        let infraWired: App[{Db, DbError, HttpError, Random, Clock, Logger, IO}] =
            infraStep1
                |> Layer.provide(PubSub.runInMemory(pubsubBroker))
                |> Layer.provide(Metrics.runInMemory(metricsStore))
                |> Layer.provide(Tracing.runNoop)
                |> Layer.provide(StaticStore.runPureWith(staticAssets));

        let wiredShopApp: App[IO] =
            infraWired |> LiveServer.wirePostgresAndIo(db);

        let readinessChecks = Health.empty() |> Health.checkPostgres("postgres", db);
        let baseApp: App[IO] = req -> {
            let m = Request.method(req);
            let p = Request.path(req);
            if (m == Method.Get and p == "/health")
                LiveServer.healthResponse(db)
            else if (m == Method.Get and p == "/readyz")
                LiveServer.readyzResponse(drainState, readinessChecks)
            else
                wiredShopApp(req)
        };
        BehaviorUi.serve(LiveServer.behaviorPortalUi(), baseApp)
    }

    pub def drainJobs(db: PostgresDb): List[Email] \ IO = {
        let (emails, _) = drainJobsWithHttp(db);
        emails
    }

    pub def drainJobsWithHttp(db: PostgresDb): (List[Email], List[ClientRequest]) \ IO =
        DbTest.drainJobsRecordingPostgresWith(
            db,
            ShopApp.jobRegistry(Fixtures.testBaseUrl()),
            f -> WebhookStore.runWithDb(f)
        )

    pub def loginAs(email: String, password: String, app: App[IO], browser: TestSession[r]): Response \ {IO, Read[r], Write[r]} =
        TestSession.submitLoginForm("/login", ("email", email) :: ("password", password) :: Nil, app, browser)

    // --- PostgreSQL Inspection Helpers ---

    pub def productStock(db: PostgresDb, productId: Int64): Int32 \ IO =
        queryInt(db, "SELECT stock FROM products WHERE id = ?", SqlValue.int64(productId) :: Nil, -1)

    pub def variantStock(db: PostgresDb, variantId: Int64): Int32 \ IO =
        queryInt(db, "SELECT stock FROM product_variants WHERE id = ?", SqlValue.int64(variantId) :: Nil, -1)

    pub def giftCardBalance(db: PostgresDb, code: String): Int64 \ IO =
        queryInt64(db, "SELECT balance_cents FROM gift_cards WHERE code = ?", SqlValue.text(code) :: Nil, -1i64)

    pub def forceProductStock(db: PostgresDb, productId: Int64, newStock: Int32): Unit \ IO = {
        let _ = run {
            let _ = Db.execute("UPDATE products SET stock = ? WHERE id = ?", SqlValue.int(newStock) :: SqlValue.int64(productId) :: Nil);
            let _ = Db.execute("UPDATE product_variants SET stock = ? WHERE product_id = ?", SqlValue.int(newStock) :: SqlValue.int64(productId) :: Nil);
            ()
        } with Postgres.runWith(db) with DbError.runToResult;
        ()
    }

    pub def orderCount(db: PostgresDb): Int64 \ IO =
        queryInt64(db, "SELECT COUNT(*) AS cnt FROM orders", Nil, -1i64)

    pub def latestOrderId(db: PostgresDb): Int64 \ IO =
        queryInt64(db, "SELECT COALESCE(MAX(id), 0) AS mid FROM orders", Nil, 0i64)

    pub def latestOrderNumber(db: PostgresDb): String \ IO =
        queryStr(db, "SELECT COALESCE((SELECT order_number FROM orders ORDER BY id DESC LIMIT 1), '') AS val", Nil, "")

    pub def latestOrderFinancialStatus(db: PostgresDb): String \ IO =
        queryStr(db, "SELECT COALESCE((SELECT financial_status FROM orders ORDER BY id DESC LIMIT 1), '') AS val", Nil, "")

    pub def paymentTxCount(db: PostgresDb): Int64 \ IO =
        queryInt64(db, "SELECT COUNT(*) AS cnt FROM payment_transactions", Nil, -1i64)

    pub def negativeStockCount(db: PostgresDb): Int64 \ IO =
        queryInt64(db, "SELECT COUNT(*) AS cnt FROM product_variants WHERE stock < 0", Nil, -1i64)

    pub def invalidOrderIntegrityCount(db: PostgresDb): Int64 \ IO =
        queryInt64(db, "SELECT COUNT(*) AS cnt FROM orders o WHERE o.subtotal_cents <= 0 OR (SELECT COUNT(*) FROM order_items oi WHERE oi.order_id = o.id) = 0", Nil, -1i64)

    pub def invalidGiftCardBoundsCount(db: PostgresDb): Int64 \ IO =
        queryInt64(db, "SELECT COUNT(*) AS cnt FROM gift_cards WHERE balance_cents < 0 OR balance_cents > initial_cents", Nil, -1i64)

    def queryInt(db: PostgresDb, sql: String, params: List[SqlValue], fallback: Int32): Int32 \ IO = {
        let res = run {
            Db.queryOne(sql, params) |> Option.map(r -> {
                let Row.Row(_, vals) = r;
                match vals {
                    case SqlValue.SqlInt(n) :: _   => n
                    case SqlValue.SqlInt64(n) :: _ => Int64.clampToInt32(min = -2147483648, max = 2147483647, n)
                    case _ => fallback
                }
            }) |> Option.getWithDefault(fallback)
        } with Postgres.runWith(db) with DbError.runToResult;
        Result.getWithDefault(fallback, res)
    }

    def queryInt64(db: PostgresDb, sql: String, params: List[SqlValue], fallback: Int64): Int64 \ IO = {
        let res = run {
            Db.queryOne(sql, params) |> Option.map(r -> {
                let Row.Row(_, vals) = r;
                match vals {
                    case SqlValue.SqlInt64(n) :: _ => n
                    case SqlValue.SqlInt(n) :: _   => Int32.toInt64(n)
                    case _ => fallback
                }
            }) |> Option.getWithDefault(fallback)
        } with Postgres.runWith(db) with DbError.runToResult;
        Result.getWithDefault(fallback, res)
    }

    def queryStr(db: PostgresDb, sql: String, params: List[SqlValue], fallback: String): String \ IO = {
        let res = run {
            Db.queryOne(sql, params) |> Option.map(r -> {
                let Row.Row(_, vals) = r;
                match vals {
                    case SqlValue.SqlText(s) :: _ => s
                    case _ => fallback
                }
            }) |> Option.getWithDefault(fallback)
        } with Postgres.runWith(db) with DbError.runToResult;
        Result.getWithDefault(fallback, res)
    }

}
