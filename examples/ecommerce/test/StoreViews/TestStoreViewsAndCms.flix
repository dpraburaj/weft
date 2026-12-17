mod Tests.StoreViews.StoreViewsAndCms {
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Admin creates a custom CAD store view and shopper switches USD -> EUR -> CAD with live conversion.
    @Test
    pub def testAdminCreatesStoreViewAndShopperSwitchesCurrencyLive(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Store Views, Content & SEO", "Admin", "Admin creates store view and shopper switches currency live", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/stores", app, admin);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/stores",
                ("code", "ca") :: ("name", "Canada Store (CAD)") :: ("locale", "en_CA") ::
                ("currency_code", "CAD") :: ("rate_bps", "13500") :: Nil, app, admin));

            let _ = TestSession.get("/", app, shopper);
            TestAssert.status(303, TestSession.postFormWithCsrf("/store/switch",
                ("store_view", "eu") :: ("return_to", "/") :: Nil, app, shopper));
            let euPg = TestSession.get("/", app, shopper);
            TestAssert.ok(euPg);
            TestAssert.bodyContains("EUR", euPg);
            TestAssert.bodyContains("€", euPg);

            TestAssert.status(303, TestSession.postFormWithCsrf("/store/switch",
                ("store_view", "ca") :: ("return_to", "/") :: Nil, app, shopper));
            let caPg = TestSession.get("/", app, shopper);
            TestAssert.ok(caPg);
            TestAssert.bodyContains("Canada Store (CAD)", caPg);
            TestAssert.bodyContains("CA$", caPg)
        })

    /// Admin updates `home_promo` static CMS block and storefront immediately renders updated banner.
    @Test
    pub def testAdminCreatesStaticCmsBlockAndStorefrontRendersIt(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Store Views, Content & SEO", "Admin", "Admin creates static CMS block and storefront renders it", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/cms-blocks", app, admin);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/cms-blocks",
                ("identifier", "home_promo") :: ("title", "Autumn Hardware Launch") ::
                ("content", "New CNC keyboards & Studio DACs now shipping daily.") :: Nil, app, admin));

            let home = TestSession.get("/", app, shopper);
            TestAssert.ok(home);
            TestAssert.bodyContains("Autumn Hardware Launch", home);
            TestAssert.bodyContains("New CNC keyboards &amp; Studio DACs", home)
        })

    /// Admin creates published & draft CMS pages -> published renders 200, draft returns 404.
    @Test
    pub def testPublishedCmsPageRendersWhileDraftPageReturns404(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Store Views, Content & SEO", "Shopper", "Published CMS page renders while draft page returns 404", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/pages", app, admin);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pages",
                ("handle", "firmware-releases") :: ("title", "Firmware Release Notes") ::
                ("body", "Firmware updates ship every Tuesday and Friday.") :: ("published", "1") :: Nil, app, admin));
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pages",
                ("handle", "unreleased-faq") :: ("title", "Internal Draft FAQ") ::
                ("body", "Draft only.") :: Nil, app, admin));

            let pubPg = TestSession.get("/pages/firmware-releases", app, shopper);
            TestAssert.ok(pubPg);
            TestAssert.bodyContains("Firmware Release Notes", pubPg);
            TestAssert.status(404, TestSession.get("/pages/unreleased-faq", app, shopper))
        })
}
