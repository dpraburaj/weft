mod ShopApp {
    use Features.Admin.AdminFeature
    use Features.Admin.AdminJobs
    use Features.Admin.AdminSecurityStore
    use Features.Api.AdminApiFeature
    use Features.Api.GraphQlFeature
    use Features.Auth.AuthFeature
    use Features.Auth.StoreCreditAndSegmentStore
    use Features.Auth.UserStore
    use Features.Cart.CartFeature
    use Features.Cart.CartStore
    use Features.Catalog.CatalogFeature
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
    use Features.Checkout.CheckoutFeature
    use Features.Checkout.CheckoutJobs
    use Features.Checkout.DraftOrderStore
    use Features.Checkout.OrderStore
    use Features.Checkout.PostPurchaseStore
    use Features.Checkout.ReturnStore
    use Features.Checkout.SalesDocStore
    use Features.Checkout.WebhookStore
    use Features.Payments.PaymentWebhookFeature
    use Features.Pricing.PricingRuleStore
    use Features.Pricing.SubscriptionStore
    use Features.StoreViews.ContentAndAccessFeature
    use Features.StoreViews.ContentAndAccessStore
    use Features.StoreViews.StorefrontExtrasFeature
    use Features.StoreViews.StoreViewStore
    use Time.Clock
    use weft::Weft.App
    use weft::Weft.Auth
    use weft::Weft.Cache
    use weft::Weft.Compression
    use weft::Weft.Cors
    use weft::Weft.Csrf
    use weft::Weft.Health
    use weft::Weft.HttpClient
    use weft::Weft.HttpError
    use weft::Weft.JobError
    use weft::Weft.JobStore
    use weft::Weft.JobWorker
    use weft::Weft.JobWorker.{Registry => JobRegistry}
    use weft::Weft.Mailer
    use weft::Weft.Metrics
    use weft::Weft.Middleware
    use weft::Weft.OptionalAuth
    use weft::Weft.Random
    use weft::Weft.RateLimiter
    use weft::Weft.Req
    use weft::Weft.Router
    use weft::Weft.Schedule
    use weft::Weft.Scheduler
    use weft::Weft.Session
    use weft::Weft.SessionStore
    use weft::Weft.StaticFiles
    use weft::Weft.StaticStore
    use weft::Weft.Tracing

    ///
    /// Focused domain effects — each store owns a single bounded context rather than a god-effect.
    ///
    pub type alias DomainEffects = {
        CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore,
        CartStore, UserStore,
        OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore,
        PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, AdminSecurityStore, ModifierStore,
        StoreCreditAndSegmentStore, PostPurchaseStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore
    }

    ///
    /// Application-level capabilities: focused domain stores + Weft infrastructure effects.
    /// Completely decoupled from SQLite, `Db`, `DbError`, `Storage`, `PaymentGateway`, `HttpClient`, and raw SQL.
    ///
    pub type alias ShopEffects = DomainEffects + {
        SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger
    }

    pub def jobRegistry(baseUrl: String): JobRegistry[{Mailer, HttpClient, WebhookStore, Clock, JobError}] = {
        let reg1: JobRegistry[{Mailer, HttpClient, WebhookStore, Clock, JobError}] =
            JobWorker.emptyRegistry() |> CheckoutJobs.register(baseUrl);
        reg1 |> AdminJobs.register
    }

    pub def maintenanceScheduler(): Scheduler[{SessionStore, Cache, RateLimiter, JobStore, Clock}] =
        Scheduler.empty()
            |> Scheduler.task("reclaim_stale_jobs", Schedule.everyMinutes(5), () -> {
                let _ = JobWorker.reclaimStale(300000i64);
                ()
            })
            |> Scheduler.task("prune_expired_sessions", Schedule.everyMinutes(15), () -> {
                let _ = SessionStore.pruneExpired(Clock.now());
                ()
            })
            |> Scheduler.task("prune_expired_cache", Schedule.everyMinutes(15), () -> {
                let _ = Cache.pruneExpired(Clock.now());
                ()
            })
            |> Scheduler.task("prune_expired_rate_limits", Schedule.everyMinutes(15), () -> {
                let _ = RateLimiter.pruneExpired(Clock.now());
                ()
            })

    pub def build(sessionSecret: String, passwordIterations: Int32): App[ShopEffects] =
        buildWithBaseUrl(sessionSecret, passwordIterations, "http://127.0.0.1:8080")

    pub def buildWithBaseUrl(sessionSecret: String, passwordIterations: Int32, baseUrl: String): App[ShopEffects] = {
        let sessionCfg = Session.config(sessionSecret)
            |> Session.withCookieName("weft_shop_session")
            |> Session.withTtlSeconds(86400 * 7);
        let csrfCfg = Csrf.defaultConfig();

        // 1. Public Storefront, SEO, Collections, CMS, Blog, Policies, Password Gate, Cart, Compare, Downloads, Setup Wizard & Auth read routes
        let publicReadBase: Router[{Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, CartStore, UserStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, PostPurchaseStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore}] =
            Router.empty()
                |> Router.merge(CatalogFeature.publicReadRoutes(baseUrl))
                |> Router.merge(CartFeature.readRoutes())
                |> Router.merge(AuthFeature.readRoutes())
                |> Router.merge(StorefrontExtrasFeature.readRoutes())
                |> Router.merge(ContentAndAccessFeature.readRoutes());
        let publicReadRouter: Router[{Req, HttpError, Session, Random, CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, CartStore, UserStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, PostPurchaseStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore}] =
            publicReadBase |> Router.withMiddleware(OptionalAuth.session(Features.Auth.loadPrincipalByIdStr));

        // 2a. Storefront CSRF mutations (Cart HTMX + Modifiers + Grouped + Store Credit + Selling Plans, Reviews, Compare, Store View Switch, Newsletter, Stock Alerts, Blog Comments, Password Gate, Abandoned Checkout Capture)
        let storeMutBase: Router[{Req, HttpError, OptionalAuth, Session, Random, Metrics, CatalogStore, InventoryStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, CartStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, ModifierStore, PostPurchaseStore, SubscriptionStore, ContentAndAccessStore}] =
            Router.empty()
                |> Router.merge(CatalogFeature.publicMutationRoutes())
                |> Router.merge(CartFeature.mutationRoutes())
                |> Router.merge(StorefrontExtrasFeature.mutationRoutes())
                |> Router.merge(ContentAndAccessFeature.writeRoutes());
        let storeMutWithCsrf: Router[{Req, HttpError, OptionalAuth, Session, Random, Metrics, CatalogStore, InventoryStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, CartStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, ModifierStore, PostPurchaseStore, SubscriptionStore, ContentAndAccessStore}] =
            storeMutBase |> Router.withMiddleware(Csrf.routeMiddleware(csrfCfg));
        let storeMutRouter: Router[{Req, HttpError, Session, Random, Metrics, CatalogStore, InventoryStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, ModifierStore, PostPurchaseStore, SubscriptionStore, ContentAndAccessStore}] =
            storeMutWithCsrf |> Router.withMiddleware(OptionalAuth.session(Features.Auth.loadPrincipalByIdStr));

        // 2b. Rate-limited Auth, 2FA Verification, Setup Wizard & Password Reset CSRF mutations
        let authMutWithCsrf: Router[{Req, HttpError, OptionalAuth, Session, Random, RateLimiter, Clock, CatalogStore, InventoryStore, StoreSettingsStore, UserStore, CartStore, AdminSecurityStore}] =
            AuthFeature.mutationRoutes(passwordIterations) |> Router.withMiddleware(Csrf.routeMiddleware(csrfCfg));
        let authMutRouter: Router[{Req, HttpError, Session, Random, RateLimiter, Clock, CatalogStore, InventoryStore, StoreSettingsStore, UserStore, CartStore, AdminSecurityStore}] =
            authMutWithCsrf |> Router.withMiddleware(OptionalAuth.session(Features.Auth.loadPrincipalByIdStr));

        // 3. Authenticated Customer, Subscriptions, Checkout/Tracking, Merchant Admin, GraphQL, REST APIs & Payment Webhooks
        let customerSubRouter: Router[{Req, HttpError, Session, Random, StoreSettingsStore, CartStore, UserStore, StoreCreditAndSegmentStore, SubscriptionStore}] =
            ContentAndAccessFeature.customerRoutes()
                |> Router.withMiddleware(Csrf.routeMiddleware(csrfCfg))
                |> Router.withMiddleware(Auth.sessionOrRedirect("/login", Features.Auth.loadPrincipalByIdStr));
        let accountRouter: Router[{Req, HttpError, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, UserStore, CartStore, ProductExtrasStore, StoreCreditAndSegmentStore, SubscriptionStore}] =
            Router.empty()
                |> Router.merge(AuthFeature.accountRoutes(csrfCfg, passwordIterations))
                |> Router.merge(customerSubRouter);
        let checkoutRouter: Router[{Req, HttpError, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, OrderStore, ReturnStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, ModifierStore, StoreCreditAndSegmentStore, PostPurchaseStore, SubscriptionStore, ContentAndAccessStore}] =
            Router.empty()
                |> Router.merge(CheckoutFeature.publicCheckoutRoutes(csrfCfg))
                |> Router.merge(CheckoutFeature.authOrderRoutes(csrfCfg));
        let adminRouter: Router[{Req, HttpError, Session, Random, Clock, Cache} + DomainEffects] =
            AdminFeature.routes(csrfCfg, sessionSecret);
        let storefrontApiRouter: Router[{Req, CatalogStore, InventoryStore, CollectionStore, Cache, Clock}] =
            CatalogFeature.apiRoutes();
        let graphQlRouter: Router[{Req, Random, Clock, CatalogStore, InventoryStore, CollectionStore, ShippingTaxStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore, OrderStore, UserStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore}] =
            GraphQlFeature.routes(sessionSecret);
        let adminApiRouter: Router[{Req, Cache, Clock, RateLimiter, CatalogStore, InventoryStore, OrderStore, AnalyticsStore, WebhookStore, UserStore}] =
            AdminApiFeature.routes(sessionSecret);
        let paymentWebhookRouter: Router[{Req, OrderStore}] =
            PaymentWebhookFeature.routes();

        // 4. Compose full application router in concrete groups (keeps effect inference O(1))
        let infraAndPublicRouter: Router[{Req, HttpError, Session, Random, Clock, RateLimiter, Metrics, StaticStore, CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, OrderStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, AdminSecurityStore, ModifierStore, PostPurchaseStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore}] =
            Router.empty()
                |> Router.merge(Health.livenessRoute("/healthz"))
                |> Router.merge(Metrics.routes("/metrics"))
                |> Router.merge(StaticFiles.routes("/static", StaticFiles.defaultConfig()))
                |> Router.merge(CatalogFeature.mediaRoutes())
                |> Router.merge(paymentWebhookRouter)
                |> Router.merge(graphQlRouter)
                |> Router.merge(publicReadRouter)
                |> Router.merge(storeMutRouter)
                |> Router.merge(authMutRouter);

        let memberAndApiRouter: Router[{Req, HttpError, Session, Random, Clock, Cache, RateLimiter, CatalogStore, InventoryStore, CollectionStore, ShippingTaxStore, StoreSettingsStore, OrderStore, ReturnStore, AnalyticsStore, WebhookStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, ModifierStore, StoreCreditAndSegmentStore, PostPurchaseStore, SubscriptionStore, ContentAndAccessStore}] =
            Router.empty()
                |> Router.merge(accountRouter)
                |> Router.merge(checkoutRouter)
                |> Router.merge(adminApiRouter)
                |> Router.scope("/api", storefrontApiRouter);

        let fullRouter: Router[{Req, HttpError, Session, Random, Clock, Cache, RateLimiter, Metrics, StaticStore} + DomainEffects] =
            Router.empty()
                |> Router.merge(infraAndPublicRouter)
                |> Router.merge(memberAndApiRouter)
                |> Router.merge(AdminFeature.consoleRoutes(csrfCfg))
                |> Router.scope("/admin", adminRouter);

        let routed: App[DomainEffects + {Cache, RateLimiter, Metrics, HttpError, Session, Random, Clock, StaticStore}] =
            fullRouter
                |> Router.toApp
                |> StorefrontExtrasFeature.applyUrlRewrites
                |> ContentAndAccessFeature.passwordGateWrapper;

        let withErr: App[DomainEffects + {Cache, RateLimiter, Metrics, Session, Random, Clock, StaticStore}] =
            routed |> Middleware.errorNegotiated;
        let withSession: App[DomainEffects + {SessionStore, Cache, RateLimiter, Metrics, Random, Clock, StaticStore}] =
            withErr |> Session.middleware(sessionCfg);
        withSession
            |> Cors.middleware(Cors.permissive())
            |> Compression.middleware
            |> Middleware.securityHeaders
            |> Metrics.middleware
            |> Tracing.middleware
            |> Middleware.timingHeader
            |> Middleware.requestLogger
    }

}
