pub mod Support.DbHarness {
    use Assert.assertTrue
    use Features.Admin.AdminSecurityStore
    use Features.Auth.UserStore
    use Features.Cart.CartStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.CollectionStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.ModifierStore
    use Features.Catalog.ProductExtrasStore
    use Features.Catalog.ReviewStore
    use Features.Catalog.ShippingTaxStore
    use Features.Catalog.StoreSettingsStore
    use Features.Checkout.AnalyticsStore
    use Features.Checkout.DraftOrderStore
    use Features.Checkout.OrderStore
    use Features.Checkout.ReturnStore
    use Features.Checkout.SalesDocStore
    use Features.Checkout.WebhookStore
    use Features.Payments.Drivers.SandboxDriver
    use Features.Payments.PaymentGateway
    use Features.Pricing.PricingRuleStore
    use Features.StoreViews.StoreViewStore
    use Shared.Schema
    use Specs.ShopSpec
    use Support.Fixtures
    use Time.Clock
    use weft::Weft.App
    use weft::Weft.Body
    use weft::Weft.Cache
    use weft::Weft.ClientRequest
    use weft::Weft.ClientResponse
    use weft::Weft.Db
    use weft::Weft.Db.Sqlite
    use weft::Weft.Db.SqliteConfig
    use weft::Weft.Db.SqliteDb
    use weft::Weft.DbError
    use weft::Weft.Email
    use weft::Weft.Health
    use weft::Weft.Health.DrainState
    use weft::Weft.Headers
    use weft::Weft.HttpClient
    use weft::Weft.HttpError
    use weft::Weft.JobQueue
    use weft::Weft.JobStore
    use weft::Weft.JobWorker
    use weft::Weft.Layer
    use weft::Weft.Mailer
    use weft::Weft.Metrics
    use weft::Weft.Method
    use weft::Weft.PubSub
    use weft::Weft.Random
    use weft::Weft.RateLimiter
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Row
    use weft::Weft.SessionStore
    use weft::Weft.SpecUi
    use weft::Weft.SqlValue
    use weft::Weft.StaticStore
    use weft::Weft.Status
    use weft::Weft.Storage
    use weft::Weft.StorageError
    use weft::Weft.TestSession
    use weft::Weft.Tracing
    use weft::Weft.WorkerConfig

    import java.io.{File => JFile}
    import java.lang.System

    pub def withTestEnv(f: (SqliteDb, App[IO]) -> Unit \ {IO, Assert}): Unit \ {IO, Assert} =
        withTestEnvDrain((db, _drain, app) -> f(db, app))

    pub def withTestEnvDrain(f: (SqliteDb, DrainState, App[IO]) -> Unit \ {IO, Assert}): Unit \ {IO, Assert} =
        match Sqlite.withInMemory(db -> {
            let initRes = run {
                Schema.initAndSeed(1000)
            } with Sqlite.runWith(db)
              with DbError.runToResult
              with Random.runWithSecureRandom;
            match initRes {
                case Err((k, msg)) => Assert.fail("Init failed (${k}): ${msg}")
                case Ok(()) =>
                    let drainState = Health.makeDrainState();
                    let app = ShopApp.buildWithBaseUrl(Fixtures.testSecret(), 1000, Fixtures.testBaseUrl());
                    let wired = wireTestApp(db, drainState, Fixtures.defaultStaticAssets(), app);
                    f(db, drainState, wired)
            }
        }) {
            case Ok(())   => ()
            case Err(msg) => Assert.fail("Failed to open in-memory SQLite: ${msg}")
        }

    pub def withPooledWalTestEnv(f: (SqliteDb, DrainState, App[IO]) -> Unit \ {IO, Assert}): Unit \ {IO, Assert} = {
        let tmpDir = System.getProperty("java.io.tmpdir");
        let dbFile = new JFile(tmpDir, "weft-ecommerce-wal-${System.nanoTime()}.db");
        let dbPath = dbFile.getAbsolutePath();
        let cfg = SqliteConfig.file(dbPath) |> SqliteConfig.withReadPoolSize(4);
        match Sqlite.open(cfg) {
            case Err(msg) =>
                cleanupSqliteFiles(dbPath);
                assertTrue(false);
                println("Failed to open pooled WAL SQLite: ${msg}")
            case Ok(db) =>
                let initRes = run {
                    Schema.initAndSeed(1000)
                } with Sqlite.runWith(db)
                  with DbError.runToResult
                  with Random.runWithSecureRandom;
                match initRes {
                    case Err((k, msg)) =>
                        Sqlite.close(db);
                        cleanupSqliteFiles(dbPath);
                        Assert.fail("Pooled WAL init failed (${k}): ${msg}")
                    case Ok(()) =>
                        let drainState = Health.makeDrainState();
                        let app = ShopApp.buildWithBaseUrl(Fixtures.testSecret(), 1000, Fixtures.testBaseUrl());
                        let wired = wireTestApp(db, drainState, Fixtures.defaultStaticAssets(), app);
                        f(db, drainState, wired);
                        Sqlite.close(db);
                        cleanupSqliteFiles(dbPath)
                }
        }
    }

