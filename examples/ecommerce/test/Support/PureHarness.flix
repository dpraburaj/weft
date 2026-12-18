pub mod Support.PureHarness {
    use Features.Admin.AdminSecurityStore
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
    use Features.Payments.Drivers.SandboxDriver
    use Features.Pricing.PricingRuleStore
    use Features.Pricing.SubscriptionStore
    use Features.StoreViews.ContentAndAccessStore
    use Features.StoreViews.StoreViewStore
    use Shared.Domain.{CmsPage, Collection, GiftCard, Order, OrderItem, Product, ProductVariant, PromoCode}
    use Support.Fixtures
    use weft::Weft.App
    use weft::Weft.Cache
    use weft::Weft.Metrics
    use weft::Weft.Random
    use weft::Weft.RateLimiter
    use weft::Weft.Response
    use weft::Weft.SessionStore
    use weft::Weft.Span
    use weft::Weft.StaticStore
    use weft::Weft.TestEffects
    use weft::Weft.TestSession
    use weft::Weft.Tracing

    ///
    /// Runs `f(app)` inside a **100% pure, zero-IO, zero-SQLite** full commerce environment!
    /// Uses concrete effect rows (`ShopApp.ShopEffects + Assert` / `+ IO`) so Flix solves
    /// 0-variable ground effect equations in milliseconds across all 13 split domain stores.
    ///
    pub def runPureShop(
        f: App[ShopApp.ShopEffects] -> Unit \ ShopApp.ShopEffects + Assert
    ): (Unit, List[Span]) \ Assert =
        runPureShopWithOrders(Nil, Nil, f)

    pub def runPureShopWithOrders(
        seedOrders: List[Order],
        seedItems: List[OrderItem],
        f: App[ShopApp.ShopEffects] -> a \ ShopApp.ShopEffects + Assert
    ): (a, List[Span]) \ Assert = {
        let app = ShopApp.buildWithBaseUrl(Fixtures.testSecret(), 1000, Fixtures.testBaseUrl());
        runConcreteAssert(
            true,
            Fixtures.pureSeedProducts(),
            Fixtures.pureSeedVariants(),
            Fixtures.pureSeedCollections(),
            Fixtures.pureSeedPages(),
            Fixtures.pureCatalogLookup,
            Fixtures.pureSeedPromos(),
            Fixtures.pureSeedGiftCards(),
            seedOrders,
            seedItems,
            () -> f(app)
        )
    }

    pub def runPureShopWithOrdersIO(
        seedOrders: List[Order],
        seedItems: List[OrderItem],
        f: App[ShopApp.ShopEffects] -> a \ ShopApp.ShopEffects + IO
    ): (a, List[Span]) \ IO = {
        let app = ShopApp.buildWithBaseUrl(Fixtures.testSecret(), 1000, Fixtures.testBaseUrl());
        runConcreteIO(
            true,
            Fixtures.pureSeedProducts(),
            Fixtures.pureSeedVariants(),
            Fixtures.pureSeedCollections(),
            Fixtures.pureSeedPages(),
            Fixtures.pureCatalogLookup,
            Fixtures.pureSeedPromos(),
            Fixtures.pureSeedGiftCards(),
            seedOrders,
            seedItems,
            () -> f(app)
        )
    }

    ///
    /// Runs `f(app)` inside a fresh, uninitialized store (zero users/admin) to test the First-Run Setup Wizard (`/setup`).
    ///
    pub def runPureFreshStore(
        f: App[ShopApp.ShopEffects] -> Unit \ ShopApp.ShopEffects + Assert
    ): (Unit, List[Span]) \ Assert = {
        let app = ShopApp.buildWithBaseUrl(Fixtures.testSecret(), 1000, Fixtures.testBaseUrl());
        runConcreteAssert(false, Nil, Nil, Nil, Nil, _ -> None, Nil, Nil, Nil, Nil, () -> f(app))
    }

    pub def runPureFreshStoreIO(
        f: App[ShopApp.ShopEffects] -> a \ ShopApp.ShopEffects + IO
    ): (a, List[Span]) \ IO = {
        let app = ShopApp.buildWithBaseUrl(Fixtures.testSecret(), 1000, Fixtures.testBaseUrl());
        runConcreteIO(false, Nil, Nil, Nil, Nil, _ -> None, Nil, Nil, Nil, Nil, () -> f(app))
    }

    def runConcreteAssert(
        seedUsers: Bool,
        products: List[Product],
        variants: List[ProductVariant],
        collections: List[Collection],
        pages: List[CmsPage],
        catalogLookup: Int64 -> Option[(Int64, String, String, String, String, Int64, Int32)],
        promos: List[PromoCode],
        giftCards: List[GiftCard],
        seedOrders: List[Order],
        seedItems: List[OrderItem],
        f: Unit -> a \ ShopApp.ShopEffects + Assert
    ): (a, List[Span]) \ Assert = {
        let sExt: Unit -> a \ {CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, CartStore, UserStore, ProductExtrasStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, PricingRuleStore, StoreViewStore, SalesDocStore, AdminSecurityStore, ModifierStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Time.Clock, StaticStore, Logger, Assert} =
            () -> StoreCreditAndSegmentStore.runPure(() ->
                PostPurchaseStore.runPure(() ->
                    TransferAndMetaStore.runPure(() ->
                        SubscriptionStore.runPure(() ->
                            ContentAndAccessStore.runPure(f)
                        )
                    )
                )
            );
        let s0: Unit -> a \ {CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, CartStore, UserStore, ProductExtrasStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Time.Clock, StaticStore, Logger, Assert} =
            () -> PricingRuleStore.runPure(() ->
                StoreViewStore.runPure(() ->
                    SalesDocStore.runPure(() ->
                        AdminSecurityStore.runPure(() ->
                            ModifierStore.runPure(sExt)
                        )
                    )
                )
            );
        let s1: Unit -> a \ {CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, CartStore, UserStore, ProductExtrasStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Time.Clock, StaticStore, Logger, Assert} =
            () -> SandboxDriver.runGateway(Fixtures.testPaymentWebhookSecret(), () ->
                OrderStore.runPure(seedOrders, seedItems, () ->
                    ReturnStore.runPure(() ->
                        DraftOrderStore.runPure(() ->
                            AnalyticsStore.runPure(() ->
                                WebhookStore.runPure(s0)
                            )
                        )
                    )
                )
            );
        let s2: Unit -> a \ {SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Time.Clock, StaticStore, Logger, Assert} =
            () -> {
                let users = if (seedUsers) Fixtures.pureSeedUsers() else Nil;
                InventoryStore.runPure(variants, () ->
                    CatalogStore.runPure(products, () ->
                        CollectionStore.runPure(collections, () ->
                            ReviewStore.runPure(() ->
                                ShippingTaxStore.runPure(() ->
                                    StoreSettingsStore.runPure(pages, () ->
                                        CartStore.runPure(catalogLookup, promos, giftCards, () ->
                                            ProductExtrasStore.runPure(() ->
                                                UserStore.runPure(users, s1)
                                            )
                                        )
                                    )
                                )
                            )
                        )
                    )
                )
            };
        TestEffects.runStandard(1735689600000i64, 42i64, () ->
            Tracing.runRecording(() ->
                Metrics.runPure(() ->
                    SessionStore.runPure(() ->
                        Cache.runPure(() ->
                            RateLimiter.runPure(() ->
                                StaticStore.runPure(Fixtures.defaultStaticAssets(), s2)
                            )
                        )
                    )
                )
            )
        )
    }

    def runConcreteIO(
        seedUsers: Bool,
        products: List[Product],
        variants: List[ProductVariant],
        collections: List[Collection],
        pages: List[CmsPage],
        catalogLookup: Int64 -> Option[(Int64, String, String, String, String, Int64, Int32)],
        promos: List[PromoCode],
        giftCards: List[GiftCard],
        seedOrders: List[Order],
        seedItems: List[OrderItem],
        f: Unit -> a \ ShopApp.ShopEffects + IO
    ): (a, List[Span]) \ IO = {
        let sExt: Unit -> a \ {CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, CartStore, UserStore, ProductExtrasStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, PricingRuleStore, StoreViewStore, SalesDocStore, AdminSecurityStore, ModifierStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Time.Clock, StaticStore, Logger, IO} =
            () -> StoreCreditAndSegmentStore.runPure(() ->
                PostPurchaseStore.runPure(() ->
                    TransferAndMetaStore.runPure(() ->
                        SubscriptionStore.runPure(() ->
                            ContentAndAccessStore.runPure(f)
                        )
                    )
                )
            );
        let s0: Unit -> a \ {CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, CartStore, UserStore, ProductExtrasStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Time.Clock, StaticStore, Logger, IO} =
            () -> PricingRuleStore.runPure(() ->
                StoreViewStore.runPure(() ->
                    SalesDocStore.runPure(() ->
                        AdminSecurityStore.runPure(() ->
                            ModifierStore.runPure(sExt)
                        )
                    )
                )
            );
        let s1: Unit -> a \ {CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, CartStore, UserStore, ProductExtrasStore, SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Time.Clock, StaticStore, Logger, IO} =
            () -> SandboxDriver.runGateway(Fixtures.testPaymentWebhookSecret(), () ->
                OrderStore.runPure(seedOrders, seedItems, () ->
                    ReturnStore.runPure(() ->
                        DraftOrderStore.runPure(() ->
                            AnalyticsStore.runPure(() ->
                                WebhookStore.runPure(s0)
                            )
                        )
                    )
                )
            );
        let s2: Unit -> a \ {SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Time.Clock, StaticStore, Logger, IO} =
            () -> {
                let users = if (seedUsers) Fixtures.pureSeedUsers() else Nil;
                InventoryStore.runPure(variants, () ->
                    CatalogStore.runPure(products, () ->
                        CollectionStore.runPure(collections, () ->
                            ReviewStore.runPure(() ->
                                ShippingTaxStore.runPure(() ->
                                    StoreSettingsStore.runPure(pages, () ->
                                        CartStore.runPure(catalogLookup, promos, giftCards, () ->
                                            ProductExtrasStore.runPure(() ->
                                                UserStore.runPure(users, s1)
                                            )
                                        )
                                    )
                                )
                            )
                        )
                    )
                )
            };
        TestEffects.runStandard(1735689600000i64, 42i64, () ->
            Tracing.runRecording(() ->
                Metrics.runPure(() ->
                    SessionStore.runPure(() ->
                        Cache.runPure(() ->
                            RateLimiter.runPure(() ->
                                StaticStore.runPure(Fixtures.defaultStaticAssets(), s2)
                            )
                        )
                    )
                )
            )
        )
    }

    pub def loginPure(
        email: String,
        password: String,
        app: App[ShopApp.ShopEffects],
        browser: TestSession[r]
    ): Response \ ShopApp.ShopEffects + r = {
        let _ = TestSession.get("/login", app, browser);
        TestSession.postFormWithCsrf(
            "/login",
            ("email", email) :: ("password", password) :: Nil,
            app,
            browser
        )
    }

}
