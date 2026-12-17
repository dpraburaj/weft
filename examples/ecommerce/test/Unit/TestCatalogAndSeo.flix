mod Unit.TestCatalogAndSeo {
    use Assert.{assertEq, assertTrue}
    use Support.PureHarness
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestSession

    @Test
    pub def testPureStorefrontFacetedFiltersCollectionsAndSeo(): Unit \ Assert = {
        let _ = PureHarness.runPureShop(app -> {
            region rc {
                let s = TestSession.make(rc);
                let home = TestSession.get("/", app, s);
                TestAssert.ok(home);
                TestAssert.bodyContains("Pulse USB-C DAC &amp; Headphone Amp", home);
                TestAssert.bodyContains("hx-headers", home);

                // Faceted filtering: min_price + max_price + in_stock + category
                let filtered = TestSession.hxGet("/products/grid?min_price=20&max_price=30&in_stock=1", app, s);
                TestAssert.ok(filtered);
                TestAssert.bodyContains("Pulse USB-C DAC &amp; Headphone Amp", filtered);
                TestAssert.bodyNotContains("Apex 75% CNC Mechanical Keyboard", filtered);

                // Collections & CMS
                let cols = TestSession.get("/collections", app, s);
                TestAssert.ok(cols);
                TestAssert.bodyContains("Flagship Audio", cols);

                let saleCol = TestSession.get("/collections/on-sale", app, s);
                TestAssert.ok(saleCol);
                TestAssert.bodyContains("Nova Studio In-Ear Monitors", saleCol);

                let story = TestSession.get("/pages/our-story", app, s);
                TestAssert.ok(story);
                TestAssert.status(404, TestSession.get("/pages/secret-draft", app, s));

                // SEO: robots.txt + sitemap.xml + JSON-LD Product structured data on PDP
                let robots = TestClient.get("/robots.txt", app);
                TestAssert.ok(robots);
                TestAssert.bodyContains("Sitemap: https://shop.example.com/sitemap.xml", robots);
                TestAssert.bodyContains("Disallow: /admin", robots);

                let sitemap = TestClient.get("/sitemap.xml", app);
                TestAssert.ok(sitemap);
                TestAssert.bodyContains("https://shop.example.com/products/pulse-usbc-dac-amp", sitemap);
                TestAssert.bodyContains("https://shop.example.com/collections/flagship-audio", sitemap);
                TestAssert.bodyContains("https://shop.example.com/pages/our-story", sitemap);
                TestAssert.bodyNotContains("secret-draft", sitemap);

                let pdp = TestSession.get("/products/pulse-usbc-dac-amp", app, s);
                TestAssert.ok(pdp);
                TestAssert.bodyContains("application/ld+json", pdp);
                TestAssert.bodyContains("https://schema.org/InStock", pdp);
                TestAssert.bodyContains("You may also like", pdp)
            }
        });
        ()
    }

    @Test
    pub def testPureVariantPickerAcceptNegotiationReviewsAndApi(): Unit \ Assert = {
        let _ = PureHarness.runPureShop(app -> {
            region rc {
                let s = TestSession.make(rc);
                let _ = TestSession.get("/products/pulse-usbc-dac-amp", app, s);

                // HTMX variant switch
                let rVar = TestSession.hxGet("/products/pulse-usbc-dac-amp/variant?variant_id=2", app, s);
                TestAssert.ok(rVar);
                TestAssert.bodyContains("Pro 2m Studio Kit", rVar);
                TestAssert.bodyContains("$72.00", rVar);
                TestAssert.header("HX-Replace-Url", "/products/pulse-usbc-dac-amp?variant=2", rVar);

                // RFC 9110 Accept JSON negotiation on PDP
                let jsonPdp = TestClient.send(
                    Request.make(Method.Get, "/products/pulse-usbc-dac-amp")
                        |> Request.withHeader("Accept", "application/json"),
                    app
                );
                TestAssert.ok(jsonPdp);
                TestAssert.bodyContains("AUD-DAC-01-PRO", jsonPdp);

                // FormView review validation (422) and HTMX publish (200)
                let rBad = TestSession.hxPostFormWithCsrf("/products/pulse-usbc-dac-amp/reviews",
                    ("author_name", "A") :: ("rating", "5") :: ("title", "Hi") :: ("body", "short") :: Nil, app, s);
                TestAssert.status(422, rBad);

                let rOk = TestSession.hxPostFormWithCsrf("/products/pulse-usbc-dac-amp/reviews",
                    ("author_name", "Grace Hopper") :: ("rating", "5") :: ("title", "Crisp jasmine finish") :: ("body", "Zero bitterness and bright florals.") :: Nil, app, s);
                TestAssert.ok(rOk);
                TestAssert.bodyContains("Crisp jasmine finish", rOk);
                TestAssert.header("HX-Trigger", "review:created", rOk);

                // Storefront JSON + SSE + Gzip + Static Range
                let sse = TestClient.get("/api/events/catalog", app);
                TestAssert.ok(sse);
                TestAssert.bodyContains("event: catalog.summary", sse);

                let css = TestClient.get("/static/styles.css", app);
                TestAssert.ok(css);
                let etag = Option.getWithDefault("", Response.header("ETag", css));
                assertTrue(not String.isEmpty(etag));
                let r304 = TestClient.send(Request.make(Method.Get, "/static/styles.css") |> Request.withHeader("If-None-Match", etag), app);
                assertEq(expected = 304, Response.statusCode(r304))
            }
        });
        ()
    }

}