    pub def wireTestApp(
        db: SqliteDb,
        drainState: DrainState,
        staticAssets: Map[String, Vector[Int8]],
        app: App[ShopApp.ShopEffects]
    ): App[IO] \ IO = {
        let storageStore = Storage.makeInMemory();
        let metricsStore = Metrics.makeInMemory();
        let pubsubBroker = PubSub.makeInMemory();
        let catalogWired: App[{CartStore, UserStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, AdminSecurityStore, ModifierStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub}] =
            app
                |> Layer.provide(CatalogStore.runWithDb)
                |> Layer.provide(InventoryStore.runWithDb)
                |> Layer.provide(CollectionStore.runWithDb)
                |> Layer.provide(ReviewStore.runWithDb)
                |> Layer.provide(ShippingTaxStore.runWithDb)
                |> Layer.provide(StoreSettingsStore.runWithDb);

        let magentoWired: App[{CartStore, UserStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub}] =
            catalogWired
                |> Layer.provide(PricingRuleStore.runWithDb)
                |> Layer.provide(StoreViewStore.runWithDb)
                |> Layer.provide(ProductExtrasStore.runWithDb)
                |> Layer.provide(SalesDocStore.runWithDb)
                |> Layer.provide(AdminSecurityStore.runWithDb)
                |> Layer.provide(ModifierStore.runWithDb);

        let commerceWired: App[{SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub, JobQueue, PaymentGateway}] =
            magentoWired
                |> Layer.provide(CartStore.runWithDb)
                |> Layer.provide(UserStore.runWithDb)
                |> Layer.provide(OrderStore.runWithDb)
                |> Layer.provide(ReturnStore.runWithDb)
                |> Layer.provide(DraftOrderStore.runWithDb)
                |> Layer.provide(AnalyticsStore.runWithDb)
                |> Layer.provide(WebhookStore.runWithDb);

        let infraWired: App[{Db, DbError, HttpError, Random, Clock, Logger, IO}] =
            commerceWired
                |> Layer.provide(SandboxDriver.runGateway(Fixtures.testPaymentWebhookSecret()))
                |> Layer.provide(SessionStore.runWithDb)
                |> Layer.provide(JobQueue.runWithDb)
                |> Layer.provide(Cache.runWithDb)
                |> Layer.provide(RateLimiter.runWithDb)
                |> Layer.provide(Storage.runInMemory(storageStore))
                |> Layer.provide(StorageError.runToHttpError)
                |> Layer.provide(PubSub.runInMemory(pubsubBroker))
                |> Layer.provide(Metrics.runInMemory(metricsStore))
                |> Layer.provide(Tracing.runNoop)
                |> Layer.provide(StaticStore.runPure(staticAssets));

        let wiredShopApp: App[IO] =
            infraWired
                |> Layer.provide(Sqlite.runWith(db))
                |> Layer.provide(DbError.runToHttpErrorSafe)
                |> Layer.provide(HttpError.runAsHtml)
                |> Layer.provide(Random.runWithSecureRandom)
                |> Layer.provide(Clock.runWithIO)
                |> Layer.provide(Logger.runWithIO);

        let readinessChecks = Health.empty() |> Health.checkSqlite("sqlite-wal", db);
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
        SpecUi.serveDevAt("/_specs", "build", ShopSpec.portalUi(), baseApp)
    }

    pub def drainJobs(db: SqliteDb): List[Email] \ IO = {
        let (emails, _) = drainJobsWithHttp(db);
        emails
    }

    pub def drainJobsWithHttp(db: SqliteDb): (List[Email], List[ClientRequest]) \ IO = {
        let reg = ShopApp.jobRegistry(Fixtures.testBaseUrl());
        let cfg = WorkerConfig.default();
        let mockResp = ClientResponse.make(200, Headers.empty(), Body.text("{\"ok\":true}"));
        let step1 = () -> {
            let ((_, sentEmails), sentReqs) =
                HttpClient.runRecording(_ -> Ok(mockResp), () ->
                    Mailer.runRecording(() -> JobWorker.drain(cfg, reg))
                );
            (sentEmails, sentReqs)
        };
        let res = run {
            step1()
        } with WebhookStore.runWithDb
          with JobStore.runWithDb
          with Sqlite.runWith(db)
          with DbError.runToResult
          with Clock.runWithIO
          with Logger.runWithIO;
        match res {
            case Ok(pair) => pair
            case Err(_)   => (Nil, Nil)
        }
    }

    pub def loginAs(email: String, password: String, app: App[IO], browser: TestSession[r]): Response \ {IO, r} = {
        let _ = TestSession.get("/login", app, browser);
        TestSession.postFormWithCsrf("/login", ("email", email) :: ("password", password) :: Nil, app, browser)
    }

    // --- SQLite Inspection Helpers ---

    pub def productStock(db: SqliteDb, productId: Int64): Int32 \ IO =
        queryInt(db, "SELECT stock FROM products WHERE id = ?", SqlValue.int64(productId) :: Nil, -1)

