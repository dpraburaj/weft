mod Tests.Admin.SystemAndDbHealth {
    use Assert.{assertEq, assertTrue}
    use Shared.TableCodecs
    use Support.DbHarness
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use Time.Clock
    use weft::Weft.Behavior
    use weft::Weft.Cache
    use weft::Weft.Db.Postgres
    use weft::Weft.DbError
    use weft::Weft.DbTest
    use weft::Weft.Email
    use weft::Weft.Health
    use weft::Weft.HttpClient
    use weft::Weft.JobStore
    use weft::Weft.RateLimiter
    use weft::Weft.Response
    use weft::Weft.Scheduler
    use weft::Weft.ScheduleStore
    use weft::Weft.SessionStore
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestSession

    /// Flush storefront cache, reindex a single indexer, and reindex all indexers.
    @Test
    pub def testAdminFlushesStorefrontCacheAndReindexesCatalogIndexers(): Unit \ {IO, Assert} =
        E2EHarness.behavior("12 Analytics & Operations", "Admin", "12.04 Flush storefront cache and run targeted or full catalog reindexing (builds on 02.03)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Sign in as admin and inspect registered catalog indexers", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let sysPg = TestSession.get("/admin/system", app, admin);
                TestAssert.ok(sysPg);
                TestAssert.bodyContains("catalog_product_price", sysPg);
                TestAssert.bodyContains("inventory_stock_ledger", sysPg)
            });

            Behavior.action("Flush the storefront cache", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/system/cache/flush", Nil, app, admin))
            });

            Behavior.action("Reindex the catalog price indexer and trigger a full reindex", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/system/reindex/catalog_product_price", Nil, app, admin));
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/system/reindex-all", Nil, app, admin))
            });

            Behavior.action("Reload system operations and confirm reindex completion message", () -> {
                let sysAfter = TestSession.get("/admin/system", app, admin);
                TestAssert.ok(sysAfter);
                TestAssert.bodyContains("Successfully reindexed", sysAfter)
            })
        })

    /// Observability liveness probe and Prometheus metrics endpoint respond OK.
    @Test
    pub def testHealthzAndPrometheusMetricsRespondOk(): Unit \ {IO, Assert} =
        E2EHarness.behavior("12 Analytics & Operations", "Operator", "12.05 Monitor /healthz liveness probe and Prometheus /metrics counters", (_ctx, app) -> region rc {
            let client = TestSession.make(rc);

            Behavior.action("Check liveness probe at /healthz", () -> {
                TestAssert.ok(TestSession.get("/healthz", app, client))
            });

            Behavior.action("Scrape /metrics and confirm HTTP request counter is exported", () -> {
                let met = TestSession.get("/metrics", app, client);
                TestAssert.ok(met);
                TestAssert.bodyContains("weft_http_requests_total", met)
            })
        })

    /// Public storefront JSON API lists catalog products and collections.
    @Test
    pub def testPublicStorefrontJsonApiListsProductsAndCollections(): Unit \ {IO, Assert} =
        E2EHarness.behavior("14 APIs & Webhooks", "API Client", "14.01 Fetch public storefront products and collections via JSON REST API (builds on 02.03, 02.08)", (_ctx, app) -> region rc {
            let client = TestSession.make(rc);

            Behavior.action("Fetch public product catalog JSON from /api/products", () -> {
                let prods = TestSession.get("/api/products", app, client);
                TestAssert.ok(prods);
                TestAssert.bodyContains("AUD-DAC-01", prods)
            });

            Behavior.action("Fetch public collections JSON from /api/collections", () -> {
                TestAssert.ok(TestSession.get("/api/collections", app, client))
            })
        })

    /// Catalog Server-Sent Events stream emits catalog summary updates.
    @Test
    pub def testCatalogSseStreamEmitsSummaryEvent(): Unit \ {IO, Assert} =
        E2EHarness.behavior("14 APIs & Webhooks", "API Client", "14.02 Stream live catalog summary events over Server-Sent Events (builds on 02.03)", (_ctx, app) -> region rc {
            let client = TestSession.make(rc);

            Behavior.action("Connect to /api/events/catalog and confirm catalog.summary SSE event", () -> {
                let sse = TestSession.get("/api/events/catalog", app, client);
                TestAssert.ok(sse);
                TestAssert.bodyContains("event: catalog.summary", sse)
            })
        })

    /// Verifies that all 58 live PostgreSQL tables match their declared TableDefs & TableCodecs with zero drift and zero uncovered tables.
    @Test
    pub def testLivePostgresSchemaMatchesAllTableCodecs(): Unit \ {IO, Assert} =
        DbHarness.withTestEnv((db, _app) -> {
            let checkRes = run {
                DbTest.assertSchemaStrict(TableCodecs.allTableDefs())
            } with Postgres.runWith(db)
              with DbError.runToResult;
            match checkRes {
                case Ok(())        => ()
                case Err((_, msg)) => Assert.fail("Schema verification DB error: ${msg}")
            }
        })

    /// Pooled PostgreSQL runtime probes (/health, /readyz drain 503), maintenance scheduler, and outbox email/webhook worker.
    @Test
    pub def testPooledPostgresHealthDrainSchedulerOutboxAndPasswordResetEmail(): Unit \ {IO, Assert} =
        DbHarness.withPooledTestEnvDrain((db, drainState, app) -> {
            // 1. /healthz, /health, /readyz -> 200; DrainState flips /readyz -> 503
            TestAssert.ok(TestClient.get("/healthz", app));
            let h = TestClient.get("/health", app);
            TestAssert.ok(h);
            TestAssert.bodyContains("postgres", h);
            TestAssert.ok(TestClient.get("/readyz", app));

            Health.markDraining(drainState);
            assertEq(expected = 503, Response.statusCode(TestClient.get("/readyz", app)));

            // 2. Maintenance scheduler runs all 4 periodic tasks cleanly on pooled PostgreSQL
            let sched = ShopApp.maintenanceScheduler();
            let tickRes = run {
                Scheduler.tick(sched)
            } with ScheduleStore.runWithDb
              with SessionStore.runWithDb
              with Cache.runWithDb
              with RateLimiter.runWithDb
              with JobStore.runWithDb
              with Postgres.runWith(db)
              with DbError.runToResult
              with Clock.runWithIO
              with Logger.runWithIO;
            match tickRes {
                case Ok(ran) => assertEq(expected = 4, List.length(ran))
                case Err((_, msg)) => Assert.fail("Scheduler failed: ${msg}")
            };

            // 3. Outbox email & signed webhook delivery + full password reset link roundtrip
            region rc {
                let admin = TestSession.make(rc);
                let _ = DbHarness.loginAs("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/webhooks", app, admin);
                let _ = TestSession.postFormWithCsrf("/admin/webhooks",
                    ("topic", "orders/create") ::
                    ("target_url", "https://erp.example.com/hooks/orders") ::
                    ("secret", "whsec_live_test_12345") :: Nil, app, admin);

                let ada = TestSession.make(rc);
                let _ = DbHarness.loginAs("ada@example.com", "tech123", app, ada);
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
                TestAssert.status(303, chk);
                let (ordEmails, whReqs) = DbHarness.drainJobsWithHttp(db);
                assertEq(expected = 1, List.length(ordEmails));
                assertEq(expected = 1, List.length(whReqs));
                match (ordEmails, whReqs) {
                    case (e :: _, r :: _) =>
                        assertTrue(String.contains({substr = "Confirmed"}, Email.subject(e)));
                        assertTrue(Option.nonEmpty(HttpClient.reqHeader("X-Weft-Hmac-Sha256", r)))
                    case _ => Assert.fail("Expected confirmation email and signed webhook")
                };

                let s = TestSession.make(rc);
                let _ = TestSession.get("/forgot-password", app, s);
                TestAssert.status(303, TestSession.postFormWithCsrf("/forgot-password", ("email", "ada@example.com") :: Nil, app, s));
                let resetEmails = DbHarness.drainJobs(db);
                assertEq(expected = 1, List.length(resetEmails));
                let resetLink = match resetEmails {
                    case e :: _ =>
                        let txt = Option.getWithDefault("", Email.textBody(e));
                        match List.last(String.splitOn({substr = "/reset-password/"}, txt)) {
                            case Some(tok) => "/reset-password/${String.trim(tok)}"
                            case None      => ""
                        }
                    case Nil => ""
                };
                assertTrue(String.startsWith({prefix = "/reset-password/"}, resetLink));

                TestAssert.ok(TestSession.get(resetLink, app, s));
                TestAssert.status(303, TestSession.postFormWithCsrf(resetLink, ("password", "newtech999") :: Nil, app, s));
                TestAssert.status(422, DbHarness.loginAs("ada@example.com", "tech123", app, s));
                TestAssert.status(303, DbHarness.loginAs("ada@example.com", "newtech999", app, s))
            }
        })
}
