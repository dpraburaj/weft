mod Features.TestCatalog {
    use Assert.assertEq
    use Assert.assertTrue
    use Features.Catalog.CatalogFeature
    use Features.Catalog.CatalogStore
    use Shared.Domain.Product
    use Time.Clock
    use weft::Weft.Body
    use weft::Weft.Cache
    use weft::Weft.Compression
    use weft::Weft.Db.PoolStats
    use weft::Weft.Db.Sqlite
    use weft::Weft.DbError
    use weft::Weft.JobStore
    use weft::Weft.Json
    use weft::Weft.Middleware
    use weft::Weft.RateLimiter
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Scheduler
    use weft::Weft.ScheduleStore
    use weft::Weft.SessionStore
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    ///
    /// Demonstrates testing a feature's HTTP handlers with ZERO SQLite and ZERO `IO`
    /// by swapping `CatalogStore.runWithDb` for `CatalogStore.runPureReadOnly` + `Cache.runPure`.
    ///
    @Test
    pub def testCatalogApiWithPureStore(): Unit \ Assert = {
        let sample: Product = {
            id          = 99i64,
            sku         = "COF-PURE-01",
            slug        = "pure-geisha",
            name        = "Panama Geisha Pure",
            category    = "coffee",
            description = "Jasmine & bergamot tested with zero database I/O.",
            priceCents  = 4200i64,
            stock       = 5,
            hasImage    = false
        };
        let apiApp = CatalogFeature.apiRoutes() |> Router.toApp |> Middleware.errorJson;
        run {
            let okRes = apiApp(Request.get("/products/pure-geisha"));
            TestAssert.ok(okRes);
            TestAssert.bodyContains("COF-PURE-01", okRes);
            TestAssert.bodyContains("$42.00", okRes);

            // SSE catalog snapshot endpoint runs 100% purely too
            let sseRes = apiApp(Request.get("/events/catalog"));
            TestAssert.ok(sseRes);
            TestAssert.header("Content-Type", "text/event-stream; charset=utf-8", sseRes);
            TestAssert.bodyContains("event: catalog.summary", sseRes);
            TestAssert.bodyContains("COF-PURE-01", sseRes);

            let missRes = apiApp(Request.get("/products/missing"));
            TestAssert.notFound(missRes);
            TestAssert.contentTypeContains("application/json", missRes)
        } with CatalogStore.runPureReadOnly(sample :: Nil)
          with Cache.runPure
          with TestEffects.runFixedClock(1000i64)
    }

    @Test
    pub def testStaticAssetsRangeAndStorefrontHome(): Unit \ {IO, Assert} =
        TestHarness.withTestEnv((_, app) -> region rc {
            let browser = TestSession.make(rc);

            // Static CSS & SVG served with MIME + ETag + Accept-Ranges: bytes
            let cssRes = TestSession.get("/static/styles.css", app, browser);
            TestAssert.ok(cssRes);
            TestAssert.contentTypeContains("text/css", cssRes);
            let _ = TestAssert.headerPresent("ETag", cssRes);
            TestAssert.header("Accept-Ranges", "bytes", cssRes);

            // HTTP Range request on static asset -> 206 Partial Content
            let rangeRes = TestSession.send(
                Request.get("/static/styles.css") |> Request.withHeader("Range", "bytes=0-3"),
                app,
                browser
            );
            TestAssert.status(206, rangeRes);
            TestAssert.bodyEq("body", rangeRes);

            let svgRes = TestSession.get("/static/brand-mark.svg", app, browser);
            TestAssert.ok(svgRes);
            TestAssert.contentTypeContains("image/svg+xml", svgRes);

            // Home storefront renders SSR page with seeded catalog, HTMX, and CSRF meta tag
            let homeRes = TestSession.get("/", app, browser);
            TestAssert.ok(homeRes);
            TestAssert.bodyContains("Weft Roasters", homeRes);
            TestAssert.bodyContains("Ethiopia Yirgacheffe Washed", homeRes);
            TestAssert.bodyContains("Showing 6 of 10 products", homeRes);
            let _ = TestAssert.csrfToken(homeRes);
            ()
        })

    @Test
    pub def testHtmxProductGridFilteringSortingAndPagination(): Unit \ {IO, Assert} =
        TestHarness.withTestEnv((_, app) -> region rc {
            let browser = TestSession.make(rc);

            // Category filter partial
            let grindersRes = TestSession.hxGetQuery(
                "/products/grid",
                ("category", "grinders") :: ("sort", "price_asc") :: Nil,
                app,
                browser
            );
            TestAssert.ok(grindersRes);
            TestAssert.bodyNotContains("<!DOCTYPE html>", grindersRes);
            TestAssert.bodyContains("Field Stainless Hand Grinder", grindersRes);
            TestAssert.bodyContains("Precision 64mm Flat Burr Grinder", grindersRes);
            TestAssert.bodyNotContains("Ethiopia Yirgacheffe Washed", grindersRes);

            // Search query partial
            let searchRes = TestSession.hxGetQuery("/products/grid", ("q", "Decaf") :: Nil, app, browser);
            TestAssert.ok(searchRes);
            TestAssert.bodyContains("Colombia Sugarcane Decaf", searchRes);
            TestAssert.bodyContains("Showing 1 of 1 products", searchRes);

            // Page 2 pagination (10 products, 6 per page -> 4 on page 2)
            let page2Res = TestSession.hxGetQuery("/products/grid", ("page", "2") :: Nil, app, browser);
            TestAssert.ok(page2Res);
            TestAssert.bodyContains("Showing 4 of 10 products", page2Res)
        })

    @Test
    pub def testProductDetailGzipCompressionAndJsonCatalogApi(): Unit \ {IO, Assert} =
        TestHarness.withTestEnv((_, app) -> region rc {
            let browser = TestSession.make(rc);

            // Product detail SSR page + 404
            let detailRes = TestSession.get("/products/ethiopia-yirgacheffe", app, browser);
            TestAssert.ok(detailRes);
            TestAssert.bodyContains("COF-ETH-01", detailRes);

            TestAssert.notFound(TestSession.get("/products/nonexistent-slug", app, browser));

            // JSON catalog list API
            let apiListRes = TestSession.getQuery(
                "/api/products",
                ("category", "coffee") :: ("per_page", "2") :: Nil,
                app,
                browser
            );
            TestAssert.ok(apiListRes);
            TestAssert.contentTypeContains("application/json", apiListRes);
            TestAssert.jsonField("totalItems", Json.int64(4i64), apiListRes);
            TestAssert.jsonField("totalPages", Json.int(2), apiListRes);

            // Gzip compression on /api/products when Accept-Encoding: gzip is sent
            let gzRes = TestSession.send(
                Request.get("/api/products") |> Request.withHeader("Accept-Encoding", "gzip"),
                app,
                browser
            );
            TestAssert.ok(gzRes);
            TestAssert.header("Content-Encoding", "gzip", gzRes);
            TestAssert.header("Vary", "Accept-Encoding", gzRes);
            match Compression.gunzip(Response.bodyBytes(gzRes)) {
                case Ok(plain) => assertTrue(String.contains({substr = "Ethiopia Yirgacheffe"}, Body.utf8String(plain)))
                case Err(e)    => Assert.fail("Expected valid gzip payload: ${e}")
            };

            // JSON catalog 404 uses routeErrorJson
            let apiMissRes = TestSession.getJson("/api/products/does-not-exist", app, browser);
            TestAssert.notFound(apiMissRes);
            TestAssert.contentTypeContains("application/json", apiMissRes);
            TestAssert.bodyContains("not found", apiMissRes)
        })

    @Test
    pub def testPooledWalHealthEndpointCacheInvalidationAndScheduler(): Unit \ {IO, Assert} =
        TestHarness.withPooledWalTestEnv((db, app) -> region rc {
            let browser = TestSession.make(rc);

            // 1. WAL reader pool is active and exposed via GET /health
            match Sqlite.readerPoolStats(db) {
                case Some(st) => assertEq(expected = 4, PoolStats.maxConnections(st))
                case None     => Assert.fail("Expected WAL reader pool stats")
            };
            let healthRes = TestSession.getJson("/health", app, browser);
            TestAssert.ok(healthRes);
            TestAssert.jsonField("status", Json.str("ok"), healthRes);
            TestAssert.bodyContains("\"maxConnections\":4", healthRes);

            // 2. First GET /api/products populates Cache; admin stock update invalidates it!
            let api1 = TestSession.getQuery("/api/products", ("category", "coffee") :: ("per_page", "10") :: Nil, app, browser);
            TestAssert.bodyContains("\"stock\":24", api1);

            let admin = TestSession.make(rc);
            let _ = TestHarness.loginAs("admin@weftroasters.com", "admin123", app, admin);
            let _ = TestSession.get("/admin", app, admin);
            let _ = TestSession.hxPostWithCsrf("/admin/products/1/stock", ("stock", "77") :: Nil, app, admin);

            let api2 = TestSession.getQuery("/api/products", ("category", "coffee") :: ("per_page", "10") :: Nil, app, browser);
            TestAssert.bodyContains("\"stock\":77", api2);

            // 3. Maintenance scheduler executes all 4 periodic tasks cleanly against SQLite
            let sched = ShopApp.maintenanceScheduler();
            let tickRes = run {
                Scheduler.tick(sched)
            } with ScheduleStore.runWithDb
              with SessionStore.runWithDb
              with Cache.runWithDb
              with RateLimiter.runWithDb
              with JobStore.runWithDb
              with Sqlite.runWith(db)
              with DbError.runToResult
              with Clock.runWithIO
              with TestEffects.runSilentLogger;
            match tickRes {
                case Ok(ran) => assertEq(expected = 4, List.length(ran))
                case Err(_)  => Assert.fail("Expected maintenance scheduler tick to succeed")
            }
        })

}
