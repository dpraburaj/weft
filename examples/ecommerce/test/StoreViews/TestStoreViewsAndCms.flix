mod Tests.StoreViews.StoreViewsAndCms {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Admin creates a custom CAD store view and shopper switches USD -> EUR -> CAD with live conversion.
    @Test
    pub def testAdminCreatesStoreViewAndShopperSwitchesCurrencyLive(): Unit \ {IO, Assert} =
        E2EHarness.behavior("01 Store Launch & Setup", "Admin", "01.05 Create regional store views with FX rates for live currency switching (builds on 01.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin creates a Canada Store (CAD) store view with 1.35x FX rate", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/stores", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/stores",
                    ("code", "ca") :: ("name", "Canada Store (CAD)") :: ("locale", "en_CA") ::
                    ("currency_code", "CAD") :: ("rate_bps", "13500") :: Nil, app, admin))
            });

            Behavior.action("Shopper switches to the EU store view and sees live EUR pricing", () -> {
                let _ = TestSession.get("/", app, shopper);
                TestAssert.status(303, TestSession.postFormWithCsrf("/store/switch",
                    ("store_view", "eu") :: ("return_to", "/") :: Nil, app, shopper));
                let euPg = TestSession.get("/", app, shopper);
                TestAssert.ok(euPg);
                TestAssert.bodyContains("EUR", euPg);
                TestAssert.bodyContains("€", euPg)
            });

            Behavior.action("Shopper switches to the Canada store view and sees live CAD pricing", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/store/switch",
                    ("store_view", "ca") :: ("return_to", "/") :: Nil, app, shopper));
                let caPg = TestSession.get("/", app, shopper);
                TestAssert.ok(caPg);
                TestAssert.bodyContains("Canada Store (CAD)", caPg);
                TestAssert.bodyContains("CA$", caPg)
            })
        })

    /// Admin updates `home_promo` static CMS block and storefront immediately renders updated banner.
    @Test
    pub def testAdminCreatesStaticCmsBlockAndStorefrontRendersIt(): Unit \ {IO, Assert} =
        E2EHarness.behavior("03 Content, Search & SEO", "Admin", "03.01 Update a static CMS promotional block rendered live on the home page (builds on 01.02)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin updates the home_promo static CMS block", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/cms-blocks", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/cms-blocks",
                    ("identifier", "home_promo") :: ("title", "Autumn Hardware Launch") ::
                    ("content", "New CNC keyboards & Studio DACs now shipping daily.") :: Nil, app, admin))
            });

            Behavior.action("Storefront home page renders the updated promotional banner", () -> {
                let home = TestSession.get("/", app, shopper);
                TestAssert.ok(home);
                TestAssert.bodyContains("Autumn Hardware Launch", home);
                TestAssert.bodyContainsText("New CNC keyboards & Studio DACs", home)
            })
        })

    /// Admin creates published & draft CMS pages -> published renders 200, draft returns 404.
    @Test
    pub def testPublishedCmsPageRendersWhileDraftPageReturns404(): Unit \ {IO, Assert} =
        E2EHarness.behavior("03 Content, Search & SEO", "Shopper", "03.02 Render published CMS pages publicly while hiding drafts with 404 (extends 03.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin creates one published CMS page and one unpublished draft page", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/pages", app, admin);

                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pages",
                    ("handle", "firmware-releases") :: ("title", "Firmware Release Notes") ::
                    ("body", "Firmware updates ship every Tuesday and Friday.") :: ("published", "1") :: Nil, app, admin));
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pages",
                    ("handle", "unreleased-faq") :: ("title", "Internal Draft FAQ") ::
                    ("body", "Draft only.") :: Nil, app, admin))
            });

            Behavior.action("Shopper views the published CMS page with 200 OK", () -> {
                let pubPg = TestSession.get("/pages/firmware-releases", app, shopper);
                TestAssert.ok(pubPg);
                TestAssert.bodyContains("Firmware Release Notes", pubPg)
            });

            Behavior.action("Unpublished draft CMS page returns 404 Not Found to shoppers", () -> {
                let draftPg = TestSession.get("/pages/unreleased-faq", app, shopper);
                TestAssert.status(404, draftPg)
            })
        })
}
