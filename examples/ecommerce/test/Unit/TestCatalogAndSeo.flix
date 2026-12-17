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
                TestAssert.bodyContains("Ethiopia Yirgacheffe Washed", home);
                TestAssert.bodyContains("hx-headers", home);

                // Faceted filtering: min_price + max_price + in_stock + category
                let filtered = TestSession.hxGet("/products/grid?min_price=20&max_price=30&in_stock=1", app, s);
                TestAssert.ok(filtered);
                TestAssert.bodyContains("Ethiopia Yirgacheffe Washed", filtered);
                TestAssert.bodyNotContains("Precision 64mm Flat Burr Grinder", filtered);

                // Collections & CMS
                let cols = TestSession.get("/collections", app, s);
                TestAssert.ok(cols);
                TestAssert.bodyContains("Single-Origin Lots", cols);

                let saleCol = TestSession.get("/collections/on-sale", app, s);
                TestAssert.ok(saleCol);
                TestAssert.bodyContains("Colombia Huila Pink Bourbon", saleCol);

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
                TestAssert.bodyContains("https://shop.example.com/products/ethiopia-yirgacheffe", sitemap);
                TestAssert.bodyContains("https://shop.example.com/collections/single-origin", sitemap);
                TestAssert.bodyContains("https://shop.example.com/pages/our-story", sitemap);
                TestAssert.bodyNotContains("secret-draft", sitemap);

                let pdp = TestSession.get("/products/ethiopia-yirgacheffe", app, s);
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
                let _ = TestSession.get("/products/ethiopia-yirgacheffe", app, s);

                // HTMX variant switch
                let rVar = TestSession.hxGet("/products/ethiopia-yirgacheffe/variant?variant_id=2", app, s);
                TestAssert.ok(rVar);
                TestAssert.bodyContains("1kg / Whole Bean", rVar);
                TestAssert.bodyContains("$72.00", rVar);
                TestAssert.header("HX-Replace-Url", "/products/ethiopia-yirgacheffe?variant=2", rVar);

                // RFC 9110 Accept JSON negotiation on PDP
                let jsonPdp = TestClient.send(
                    Request.make(Method.Get, "/products/ethiopia-yirgacheffe")
                        |> Request.withHeader("Accept", "application/json"),
                    app
                );
                TestAssert.ok(jsonPdp);
                TestAssert.bodyContains("COF-ETH-01-1KG", jsonPdp);

                // FormView review validation (422) and HTMX publish (200)
                let rBad = TestSession.hxPostFormWithCsrf("/products/ethiopia-yirgacheffe/reviews",
                    ("author_name", "A") :: ("rating", "5") :: ("title", "Hi") :: ("body", "short") :: Nil, app, s);
                TestAssert.status(422, rBad);

                let rOk = TestSession.hxPostFormWithCsrf("/products/ethiopia-yirgacheffe/reviews",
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
