mod E2E.TestE2EStorefrontContentSeoAndGraphQl {
    use Assert.{assertEq, assertTrue}
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// MFTF Store: Admin creates a custom CAD store view, shopper switches USD -> EUR -> CAD with live conversion.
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

    /// MFTF CMS Static Blocks: Admin updates `home_promo` static block and storefront immediately renders updated banner.
    @Test
    pub def testAdminCreatesStaticCmsBlockAndStorefrontRendersIt(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Store Views, Content & SEO", "Admin", "Admin creates static CMS block and storefront renders it", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/cms-blocks", app, admin);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/cms-blocks",
                ("identifier", "home_promo") :: ("title", "Autumn Harvest Launch") ::
                ("content", "New CNC keyboards & Studio DACs now shipping daily.") :: Nil, app, admin));

            let home = TestSession.get("/", app, shopper);
            TestAssert.ok(home);
            TestAssert.bodyContains("Autumn Harvest Launch", home);
            TestAssert.bodyContains("New CNC keyboards &amp; Studio DACs", home)
        })

    /// MFTF CMS Pages: Admin creates published & draft CMS pages -> published renders 200, draft returns 404.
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

    /// MFTF UrlRewrite: Seeded 301 `/audio-cable` redirects, Admin creates custom 302 `/promo-audio`, shopper follows redirect.
    @Test
    pub def testSeeded301AndAdminCreated302UrlRewritesRedirectShoppers(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Store Views, Content & SEO", "Shopper", "Seeded 301 and admin created 302 URL rewrites redirect shoppers", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            // Seeded 301 redirect
            let r301 = TestSession.get("/audio-cable", app, shopper);
            TestAssert.status(301, r301);
            assertEq(expected = Some("/products/braided-ofc-audio-cable"), Response.header("Location", r301));

            // Admin creates 302 rewrite
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/url-rewrites", app, admin);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/url-rewrites",
                ("request_path", "/promo-audio") :: ("target_path", "/products/pulse-usbc-dac-amp") ::
                ("redirect_code", "302") :: ("description", "Campaign landing") :: Nil, app, admin));

            let r302 = TestSession.get("/promo-audio", app, shopper);
            TestAssert.status(302, r302);
            assertEq(expected = Some("/products/pulse-usbc-dac-amp"), Response.header("Location", r302))
        })

    /// MFTF Search: Synonym rewriting ('gan' -> 'charger'), hit logging, and search redirect URL rule.
    @Test
    pub def testSearchSynonymsMatchProductsTrackHitsAndSupportRedirectUrl(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Store Views, Content & SEO", "Shopper", "Search synonyms match products track hits and support redirect URL", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            // Seeded synonym: "gan" -> "charger" matches OLED USB-C Power Meter (and 65W GaN Charger in SQLite)
            let synRes = TestSession.get("/?q=gan", app, shopper);
            TestAssert.ok(synRes);
            TestAssert.bodyContains("OLED USB-C Power Meter", synRes);

            // Admin adds a direct search redirect URL for "handbook"
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let searchAdmin = TestSession.get("/admin/search", app, admin);
            TestAssert.bodyContains("gan", searchAdmin);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/search",
                ("query_text", "handbook") :: ("synonym_for", "") ::
                ("redirect_url", "/products/qmk-firmware-dsp-manual") :: Nil, app, admin));

            let redirRes = TestSession.get("/?q=handbook", app, shopper);
            TestAssert.status(303, redirRes);
            assertEq(expected = Some("/products/qmk-firmware-dsp-manual"), Response.header("Location", redirRes))
        })

    /// MFTF Newsletter: Shopper subscribes, Admin sees subscriber + token, shopper unsubscribes via token link.
    @Test
    pub def testShopperSubscribesToNewsletterAndUnsubscribesByToken(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Store Views, Content & SEO", "Shopper", "Shopper subscribes to newsletter and unsubscribes by token", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let admin = TestSession.make(rc);
            let _ = TestSession.get("/", app, shopper);
            TestAssert.status(303, TestSession.postFormWithCsrf("/newsletter/subscribe",
                ("email", "dispatch@example.com") :: ("name", "Hardware Enthusiast") :: ("return_to", "/") :: Nil,
                app, shopper));

            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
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
        })

    /// MFTF SEO: robots.txt, sitemap.xml, Product JSON-LD, and RFC 9110 Accept: application/json content negotiation.
    @Test
    pub def testRobotsTxtSitemapXmlJsonLdAndJsonAcceptNegotiationWork(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Store Views, Content & SEO", "Shopper", "robots.txt sitemap XML JSON-LD and JSON accept negotiation work", (_ctx, app) -> region rc {
            let bot = TestSession.make(rc);
            let robots = TestSession.get("/robots.txt", app, bot);
            TestAssert.ok(robots);
            TestAssert.bodyContains("Sitemap:", robots);

            let sm = TestSession.get("/sitemap.xml", app, bot);
            TestAssert.ok(sm);
            TestAssert.bodyContains("/products/pulse-usbc-dac-amp", sm);
            TestAssert.bodyContains("/collections/flagship-audio", sm);

            let htmlPdp = TestSession.get("/products/pulse-usbc-dac-amp", app, bot);
            TestAssert.ok(htmlPdp);
            TestAssert.bodyContains("application/ld+json", htmlPdp);

            let jsonReq = Request.make(Method.Get, "/products/pulse-usbc-dac-amp")
                |> Request.withHeader("Accept", "application/json");
            let jsonPdp = TestSession.send(jsonReq, app, bot);
            TestAssert.ok(jsonPdp);
            TestAssert.bodyContains("AUD-DAC-01", jsonPdp)
        })

    /// MFTF GraphQL: Query storeConfig, storeViews, categories, collections, cmsBlocks, cmsPage & searchTerms.
    @Test
    pub def testGraphQlReturnsStoreConfigViewsCategoriesCollectionsAndCms(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Store Views, Content & SEO", "API Client", "GraphQL returns store config views categories collections and CMS", (_ctx, app) -> region rc {
            let client = TestSession.make(rc);
            let res = E2EHarness.postGraphQl(
                "{ storeConfig { storeName currencyCode } storeViews { code currencyCode rateBps } categories { slug name } collections { handle title } cmsBlocks(identifier: \"home_promo\") { identifier title } cmsPage(handle: \"our-story\") { handle title } searchTerms { queryText synonymFor } }",
                app, client
            );
            TestAssert.ok(res);
            TestAssert.bodyContains("currencyCode", res);
            TestAssert.bodyContains("flagship-audio", res);
            TestAssert.bodyContains("home_promo", res);
            TestAssert.bodyContains("our-story", res);
            TestAssert.bodyContains("gan", res);

            // GET /graphql without query returns discovery payload
            let intro = TestSession.get("/graphql", app, client);
            TestAssert.ok(intro);
            TestAssert.bodyContains("/graphql", intro)
        })

    /// MFTF GraphQL Catalog: Query filtered products list & single downloadable product with EAV attributes, tiers & links.
    @Test
    pub def testGraphQlReturnsFilteredProductsWithSpecsTiersAndDownloads(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Store Views, Content & SEO", "API Client", "GraphQL returns filtered products with specs tiers and downloads", (_ctx, app) -> region rc {
            let client = TestSession.make(rc);
            let res1 = E2EHarness.postGraphQl(
                "{ products(category: \"audio\", pageSize: 5) { sku slug name priceCents } product(slug: \"nova-studio-in-ear-monitors\") { sku attributes tierPrices variants } }",
                app, client
            );
            TestAssert.ok(res1);
            TestAssert.bodyContains("AUD-DAC-01", res1);
            TestAssert.bodyContains("AUD-IEM-02", res1);
            TestAssert.bodyContains("3.5mm Balanced", res1);
            TestAssert.bodyContains("2100", res1);

            let res2 = E2EHarness.postGraphQl(
                "{ product(slug: \"qmk-firmware-dsp-manual\") { sku productType taxClass downloadableLinks } }",
                app, client
            );
            TestAssert.ok(res2);
            TestAssert.bodyContains("DIG-DSP-01", res2);
            TestAssert.bodyContains("downloadable", res2);
            TestAssert.bodyContains("QMK Firmware", res2)
        })

    /// MFTF GraphQL Negative Cases: Malformed JSON / syntax returns 400; unknown field returns GraphQL errors array.
    @Test
    pub def testGraphQlRejectsMalformedQueryWith400AndReportsUnknownField(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Store Views, Content & SEO", "API Client", "GraphQL rejects malformed query with 400 and reports unknown field", (_ctx, app) -> region rc {
            let client = TestSession.make(rc);
            TestAssert.status(400, E2EHarness.postJson("/graphql", "{not-json", app, client));
            TestAssert.status(400, E2EHarness.postGraphQl("no braces here", app, client));

            let unk = E2EHarness.postGraphQl("{ nonExistentField { id } }", app, client);
            TestAssert.ok(unk);
            TestAssert.bodyContains("errors", unk);
            TestAssert.bodyContains("Unknown GraphQL field", unk);
            assertTrue(true)
        })
}
