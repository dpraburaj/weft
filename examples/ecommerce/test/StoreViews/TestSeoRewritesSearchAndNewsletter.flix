mod Tests.StoreViews.SeoRewritesSearchAndNewsletter {
    use Assert.assertEq
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Seeded 301 `/audio-cable` redirects and Admin creates custom 302 `/promo-audio` redirect.
    @Test
    pub def testSeeded301AndAdminCreated302UrlRewritesRedirectShoppers(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Store Views, Content & SEO", "Shopper", "Seeded 301 and admin created 302 URL rewrites redirect shoppers", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            let r301 = TestSession.get("/audio-cable", app, shopper);
            TestAssert.status(301, r301);
            assertEq(expected = Some("/products/braided-ofc-audio-cable"), Response.header("Location", r301));

            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/url-rewrites", app, admin);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/url-rewrites",
                ("request_path", "/promo-audio") :: ("target_path", "/products/pulse-usbc-dac-amp") ::
                ("redirect_code", "302") :: ("description", "Campaign landing") :: Nil, app, admin));

            let r302 = TestSession.get("/promo-audio", app, shopper);
            TestAssert.status(302, r302);
            assertEq(expected = Some("/products/pulse-usbc-dac-amp"), Response.header("Location", r302))
        })

    /// Search synonym rewriting ('gan' -> 'charger'), hit logging, and search redirect URL rule.
    @Test
    pub def testSearchSynonymsMatchProductsTrackHitsAndSupportRedirectUrl(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Store Views, Content & SEO", "Shopper", "Search synonyms match products track hits and support redirect URL", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            let synRes = TestSession.get("/?q=gan", app, shopper);
            TestAssert.ok(synRes);
            TestAssert.bodyContains("OLED USB-C Power Meter", synRes);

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

    /// Shopper subscribes to newsletter, Admin sees subscriber + token, shopper unsubscribes via token link.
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

    /// robots.txt, sitemap.xml, Product JSON-LD, and RFC 9110 Accept: application/json content negotiation.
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
}
