mod DeskApp {
    use Features.Accounts
    use Features.Accounts.UserStore
    use Features.AdminAndApi
    use Features.Catalog
    use Features.Catalog.CatalogStore
    use Features.Checkout
    use Features.Checkout.{OrderStore, PaymentGateway}
    use Time.Clock
    use weft::Weft.App
    use weft::Weft.BehaviorUi
    use weft::Weft.Compression
    use weft::Weft.Cookie.SameSite
    use weft::Weft.Csrf
    use weft::Weft.Health
    use weft::Weft.HttpError
    use weft::Weft.JobStore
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
    use weft::Weft.Tracing

    // ANCHOR: app_composition
    /// Focused domain effects — zero coupling to SQLite, PostgreSQL, Db, or IO.
    pub type alias DomainEffects = {
        CatalogStore, UserStore, OrderStore, PaymentGateway
    }

    pub type alias AppEffects = DomainEffects + {
        SessionStore, JobStore, RateLimiter, Metrics, Tracing, Random, Clock, Logger
    }

    pub def maintenanceScheduler(): Scheduler[{SessionStore, RateLimiter, JobStore, Clock}] =
        Scheduler.empty()
            |> Scheduler.task("prune_expired_sessions", Schedule.everyMinutes(15), () -> {
                let _ = SessionStore.pruneExpired(Clock.now());
                ()
            })
            |> Scheduler.task("prune_expired_rate_limits", Schedule.everyMinutes(15), () -> {
                let _ = RateLimiter.pruneExpired(Clock.now());
                ()
            })

    pub def behaviorPortal(): BehaviorUi =
        BehaviorUi.make("Weft Desk", "1.0.0")
            |> BehaviorUi.withSubtitle("Living product walkthrough (01–05) proven across Pure and Real database handlers.")
            |> BehaviorUi.withRouter(AdminAndApi.apiRoutes("docs-schema-only"))
            |> BehaviorUi.withNavLink("Storefront", "/")
            |> BehaviorUi.withNavLink("Admin Console", "/admin/console")

    pub def build(sessionSecret: String, pbkdf2Iterations: Int32): App[AppEffects] = {
        let csrfCfg = Csrf.defaultConfig();
        let sessionCfg = Session.config(sessionSecret)
            |> Session.withCookieName("weft_desk_session")
            |> Session.withSameSite(SameSite.Lax)
            |> Session.withTtlSeconds(86400 * 7);

        // Group 1: Public & optional-auth browser reads
        let publicReads =
            Router.empty()
                |> Router.merge(Catalog.publicReadRoutes(() -> UserStore.hasOwner()))
                |> Router.merge(Accounts.readRoutes())
                |> Router.merge(Checkout.readRoutes())
                |> Router.withMiddleware(OptionalAuth.session(Accounts.loadPrincipal));

        // Group 2: Rate-limited & CSRF-protected browser mutations
        let loginThrottle = RateLimiter.perMinute(10) |> RateLimiter.withPrefix("login");
        let authMuts =
            Accounts.mutationRoutes(pbkdf2Iterations)
                |> Router.withMiddleware(Csrf.routeMiddleware(csrfCfg))
                |> Router.withMiddleware(RateLimiter.routeMiddleware(loginThrottle, () -> Option.getWithDefault("local", Req.header("X-Real-IP"))));

        let browserMuts =
            Router.empty()
                |> Router.merge(authMuts)
                |> Router.merge(Checkout.csrfMutationRoutes() |> Router.withMiddleware(Csrf.routeMiddleware(csrfCfg)))
                |> Router.merge(AdminAndApi.adminRoutes() |> Router.withMiddleware(Csrf.routeMiddleware(csrfCfg)));

        // Group 3: Stateless probes, HMAC webhooks & JWT REST API (exempt from cookie CSRF)
        let statelessRoutes =
            Router.empty()
                |> Router.merge(Health.livenessRoute("/healthz"))
                |> Router.merge(Metrics.routes("/metrics"))
                |> Router.merge(Checkout.webhookRoutes() |> Router.withMiddleware(Middleware.routeErrorJson))
                |> Router.merge(AdminAndApi.apiRoutes(sessionSecret));

        let fullRouter =
            Router.empty()
                |> Router.merge(statelessRoutes)
                |> Router.merge(publicReads)
                |> Router.merge(browserMuts);

        fullRouter
            |> Router.toApp
            |> Middleware.errorNegotiated
            |> Session.middleware(sessionCfg)
            |> Compression.middleware
            |> Middleware.securityHeaders
            |> Metrics.middleware
            |> Tracing.middleware
            |> Middleware.timingHeader
            |> Middleware.requestLogger
    }
    // ANCHOR_END: app_composition
}
