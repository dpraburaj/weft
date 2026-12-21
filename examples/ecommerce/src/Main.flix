mod LiveServer {
    use Features.Admin.AdminSecurityStore
    use Features.Api.AdminApiFeature
    use Features.Auth.StoreCreditAndSegmentStore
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
    use Features.Catalog.TransferAndMetaStore
    use Features.Checkout.AnalyticsStore
    use Features.Checkout.DraftOrderStore
    use Features.Checkout.OrderStore
    use Features.Checkout.PostPurchaseStore
    use Features.Checkout.ReturnStore
    use Features.Checkout.SalesDocStore
    use Features.Checkout.WebhookStore
    use Features.Payments.Drivers.GenericHttpDriver
    use Features.Payments.Drivers.RazorpayDriver
    use Features.Payments.Drivers.SandboxDriver
    use Features.Payments.Drivers.StripeDriver
    use Features.Payments.PaymentGateway
    use Features.Pricing.PricingRuleStore
    use Features.Pricing.SubscriptionStore
    use Features.StoreViews.ContentAndAccessStore
    use Features.StoreViews.StoreViewStore
    use Shared.Config
    use Shared.Config.{MailerProvider, PaymentProvider, StorageBackend, StoreConfig}
    use Time.Clock
    use weft::Weft.App
    use weft::Weft.BehaviorUi
    use weft::Weft.Cache
    use weft::Weft.Db
    use weft::Weft.Db.ConnectionPool
    use weft::Weft.Db.Postgres
    use weft::Weft.Db.Postgres.{Db => PostgresDb}
    use weft::Weft.DbError
    use weft::Weft.Health
    use weft::Weft.Health.DrainState
    use weft::Weft.HttpClient
    use weft::Weft.HttpClient.JdkHttpClient
    use weft::Weft.HttpError
    use weft::Weft.JobError
    use weft::Weft.JobQueue
    use weft::Weft.JobStore
    use weft::Weft.JobWorker
    use weft::Weft.JobWorker.{Config => WorkerConfig, Registry => JobRegistry}
    use weft::Weft.Json
    use weft::Weft.Layer
    use weft::Weft.Mailer
    use weft::Weft.Metrics
    use weft::Weft.Metrics.{Memory => InMemoryMetrics}
    use weft::Weft.Method
    use weft::Weft.PubSub
    use weft::Weft.PubSub.{Memory => InMemoryPubSub}
    use weft::Weft.Random
    use weft::Weft.RateLimiter
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.S3Storage
    use weft::Weft.ScheduleStore
    use weft::Weft.Scheduler
    use weft::Weft.SessionStore
    use weft::Weft.StaticStore
    use weft::Weft.Status
    use weft::Weft.Storage
    use weft::Weft.StorageError
    use weft::Weft.Tracing

    ///
    /// Composition boundary binding all domain stores, pluggable `PaymentGateway` drivers
    /// (Stripe / Razorpay / Generic HTTP / Manual / Sandbox), `Storage` (LocalDir / S3-R2-MinIO),
    /// pooled PostgreSQL, PubSub, Metrics, Tracing & Living Behavior Portal (`/_behaviors`).
    ///
    def runConfiguredPayment(
        cfg: StoreConfig,
        jdkHttpClient: JdkHttpClient,
        f: Unit -> a \ ef
    ): a \ (ef - PaymentGateway) + IO =
        match cfg#paymentProvider {
            case PaymentProvider.Stripe(apiKey, whSec) =>
                HttpClient.runWithJdkClient(jdkHttpClient, () -> StripeDriver.runGateway(apiKey, whSec, f))
            case PaymentProvider.Razorpay(keyId, keySec, whSec) =>
                HttpClient.runWithJdkClient(jdkHttpClient, () -> RazorpayDriver.runGateway(keyId, keySec, whSec, f))
            case PaymentProvider.GenericHttp(slug, baseUrl, apiKey, whSec) =>
                HttpClient.runWithJdkClient(jdkHttpClient, () -> GenericHttpDriver.runGateway(slug, baseUrl, apiKey, whSec, f))
            case PaymentProvider.Manual(whSec) =>
                PaymentGateway.runManual(whSec, f)
            case PaymentProvider.Sandbox(whSec) =>
                SandboxDriver.runGateway(whSec, f)
        }

    def runConfiguredStorage(
        cfg: StoreConfig,
        jdkHttpClient: JdkHttpClient,
        f: Unit -> a \ ef
    ): a \ (ef - Storage) + {Clock, IO} =
        match cfg#storageBackend {
            case StorageBackend.LocalDir(dir) => Storage.runWithDir(dir, f)
            case StorageBackend.S3(s3Cfg) =>
                HttpClient.runWithJdkClient(jdkHttpClient, () -> S3Storage.runWithS3(s3Cfg, f))
        }

    pub def wireExtendedCommerceDomain(
        app: App[ShopApp.ShopEffects]
    ): App[{CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, CartStore, UserStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, AdminSecurityStore, ModifierStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError}] =
        app
            |> Layer.provide(StoreCreditAndSegmentStore.runWithDb)
            |> Layer.provide(PostPurchaseStore.runWithDb)
            |> Layer.provide(TransferAndMetaStore.runWithDb)
            |> Layer.provide(SubscriptionStore.runWithDb)
            |> Layer.provide(ContentAndAccessStore.runWithDb)

    pub def wireCatalogDomain(
        app: App[{CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, CartStore, UserStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, AdminSecurityStore, ModifierStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError}]
    ): App[{CartStore, UserStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, AdminSecurityStore, ModifierStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub}] =
        app
            |> Layer.provide(CatalogStore.runWithDb)
            |> Layer.provide(InventoryStore.runWithDb)
            |> Layer.provide(CollectionStore.runWithDb)
            |> Layer.provide(ReviewStore.runWithDb)
            |> Layer.provide(ShippingTaxStore.runWithDb)
            |> Layer.provide(StoreSettingsStore.runWithDb)

    pub def wireCommerceDomain(
        app: App[{CartStore, UserStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, AdminSecurityStore, ModifierStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub}]
    ): App[{CartStore, UserStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub}] =
        app
            |> Layer.provide(PricingRuleStore.runWithDb)
            |> Layer.provide(StoreViewStore.runWithDb)
            |> Layer.provide(ProductExtrasStore.runWithDb)
            |> Layer.provide(SalesDocStore.runWithDb)
            |> Layer.provide(AdminSecurityStore.runWithDb)
            |> Layer.provide(ModifierStore.runWithDb)

    pub def wireCartAndUser(
        app: App[{CartStore, UserStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub}]
    ): App[{OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub, JobQueue}] =
        app
            |> Layer.provide(CartStore.runWithDb)
            |> Layer.provide(UserStore.runWithDb)

    pub def wireOrderStoreOnly(
        app: App[{OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub, JobQueue}]
    ): App[{ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub, JobQueue, PaymentGateway}] =
        app |> Layer.provide(OrderStore.runWithDb)

    pub def wirePostOrderStores(
        app: App[{ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub, JobQueue, PaymentGateway}]
    ): App[{SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub, JobQueue, PaymentGateway}] =
        app
            |> Layer.provide(ReturnStore.runWithDb)
            |> Layer.provide(DraftOrderStore.runWithDb)
            |> Layer.provide(AnalyticsStore.runWithDb)
            |> Layer.provide(WebhookStore.runWithDb)

    def wireLiveInfra(
        cfg: StoreConfig,
        jdkHttpClient: JdkHttpClient,
        metricsStore: InMemoryMetrics,
        pubsubBroker: InMemoryPubSub,
        app: App[{SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub, JobQueue, PaymentGateway}]
    ): App[{Db, DbError, HttpError, Random, Clock, Logger, IO}] = {
        let withPay: App[{SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, Storage, StorageError, PubSub, JobQueue, IO}] =
            app |> Layer.provide(runConfiguredPayment(cfg, jdkHttpClient));
        let withStor: App[{SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, StorageError, PubSub, JobQueue, IO}] =
            withPay |> Layer.provide(runConfiguredStorage(cfg, jdkHttpClient));
        let withDbInfra: App[{Metrics, Tracing, Random, Clock, StaticStore, Logger, Db, DbError, HttpError, PubSub, IO}] =
            withStor
                |> Layer.provide(SessionStore.runWithDb)
                |> Layer.provide(JobQueue.runWithDb)
                |> Layer.provide(Cache.runWithDb)
                |> Layer.provide(RateLimiter.runWithDb)
                |> Layer.provide(StorageError.runToHttpError);
        withDbInfra
            |> Layer.provide(PubSub.runInMemory(pubsubBroker))
            |> Layer.provide(Metrics.runInMemory(metricsStore))
            |> Layer.provide(Tracing.runLogging)
            |> Layer.provide(StaticStore.runWithDir(cfg#publicDir))
    }

    pub def wirePostgresAndIo(
        db: PostgresDb,
        app: App[{Db, DbError, HttpError, Random, Clock, Logger, IO}]
    ): App[IO] =
        app
            |> Layer.provide(Postgres.runWith(db))
            |> Layer.provide(DbError.runToHttpErrorSafe)
            |> Layer.provide(HttpError.runAsHtml)
            |> Layer.provide(Random.runWithSecureRandom)
            |> Layer.provide(Clock.runWithIO)
            |> Layer.provide(Logger.runWithIO)

    def humanizeStorefrontStep(method: String, pathOnly: String): Option[String] = {
        let m = String.toUpperCase(method);
        if (pathOnly == "/" and m == "GET") Some("Open storefront home page")
        else if (pathOnly == "/login" and m == "GET") Some("Open customer sign-in page")
        else if (pathOnly == "/login" and m == "POST") Some("Sign in to account")
        else if (pathOnly == "/register" and m == "GET") Some("Open customer registration page")
        else if (pathOnly == "/register" and m == "POST") Some("Create customer account")
        else if (pathOnly == "/logout" and m == "POST") Some("Sign out of storefront")
        else if (pathOnly == "/setup" and m == "GET") Some("Open first-run setup wizard")
        else if (pathOnly == "/setup" and m == "POST") Some("Complete store setup wizard")
        else if (String.startsWith({prefix = "/products"}, pathOnly))
            Some(if (m == "GET") "Browse product page (${pathOnly})" else "Submit product action (${pathOnly})")
        else if (pathOnly == "/cart" and m == "GET") Some("View shopping cart")
        else if (String.startsWith({prefix = "/cart"}, pathOnly))
            Some(if (m == "GET") "Open cart (${pathOnly})" else "Update shopping cart (${pathOnly})")
        else if (String.startsWith({prefix = "/checkout"}, pathOnly))
            Some(if (m == "GET") "Open checkout page" else "Place order at checkout")
        else if (String.startsWith({prefix = "/orders"}, pathOnly))
            Some(if (m == "GET") "View order (${pathOnly})" else "Update order (${pathOnly})")
        else if (String.startsWith({prefix = "/wishlist"}, pathOnly))
            Some(if (m == "GET") "View wishlist" else "Update wishlist (${pathOnly})")
        else if (pathOnly == "/admin" and m == "GET") Some("Open merchant admin dashboard")
        else if (String.startsWith({prefix = "/admin"}, pathOnly))
            Some(if (m == "GET") "Open admin page (${pathOnly})" else "Submit admin change (${pathOnly})")
        else if (pathOnly == "/api/auth/token" and m == "POST") Some("Mint Admin API JWT token")
        else if (pathOnly == "/api/graphql" and m == "POST") Some("Run storefront GraphQL query")
        else if (String.startsWith({prefix = "/api"}, pathOnly))
            Some("Call ${m} ${pathOnly}")
        else
            None
    }

    pub def behaviorPortalUi(): BehaviorUi =
        BehaviorUi.make("Weft Electronics", "1.0.0")
            |> BehaviorUi.withSubtitle("Every behavior below is derived directly from live E2E tests against PostgreSQL.")
            |> BehaviorUi.withRouter(AdminApiFeature.routes("docs-schema-only"))
            |> BehaviorUi.withStepHumanizer(humanizeStorefrontStep)
            |> BehaviorUi.withNavLink("Storefront", "/")
            |> BehaviorUi.withNavLink("Admin", "/admin")

    pub def wire(
        cfg: StoreConfig,
        db: PostgresDb,
        jdkHttpClient: JdkHttpClient,
        metricsStore: InMemoryMetrics,
        pubsubBroker: InMemoryPubSub,
        drainState: DrainState,
        app: App[ShopApp.ShopEffects]
    ): App[IO] = {
        let wiredShopApp: App[IO] =
            app
                |> wireExtendedCommerceDomain
                |> wireCatalogDomain
                |> wireCommerceDomain
                |> wireCartAndUser
                |> wireOrderStoreOnly
                |> wirePostOrderStores
                |> wireLiveInfra(cfg, jdkHttpClient, metricsStore, pubsubBroker)
                |> wirePostgresAndIo(db);

        let readinessChecks = Health.empty() |> Health.checkPostgres("postgres", db);

        let baseIoApp: App[IO] = req -> {
            let m = Request.method(req);
            let p = Request.path(req);
            if (m == Method.Get and p == "/health")
                healthResponse(db)
            else if (m == Method.Get and p == "/readyz")
                readyzResponse(drainState, readinessChecks)
            else
                wiredShopApp(req)
        };
        BehaviorUi.serve(behaviorPortalUi(), baseIoApp)
    }

    pub def runWorkerStep(
        cfg: StoreConfig,
        db: PostgresDb,
        jdkHttpClient: JdkHttpClient,
        workerCfg: WorkerConfig,
        jobReg: JobRegistry[{Mailer, HttpClient, WebhookStore, Clock, JobError}]
    ): Bool \ IO = {
        let step1 = () ->
            match cfg#mailerProvider {
                case MailerProvider.Resend(apiKey) => Mailer.runWithResend(apiKey, () -> JobWorker.runNext(workerCfg, jobReg))
                case MailerProvider.Logging        => Mailer.runLogging(() -> JobWorker.runNext(workerCfg, jobReg))
            };
        let stepRes = run {
            step1()
        } with WebhookStore.runWithDb
          with JobStore.runWithDb
          with Postgres.runWith(db)
          with DbError.runToResult
          with HttpClient.runWithJdkClient(jdkHttpClient)
          with Clock.runWithIO
          with Logger.runWithIO;
        match stepRes {
            case Ok(didWork) => didWork
            case Err(_)      => false
        }
    }

    pub def runSchedulerTick(
        db: PostgresDb,
        sched: Scheduler[{SessionStore, Cache, RateLimiter, JobStore, Clock}]
    ): List[String] \ IO = {
        let tickRes = run {
            Scheduler.tick(sched)
        } with ScheduleStore.runWithDb
          with SessionStore.runWithDb
          with Cache.runWithDb
          with RateLimiter.runWithDb
          with JobStore.runWithDb
          with Postgres.runWith(db)
          with DbError.runToResult
          with Clock.runWithIO
          with Logger.runWithIO;
        match tickRes {
            case Ok(ran) => ran
            case Err(_)  => Nil
        }
    }

    pub def readyzResponse(drainState: DrainState, checks: Health[IO]): Response \ IO =
        if (Health.isDraining(drainState)) {
            Health.makeReport(false, true, Nil) |> Health.reportToResponse
        } else {
            let report = Clock.runWithIO(() -> Health.evaluate(checks));
            Health.reportToResponse(report)
        }

    pub def healthResponse(db: PostgresDb): Response \ IO = {
        let pingRes = Postgres.ping(db);
        let poolJson = ConnectionPool.statsToJson(Postgres.stats(db));
        match pingRes {
            case Ok(()) =>
                Json.toResponse(Json.obj(
                    ("status", Json.str("ok")) ::
                    ("database", Json.str("postgres")) ::
                    ("pool", poolJson) ::
                    Nil
                ))
            case Err(msg) =>
                Json.toResponseWithStatus(
                    Status.serviceUnavailable(),
                    Json.obj(
                        ("status", Json.str("unhealthy")) ::
                        ("error", Json.str(msg)) ::
                        ("pool", poolJson) ::
                        Nil
                    )
                )
        }
    }

    pub def openDatabase(cfg: StoreConfig): Result[String, PostgresDb] \ IO = {
        let tryUrl = rawUrl -> match Postgres.fromDatabaseUrl(rawUrl) {
            case Err(urlErr) => Err("Invalid DATABASE_URL: ${urlErr}")
            case Ok(pgBaseCfg) =>
                let pgCfg = pgBaseCfg
                    |> Postgres.withMaxConnections(cfg#dbMaxConnections)
                    |> Postgres.withApplicationName("weft-commerce");
                Postgres.open(pgCfg)
        };
        let tryEnsureLocalDb = (adminUrl, targetUrl) ->
            match Postgres.fromDatabaseUrl(adminUrl) {
                case Err(_) => tryUrl(targetUrl)
                case Ok(adminBase) =>
                    let adminCfg = adminBase |> Postgres.withMaxConnections(1) |> Postgres.withApplicationName("weft-commerce-init");
                    match Postgres.open(adminCfg) {
                        case Err(_) => tryUrl(targetUrl)
                        case Ok(adminDb) =>
                            let _ = run {
                                Db.executeSql("CREATE DATABASE weft_commerce")
                            } with Postgres.runWith(adminDb)
                              with DbError.runToResult;
                            Postgres.close(adminDb);
                            tryUrl(targetUrl)
                    }
            };
        match tryUrl(cfg#databaseUrl) {
            case Ok(db) => Ok(db)
            case Err(firstErr) =>
                if (cfg#databaseUrlExplicit or cfg#appEnv == "production") {
                    Err(firstErr)
                } else {
                    // Auto-create `weft_commerce` on local dev Postgres (macOS Homebrew `$USER` or `postgres:postgres`)
                    let primaryAdmin = String.replace({src = "/weft_commerce"}, {dst = "/postgres"}, cfg#databaseUrl);
                    match tryEnsureLocalDb(primaryAdmin, cfg#databaseUrl) {
                        case Ok(db) => Ok(db)
                        case Err(_) =>
                            let fallbackUrl = "postgres://postgres:postgres@127.0.0.1:5432/weft_commerce";
                            let fallbackAdmin = "postgres://postgres:postgres@127.0.0.1:5432/postgres";
                            match tryEnsureLocalDb(fallbackAdmin, fallbackUrl) {
                                case Ok(db) => Ok(db)
                                case Err(_) =>
                                    Err("${firstErr}\nHint: ensure PostgreSQL is running and pass DATABASE_URL=\"postgres://<user>@127.0.0.1:5432/weft_commerce\" (or run `createdb weft_commerce`).")
                            }
                    }
                }
        }
    }

}

def main(): Unit \ IO = {
    use Features.Checkout.OrderStore;
    use Features.Payments.PaymentGateway;
    use Shared.Config;
    use Shared.Config.{MailerProvider, PaymentProvider, StorageBackend};
    use Shared.Schema;
    use Time.Clock;
    use weft::Weft.Cache;
    use weft::Weft.Crypto;
    use weft::Weft.Db.ConnectionPool;
    use weft::Weft.Db.Postgres;
    use weft::Weft.DbError;
    use weft::Weft.Env;
    use weft::Weft.Health;
    use weft::Weft.HttpClient;
    use weft::Weft.HttpClient.JdkHttpClient;
    use weft::Weft.JobQueue;
    use weft::Weft.JobStore;
    use weft::Weft.JobWorker;
    use weft::Weft.Mailer;
    use weft::Weft.Metrics;
    use weft::Weft.PubSub;
    use weft::Weft.Random;
    use weft::Weft.RateLimiter;
    use weft::Weft.Scheduler;
    use weft::Weft.ScheduleStore;
    use weft::Weft.Server;
    use weft::Weft.ServerConfig;
    use weft::Weft.SessionStore;
    use weft::Weft.Tracing;
    use weft::Weft.WorkerHandle;

    let cfg = Env.runWithSystem(() -> Config.loadFromEnv());
    match Config.validateForStartup(cfg) {
        case Err(msg) =>
            println("Configuration error: ${msg}")
        case Ok(()) =>
            match LiveServer.openDatabase(cfg) {
                case Err(msg) =>
                    println("Failed to connect to PostgreSQL: ${msg}")
                case Ok(db) =>
                            let initRes = run {
                                if (cfg#seedDemo) Schema.initAndSeed(Crypto.defaultPasswordIterations())
                                else Schema.initSchemaOnly()
                            } with Postgres.runWith(db)
                              with DbError.runToResult
                              with Random.runWithSecureRandom;

                            match initRes {
                                case Err((kind, msg)) =>
                                    println("Database initialization failed (${kind}): ${msg}");
                                    Postgres.close(db)
                                case Ok(()) =>
                                    let metricsStore = Metrics.makeInMemory();
                                    let pubsubBroker = PubSub.makeInMemory();
                                    let drainState = Health.makeDrainState();
                                    let jdkHttpClient = HttpClient.makeJdk();

                                    let jobReg = ShopApp.jobRegistry(cfg#baseUrl);
                                    let workerCfg = JobWorker.defaultConfig() |> JobWorker.withConcurrency(2);
                                    let workerHandle = JobWorker.startBackground(workerCfg, () ->
                                        LiveServer.runWorkerStep(cfg, db, jdkHttpClient, workerCfg, jobReg)
                                    );

                                    let sched = ShopApp.maintenanceScheduler();
                                    let schedulerHandle = Scheduler.startBackground(60000i64, () ->
                                        LiveServer.runSchedulerTick(db, sched)
                                    );

                                    let app = ShopApp.buildWithBaseUrl(cfg#sessionSecret, Crypto.defaultPasswordIterations(), cfg#baseUrl);
                                    let ioApp = LiveServer.wire(cfg, db, jdkHttpClient, metricsStore, pubsubBroker, drainState, app);
                                    let srvCfg = ServerConfig.local(cfg#port)
                                        |> ServerConfig.withReadTimeoutMs(15000i64)
                                        |> ServerConfig.withHandlerTimeoutMs(30000i64)
                                        |> ServerConfig.withShutdownGraceSeconds(5);

                                    let st = Postgres.stats(db);
                                    let poolDesc = "${ConnectionPool.statsMaxConnections(st)} pooled PostgreSQL connections";
                                    let storageDesc = match cfg#storageBackend {
                                        case StorageBackend.LocalDir(d) => "local:${d}/"
                                        case StorageBackend.S3(_)       => "s3-compatible"
                                    };
                                    let payDesc = Config.paymentProviderLabel(cfg#paymentProvider);

                                    println("Weft Commerce Platform (${cfg#appEnv}) at ${cfg#baseUrl}");
                                    println("  Database:    PostgreSQL (${poolDesc}) · Demo seed: ${cfg#seedDemo}");
                                    println("  Storage:     ${storageDesc} · Payments: ${payDesc}");
                                    println("  Storefront:  ${cfg#baseUrl}/  (Setup wizard at /setup when no admin exists)");
                                    println("  Track Order: ${cfg#baseUrl}/track  ·  Sitemap: ${cfg#baseUrl}/sitemap.xml");
                                    println("  Admin:       ${cfg#baseUrl}/admin  ·  Weft.Admin Console: ${cfg#baseUrl}/admin/console");
                                    println("  Behaviors:   ${cfg#baseUrl}/_behaviors  ·  API Docs: ${cfg#baseUrl}/_docs/swagger");

                                    let shutdownHooks =
                                        (() -> Health.markDraining(drainState)) ::
                                        (() -> WorkerHandle.stop(schedulerHandle)) ::
                                        (() -> WorkerHandle.stop(workerHandle)) ::
                                        (() -> HttpClient.closeJdk(jdkHttpClient)) ::
                                        (() -> Postgres.close(db)) ::
                                        Nil;

                                    match Server.serveWithShutdown(srvCfg, shutdownHooks, ioApp) {
                                        case Ok(())   => ()
                                        case Err(msg) =>
                                            println("Server error: ${msg}");
                                            Health.markDraining(drainState);
                                            WorkerHandle.stop(schedulerHandle);
                                            WorkerHandle.stop(workerHandle);
                                            HttpClient.closeJdk(jdkHttpClient);
                                            Postgres.close(db)
                                    }
                            }
                    }
    }
}