    pub def variantStock(db: SqliteDb, variantId: Int64): Int32 \ IO =
        queryInt(db, "SELECT stock FROM product_variants WHERE id = ?", SqlValue.int64(variantId) :: Nil, -1)

    pub def giftCardBalance(db: SqliteDb, code: String): Int64 \ IO =
        queryInt64(db, "SELECT balance_cents FROM gift_cards WHERE code = ?", SqlValue.text(code) :: Nil, -1i64)

    pub def forceProductStock(db: SqliteDb, productId: Int64, newStock: Int32): Unit \ IO = {
        let _ = run {
            let _ = Db.execute("UPDATE products SET stock = ? WHERE id = ?", SqlValue.int(newStock) :: SqlValue.int64(productId) :: Nil);
            let _ = Db.execute("UPDATE product_variants SET stock = ? WHERE product_id = ?", SqlValue.int(newStock) :: SqlValue.int64(productId) :: Nil);
            ()
        } with Sqlite.runWith(db) with DbError.runToResult;
        ()
    }

    pub def orderCount(db: SqliteDb): Int64 \ IO =
        queryInt64(db, "SELECT COUNT(*) AS cnt FROM orders", Nil, -1i64)

    pub def latestOrderId(db: SqliteDb): Int64 \ IO =
        queryInt64(db, "SELECT COALESCE(MAX(id), 0) AS mid FROM orders", Nil, 0i64)

    pub def latestOrderNumber(db: SqliteDb): String \ IO =
        queryStr(db, "SELECT COALESCE((SELECT order_number FROM orders ORDER BY id DESC LIMIT 1), '') AS val", Nil, "")

    pub def latestOrderFinancialStatus(db: SqliteDb): String \ IO =
        queryStr(db, "SELECT COALESCE((SELECT financial_status FROM orders ORDER BY id DESC LIMIT 1), '') AS val", Nil, "")

    pub def paymentTxCount(db: SqliteDb): Int64 \ IO =
        queryInt64(db, "SELECT COUNT(*) AS cnt FROM payment_transactions", Nil, -1i64)

    pub def negativeStockCount(db: SqliteDb): Int64 \ IO =
        queryInt64(db, "SELECT COUNT(*) AS cnt FROM product_variants WHERE stock < 0", Nil, -1i64)

    pub def invalidOrderIntegrityCount(db: SqliteDb): Int64 \ IO =
        queryInt64(db, "SELECT COUNT(*) AS cnt FROM orders o WHERE o.subtotal_cents <= 0 OR (SELECT COUNT(*) FROM order_items oi WHERE oi.order_id = o.id) = 0", Nil, -1i64)

    pub def invalidGiftCardBoundsCount(db: SqliteDb): Int64 \ IO =
        queryInt64(db, "SELECT COUNT(*) AS cnt FROM gift_cards WHERE balance_cents < 0 OR balance_cents > initial_cents", Nil, -1i64)

    def queryInt(db: SqliteDb, sql: String, params: List[SqlValue], fallback: Int32): Int32 \ IO = {
        let res = run {
            Db.queryOne(sql, params) |> Option.map(r -> {
                let Row.Row(m) = r;
                match Map.valuesOf(m) {
                    case SqlValue.SqlInt(n) :: _   => n
                    case SqlValue.SqlInt64(n) :: _ => Int64.clampToInt32(min = -2147483648, max = 2147483647, n)
                    case _ => fallback
                }
            }) |> Option.getWithDefault(fallback)
        } with Sqlite.runWith(db) with DbError.runToResult;
        Result.getWithDefault(fallback, res)
    }

    def queryInt64(db: SqliteDb, sql: String, params: List[SqlValue], fallback: Int64): Int64 \ IO = {
        let res = run {
            Db.queryOne(sql, params) |> Option.map(r -> {
                let Row.Row(m) = r;
                match Map.valuesOf(m) {
                    case SqlValue.SqlInt64(n) :: _ => n
                    case SqlValue.SqlInt(n) :: _   => Int32.toInt64(n)
                    case _ => fallback
                }
            }) |> Option.getWithDefault(fallback)
        } with Sqlite.runWith(db) with DbError.runToResult;
        Result.getWithDefault(fallback, res)
    }

    def queryStr(db: SqliteDb, sql: String, params: List[SqlValue], fallback: String): String \ IO = {
        let res = run {
            Db.queryOne(sql, params) |> Option.map(r -> {
                let Row.Row(m) = r;
                match Map.valuesOf(m) {
                    case SqlValue.SqlText(s) :: _ => s
                    case _ => fallback
                }
            }) |> Option.getWithDefault(fallback)
        } with Sqlite.runWith(db) with DbError.runToResult;
        Result.getWithDefault(fallback, res)
    }

    def cleanupSqliteFiles(dbPath: String): Unit \ IO = {
        let _ = (new JFile(dbPath)).delete();
        let _ = (new JFile("${dbPath}-wal")).delete();
        let _ = (new JFile("${dbPath}-shm")).delete();
        ()
    }

}
