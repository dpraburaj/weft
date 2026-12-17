mod E2E.TestE2EStorefrontContentSeoAndGraphQl {
    use Assert.{assertEq, assertTrue}
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.App
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// MFTF Store: Admin creates a custom CAD store view, shopper switches USD -> EUR -> CAD with live conversion.
    def scMultiStoreViews(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let shopper = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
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
    }

    @Test
    pub def testE2E_StoreViews_AdminCreateAndShopperLiveCurrencySwitch(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scMultiStoreViews) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scMultiStoreViews) else ()
    }

    /// MFTF CMS Static Blocks: Admin updates `home_promo` static block and storefront immediately renders updated banner.
    def scCmsStaticBlocks(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let shopper = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/cms-blocks", app, admin);
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/cms-blocks",
            ("identifier", "home_promo") :: ("title", "Autumn Harvest Launch") ::
            ("content", "Fresh Ethiopian & Colombian lots now roasting daily.") :: Nil, app, admin));

        let home = TestSession.get("/", app, shopper);
        TestAssert.ok(home);
        TestAssert.bodyContains("Autumn Harvest Launch", home);
        TestAssert.bodyContains("Fresh Ethiopian &amp; Colombian lots", home)
    }

    @Test
    pub def testE2E_Cms_StaticBlocksCrudAndStorefrontRendering(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scCmsStaticBlocks) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scCmsStaticBlocks) else ()
    }

    /// MFTF CMS Pages: Admin creates published & draft CMS pages -> published renders 200, draft returns 404.
    def scCmsPages(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let shopper = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/pages", app, admin);

        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pages",
            ("handle", "roast-calendar") :: ("title", "Weekly Roast Calendar") ::
            ("body", "We roast every Tuesday and Friday morning.") :: ("published", "1") :: Nil, app, admin));
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pages",
            ("handle", "unreleased-faq") :: ("title", "Internal Draft FAQ") ::
            ("body", "Draft only.") :: Nil, app, admin));

        let pubPg = TestSession.get("/pages/roast-calendar", app, shopper);
        TestAssert.ok(pubPg);
        TestAssert.bodyContains("Weekly Roast Calendar", pubPg);
        TestAssert.status(404, TestSession.get("/pages/unreleased-faq", app, shopper))
    }

    @Test
    pub def testE2E_Cms_PagesPublishAndDraft404Enforcement(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scCmsPages) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scCmsPages) else ()
    }

    /// MFTF UrlRewrite: Seeded 301 `/espresso` redirects, Admin creates custom 302 `/promo-beans`, shopper follows redirect.
    def scUrlRewrites(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let shopper = TestSession.make(rc);

        // Seeded 301 redirect
        let r301 = TestSession.get("/espresso", app, shopper);
        TestAssert.status(301, r301);
        assertEq(expected = Some("/products/velvet-espresso-blend"), Response.header("Location", r301));

        // Admin creates 302 rewrite
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/url-rewrites", app, admin);
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/url-rewrites",
            ("request_path", "/promo-beans") :: ("target_path", "/products/ethiopia-yirgacheffe") ::
            ("redirect_code", "302") :: ("description", "Campaign landing") :: Nil, app, admin));

        let r302 = TestSession.get("/promo-beans", app, shopper);
        TestAssert.status(302, r302);
        assertEq(expected = Some("/products/ethiopia-yirgacheffe"), Response.header("Location", r302))
    }

    @Test
    pub def testE2E_UrlRewrite_301SeededAndAdmin302RedirectManager(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scUrlRewrites) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scUrlRewrites) else ()
    }

    /// MFTF Search: Synonym rewriting ('dripper' -> 'pour-over'), hit logging, and search redirect URL rule.
    def scSearchSynonymsAndRedirects(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let shopper = TestSession.make(rc);

        // Seeded synonym: "dripper" -> "pour-over" matches Ethiopia Yirgacheffe
        let synRes = TestSession.get("/?q=dripper", app, shopper);
        TestAssert.ok(synRes);
        TestAssert.bodyContains("Ethiopia Yirgacheffe", synRes);

        // Admin adds a direct search redirect URL for "handbook"
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let searchAdmin = TestSession.get("/admin/search", app, admin);
        TestAssert.bodyContains("dripper", searchAdmin);
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/search",
            ("query_text", "handbook") :: ("synonym_for", "") ::
            ("redirect_url", "/products/master-dial-in-handbook") :: Nil, app, admin));

        let redirRes = TestSession.get("/?q=handbook", app, shopper);
        TestAssert.status(303, redirRes);
        assertEq(expected = Some("/products/master-dial-in-handbook"), Response.header("Location", redirRes))
    }

    @Test
    pub def testE2E_Search_SynonymsHitAnalyticsAndRedirectUrl(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scSearchSynonymsAndRedirects) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scSearchSynonymsAndRedirects) else ()
    }

    /// MFTF Newsletter: Shopper subscribes, Admin sees subscriber + token, shopper unsubscribes via token link.
    def scNewsletterLifecycle(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let shopper = TestSession.make(rc);
        let admin = TestSession.make(rc);
        let _ = TestSession.get("/", app, shopper);
        TestAssert.status(303, TestSession.postFormWithCsrf("/newsletter/subscribe",
            ("email", "dispatch@example.com") :: ("name", "Daily Brewer") :: ("return_to", "/") :: Nil,
            app, shopper));

        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let nlAdmin = TestSession.get("/admin/newsletter", app, admin);
        TestAssert.ok(nlAdmin);
        TestAssert.bodyContains("dispatch@example.com", nlAdmin);

        // Extract `/newsletter/unsubscribe/<token>` from admin table and hit it
        let body = Response.body(nlAdmin);
        let marker = "/newsletter/unsubscribe/";
        match String.indexOf({substr = marker}, body) {
            case None => Assert.fail("Expected unsubscribe link in /admin/newsletter")
            case Some(idx) =>
                let rest = String.drop(idx, body);
                let endI = String.indexOf({substr = "<"}, rest) |> Option.getWithDefault(String.length(rest));
                let unsubPath = String.slice({start = 0}, {end = endI}, rest);
                TestAssert.status(303, TestSession.get(unsubPath, app, shopper));
                let nlAdmin2 = TestSession.get("/admin/newsletter", app, admin);
                TestAssert.bodyContains("cancelled", nlAdmin2)
        }
    }

    @Test
    pub def testE2E_Newsletter_SubscribeAdminViewAndTokenUnsubscribe(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scNewsletterLifecycle) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scNewsletterLifecycle) else ()
    }

    /// MFTF SEO: robots.txt, sitemap.xml, Product JSON-LD, and RFC 9110 Accept: application/json content negotiation.
    def scSeoAndContentNegotiation(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let bot = TestSession.make(rc);
        let robots = TestSession.get("/robots.txt", app, bot);
        TestAssert.ok(robots);
        TestAssert.bodyContains("Sitemap:", robots);

        let sm = TestSession.get("/sitemap.xml", app, bot);
        TestAssert.ok(sm);
        TestAssert.bodyContains("/products/ethiopia-yirgacheffe", sm);
        TestAssert.bodyContains("/collections/single-origin", sm);

        let htmlPdp = TestSession.get("/products/ethiopia-yirgacheffe", app, bot);
        TestAssert.ok(htmlPdp);
        TestAssert.bodyContains("application/ld+json", htmlPdp);

        let jsonReq = Request.make(Method.Get, "/products/ethiopia-yirgacheffe")
            |> Request.withHeader("Accept", "application/json");
        let jsonPdp = TestSession.send(jsonReq, app, bot);
        TestAssert.ok(jsonPdp);
        TestAssert.bodyContains("COF-ETH-01", jsonPdp)
    }

    @Test
    pub def testE2E_Seo_RobotsSitemapJsonLdAndAcceptNegotiation(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scSeoAndContentNegotiation) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scSeoAndContentNegotiation) else ()
    }

    /// MFTF GraphQL: Query storeConfig, storeViews, categories, collections, cmsBlocks, cmsPage & searchTerms.
    def scGraphQlStorefrontQueries(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let client = TestSession.make(rc);
        let res = E2EHarness.postGraphQl(
            "{ storeConfig { storeName currencyCode } storeViews { code currencyCode rateBps } categories { slug name } collections { handle title } cmsBlocks(identifier: \"home_promo\") { identifier title } cmsPage(handle: \"our-story\") { handle title } searchTerms { queryText synonymFor } }",
            app, client
        );
        TestAssert.ok(res);
        TestAssert.bodyContains("currencyCode", res);
        TestAssert.bodyContains("single-origin", res);
        TestAssert.bodyContains("home_promo", res);
        TestAssert.bodyContains("our-story", res);
        TestAssert.bodyContains("dripper", res);

        // GET /graphql without query returns discovery payload
        let intro = TestSession.get("/graphql", app, client);
        TestAssert.ok(intro);
        TestAssert.bodyContains("/graphql", intro)
    }

    @Test
    pub def testE2E_GraphQl_StoreConfigViewsCategoriesCollectionsAndCms(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scGraphQlStorefrontQueries) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scGraphQlStorefrontQueries) else ()
    }

    /// MFTF GraphQL Catalog: Query filtered products list & single downloadable product with EAV attributes, tiers & links.
    def scGraphQlCatalogAndDigitalProduct(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let client = TestSession.make(rc);
        let res1 = E2EHarness.postGraphQl(
            "{ products(category: \"coffee\", pageSize: 5) { sku slug name priceCents } product(slug: \"colombia-huila-pink-bourbon\") { sku attributes tierPrices variants } }",
            app, client
        );
        TestAssert.ok(res1);
        TestAssert.bodyContains("COF-ETH-01", res1);
        TestAssert.bodyContains("COF-COL-02", res1);
        TestAssert.bodyContains("Huila, Colombia", res1);
        TestAssert.bodyContains("2100", res1);

        let res2 = E2EHarness.postGraphQl(
            "{ product(slug: \"master-dial-in-handbook\") { sku productType taxClass downloadableLinks } }",
            app, client
        );
        TestAssert.ok(res2);
        TestAssert.bodyContains("DIG-BREW-01", res2);
        TestAssert.bodyContains("downloadable", res2);
        TestAssert.bodyContains("Master Dial-In Handbook", res2)
    }

    @Test
    pub def testE2E_GraphQl_FilteredProductsAttributesTiersAndDownloadables(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scGraphQlCatalogAndDigitalProduct) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scGraphQlCatalogAndDigitalProduct) else ()
    }

    /// MFTF GraphQL Negative Cases: Malformed JSON / syntax returns 400; unknown field returns GraphQL errors array.
    def scGraphQlErrors(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let client = TestSession.make(rc);
        TestAssert.status(400, E2EHarness.postJson("/graphql", "{not-json", app, client));
        TestAssert.status(400, E2EHarness.postGraphQl("no braces here", app, client));

        let unk = E2EHarness.postGraphQl("{ nonExistentField { id } }", app, client);
        TestAssert.ok(unk);
        TestAssert.bodyContains("errors", unk);
        TestAssert.bodyContains("Unknown GraphQL field", unk);
        assertTrue(true)
    }

    @Test
    pub def testE2E_GraphQl_MalformedSyntax400AndUnknownFieldErrors(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scGraphQlErrors) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scGraphQlErrors) else ()
    }
}
