mod Tests.StoreViews.SeoRewritesSearchAndNewsletter {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Seeded 301 `/audio-cable` redirects and Admin creates custom 302 `/promo-audio` redirect.
    @Test
    pub def testSeeded301AndAdminCreated302UrlRewritesRedirectShoppers(): Unit \ {IO, Assert} =
        E2EHarness.behavior("03 Content, Search & SEO", "Shopper", "03.06 Redirect shoppers via permanent 301 and campaign 302 URL rewrites (builds on 02.03)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Seeded 301 URL rewrite redirects /audio-cable to the braided OFC cable PDP", () -> {
                let r301 = TestSession.get("/audio-cable", app, shopper);
                TestAssert.status(301, r301);
                TestAssert.redirectsTo("/products/braided-ofc-audio-cable", r301)
            });

            Behavior.action("Admin creates a custom 302 campaign redirect for /promo-audio", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/url-rewrites", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/url-rewrites",
                    ("request_path", "/promo-audio") :: ("target_path", "/products/pulse-usbc-dac-amp") ::
                    ("redirect_code", "302") :: ("description", "Campaign landing") :: Nil, app, admin))
            });

            Behavior.action("Shopper visiting /promo-audio receives a 302 redirect to the Pulse USB-C DAC", () -> {
                let r302 = TestSession.get("/promo-audio", app, shopper);
                TestAssert.status(302, r302);
                TestAssert.redirectsTo("/products/pulse-usbc-dac-amp", r302)
            })
        })

    /// Search synonym rewriting ('gan' -> 'charger'), hit logging, and search redirect URL rule.
    @Test
    pub def testSearchSynonymsMatchProductsTrackHitsAndSupportRedirectUrl(): Unit \ {IO, Assert} =
        E2EHarness.behavior("03 Content, Search & SEO", "Shopper", "03.04 Match products via search synonyms, log search hits, and trigger redirect rules (builds on 02.03)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Shopper searches 'gan' and matches OLED USB-C Power Meter via synonym rule", () -> {
                let synRes = TestSession.get("/?q=gan", app, shopper);
                TestAssert.ok(synRes);
                TestAssert.bodyContains("OLED USB-C Power Meter", synRes)
            });

            Behavior.action("Admin sees 'gan' logged in search analytics and adds a redirect rule for 'handbook'", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let searchAdmin = TestSession.get("/admin/search", app, admin);
                TestAssert.ok(searchAdmin);
                TestAssert.bodyContains("gan", searchAdmin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/search",
                    ("query_text", "handbook") :: ("synonym_for", "") ::
                    ("redirect_url", "/products/qmk-firmware-dsp-manual") :: Nil, app, admin))
            });

            Behavior.action("Shopper searching 'handbook' is redirected directly to the firmware manual PDP", () -> {
                let redirRes = TestSession.get("/?q=handbook", app, shopper);
                TestAssert.status(303, redirRes);
                TestAssert.redirectsTo("/products/qmk-firmware-dsp-manual", redirRes)
            })
        })

    /// Shopper subscribes to newsletter, Admin sees subscriber + token, shopper unsubscribes via token link.
    @Test
    pub def testShopperSubscribesToNewsletterAndUnsubscribesByToken(): Unit \ {IO, Assert} =
        E2EHarness.behavior("03 Content, Search & SEO", "Shopper", "03.09 Subscribe to the storefront newsletter and unsubscribe via token link", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let admin = TestSession.make(rc);

            Behavior.action("Shopper subscribes to the storefront newsletter", () -> {
                let _ = TestSession.get("/", app, shopper);
                TestAssert.status(303, TestSession.postFormWithCsrf("/newsletter/subscribe",
                    ("email", "dispatch@example.com") :: ("name", "Hardware Enthusiast") :: ("return_to", "/") :: Nil,
                    app, shopper))
            });

            let unsubPath = Behavior.action("Admin sees the new subscriber and unsubscribe token link in /admin/newsletter", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let nlAdmin = TestSession.get("/admin/newsletter", app, admin);
                TestAssert.ok(nlAdmin);
                TestAssert.bodyContains("dispatch@example.com", nlAdmin);

                let body = Response.body(nlAdmin);
                let marker = "/newsletter/unsubscribe/";
                match String.indexOf({substr = marker}, body) {
                    case None => {
                        Behavior.verify("Admin newsletter console displays an unsubscribe token link", false);
                        ""
                    }
                    case Some(idx) => {
                        Behavior.verify("Admin newsletter console displays an unsubscribe token link", true);
                        let rest = String.drop(idx, body);
                        let endI = String.indexOf({substr = "<"}, rest) |> Option.getWithDefault(String.length(rest));
                        String.slice({start = 0}, {end = endI}, rest)
                    }
                }
            });

            Behavior.action("Shopper visits the unsubscribe token link and admin sees status cancelled", () -> {
                TestAssert.status(303, TestSession.get(unsubPath, app, shopper));
                let nlAdmin2 = TestSession.get("/admin/newsletter", app, admin);
                TestAssert.ok(nlAdmin2);
                TestAssert.bodyContains("cancelled", nlAdmin2)
            })
        })

    /// Storefront serves robots.txt and XML sitemap for search crawlers.
    @Test
    pub def testSeoCrawlersServeRobotsTxtAndSitemapXml(): Unit \ {IO, Assert} =
        E2EHarness.behavior("03 Content, Search & SEO", "Crawler", "03.07 Serve dynamic robots.txt and XML sitemap for search engine crawlers (builds on 01.04, 02.03, 02.08)", (_ctx, app) -> region rc {
            let bot = TestSession.make(rc);

            Behavior.action("Crawler fetches /robots.txt containing the Sitemap directive", () -> {
                let robots = TestSession.get("/robots.txt", app, bot);
                TestAssert.ok(robots);
                TestAssert.bodyContains("Sitemap:", robots)
            });

            Behavior.action("Crawler fetches /sitemap.xml listing product and collection URLs", () -> {
                let sm = TestSession.get("/sitemap.xml", app, bot);
                TestAssert.ok(sm);
                TestAssert.bodyContains("/products/pulse-usbc-dac-amp", sm);
                TestAssert.bodyContains("/collections/flagship-audio", sm)
            })
        })

    /// Product page embeds structured JSON-LD metadata and negotiates JSON via Accept header.
    @Test
    pub def testProductPageEmbedsJsonLdAndNegotiatesJsonAcceptHeader(): Unit \ {IO, Assert} =
        E2EHarness.behavior("03 Content, Search & SEO", "API Client", "03.08 Embed Product JSON-LD structured data and negotiate JSON via Accept header (builds on 02.03)", (_ctx, app) -> region rc {
            let client = TestSession.make(rc);

            Behavior.action("HTML product page embeds structured application/ld+json metadata", () -> {
                let htmlPdp = TestSession.get("/products/pulse-usbc-dac-amp", app, client);
                TestAssert.ok(htmlPdp);
                TestAssert.bodyContains("application/ld+json", htmlPdp)
            });

            Behavior.action("Requesting the product URL with Accept: application/json returns product JSON", () -> {
                let jsonReq = Request.make(Method.Get, "/products/pulse-usbc-dac-amp")
                    |> Request.withHeader("Accept", "application/json");
                let jsonPdp = TestSession.send(jsonReq, app, client);
                TestAssert.ok(jsonPdp);
                TestAssert.bodyContains("AUD-DAC-01", jsonPdp)
            })
        })
}
