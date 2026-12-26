mod Tests {
    use Features.Accounts
    use Features.AdminAndApi
    use Features.Catalog
    use Features.Checkout
    use Shared.Domain
    use Shared.Domain.{Product, User}
    use Shared.Schema
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use weft::Weft.Admin.Audit
    use weft::Weft.App
    use weft::Weft.Behavior
    use weft::Weft.BehaviorRunner
    use weft::Weft.BehaviorRunner.{Backend, DualRunner, RunContext}
    use weft::Weft.ContractFuzz
    use weft::Weft.Crypto
    use weft::Weft.Db
    use weft::Weft.Db.Sqlite
    use weft::Weft.DbError
    use weft::Weft.DbTest
    use weft::Weft.Env
    use weft::Weft.Health
    use weft::Weft.JobQueue
    use weft::Weft.JobStore
    use weft::Weft.JobWorker
    use weft::Weft.Migration
    use weft::Weft.Random
    use weft::Weft.RateLimiter
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.ScheduleStore
    use weft::Weft.SessionStore
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    def testSecret(): String = "test-only-weft-desk-secret-32-bytes!!"
    def testWebhookSecret(): String = "whsec_test_weft_desk"
    def fixedNowMs(): Int64 = 1735689600000i64

    def seedProducts(): List[Product] =
        { id = 1i64, slug = "cnc-macropad", title = "CNC Rotary Macropad", priceCents = 8000i64, stock = 10, active = true } ::
        { id = 2i64, slug = "usbc-dac-amp", title = "Studio USB-C DAC", priceCents = 5000i64, stock = 15, active = true } ::
        Nil

    def seededOwner(): User = {
        id           = 1i64,
        email        = "owner@weftdesk.dev",
        name         = "Ada Owner",
        passwordHash = Random.runDeterministic(7i64, () -> Crypto.hashPasswordWithIterations(1000, "admin1234")),
        role         = "admin"
    }

    // =========================================================================
    // Dual-Mode Pure <-> Real SQLite WAL Harness (Zero Docker Required!)
    // =========================================================================

    // ANCHOR: dual_mode_harness
    def makeRunner(withOwner: Bool): DualRunner = {
        let users = if (withOwner) seededOwner() :: Nil else Nil;
        let runPure = sc ->
            BehaviorRunner.bridgePureApp(
                serve -> {
                    let app = DeskApp.build(testSecret(), 1000);
                    let _ = TestEffects.runWebInfra(fixedNowMs(), 42i64, Map.empty(), () ->
                        run { serve(app) }
                            with Checkout.runPure
                            with Catalog.runPure(seedProducts())
                            with Accounts.runPure(users)
                            with Checkout.runSandboxGateway(testWebhookSecret())
                            with JobQueue.runWithStore
                            with JobStore.runPure
                    );
                    ()
                },
                fixedNowMs(),
                sc
            );

        let runReal = sc ->
            DbTest.withTempWalDb("weft-desk", 4, db -> {
                let initRes = run {
                    let _ = Migration.runAll(Schema.migrations(Db.dialect()));
                    SessionStore.initSchema();
                    RateLimiter.initSchema();
                    JobStore.initSchema();
                    ScheduleStore.initSchema();
                    Audit.initSchema();
                    LiveEdge.seedCatalogIfEmpty();
                    if (withOwner) {
                        let _ = Accounts.runWithDb(() -> {
                            let owner = seededOwner();
                            Accounts.UserStore.createUser(owner#email, owner#name, owner#passwordHash, owner#role)
                        });
                        ()
                    } else ()
                } with Sqlite.runWith(db)
                  with DbError.runToResult;

                match initRes {
                    case Err((_, msg)) => Assert.fail("SQLite WAL init failed: ${msg}")
                    case Ok(()) =>
                        let drain = Health.makeDrainState();
                        let ioApp = LiveEdge.wireSqliteApp(db, drain, testSecret(), testWebhookSecret(), 1000);
                        let ctx: RunContext = { backend = Backend.Real, nowMs = fixedNowMs() };
                        sc(ctx, ioApp)
                }
            });

        BehaviorRunner.make(runPure, runReal)
    }

    def behavior(
        area: String,
        persona: String,
        title: String,
        scenario: (RunContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        makeRunner(true) |> BehaviorRunner.record(area, persona, title, scenario)

    def behaviorFreshStore(
        area: String,
        persona: String,
        title: String,
        scenario: (RunContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        makeRunner(false) |> BehaviorRunner.record(area, persona, title, scenario)
    // ANCHOR_END: dual_mode_harness

    // =========================================================================
    // Numbered Product Walkthrough (01 -> 05)
    // =========================================================================

    @Test
    pub def test0101FirstRunSetupWizardInitializesAndLocks(): Unit \ {IO, Assert} =
        behaviorFreshStore(
            "01 Launch & Auth",
            "Admin",
            "01.01 Initialize a blank store via /setup and permanently lock the wizard",
            (_ctx, app) -> region rc {
                let s = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
                Behavior.action("Unconfigured store redirects / to /setup", () -> {
                    let home = TestSession.get("/", app, s);
                    TestAssert.redirectsTo("/setup", home)
                });
                Behavior.action("Owner completes /setup and lands on /admin/console", () -> {
                    let _ = TestSession.get("/setup", app, s);
                    let res = TestSession.postForm("/setup",
                        ("storeName", "Weft Studio") ::
                        ("email", "founder@weftdesk.dev") ::
                        ("password", "supersecret99") :: Nil,
                        app, s
                    );
                    TestAssert.redirectsTo("/admin/console", res)
                });
                Behavior.action("Re-submitting /setup is rejected with 403 Forbidden", () -> {
                    let replay = TestSession.postForm("/setup",
                        ("storeName", "Attacker") ::
                        ("email", "evil@example.com") ::
                        ("password", "supersecret99") :: Nil,
                        app, s
                    );
                    TestAssert.status(403, replay)
                })
            }
        )

    @Test
    pub def test0201HtmxCatalogSearchAndInline422FormValidation(): Unit \ {IO, Assert} =
        behavior(
            "02 Catalog & Discovery",
            "Admin",
            "02.01 Filter catalog via HTMX and validate new product form with inline 422 errors (builds on 01.01)",
            (_ctx, app) -> region rc {
                let shopper = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
                let admin = TestSession.make(rc) |> TestSession.withAutoCsrf(true);

                Behavior.action("Shopper filters catalog fragment via HX-Request", () -> {
                    let fragReq = Request.get("/?q=Macropad") |> Request.withHeader("HX-Request", "true");
                    let frag = TestSession.send(fragReq, app, shopper);
                    TestAssert.ok(frag);
                    TestAssert.bodyContainsText("CNC Rotary Macropad", frag);
                    TestAssert.bodyNotContains("Studio USB-C DAC", frag)
                });

                Behavior.action("Admin receives inline 422 validation errors on invalid product form", () -> {
                    let _ = TestSession.submitLoginForm("/login",
                        ("email", "owner@weftdesk.dev") :: ("password", "admin1234") :: Nil, app, admin);
                    let _ = TestSession.get("/admin/products/new", app, admin);
                    let bad = TestSession.postForm("/admin/products",
                        ("slug", "") :: ("title", "") :: ("priceCents", "10") :: ("stock", "5") :: Nil,
                        app, admin
                    );
                    TestAssert.status(422, bad)
                });

                Behavior.action("Admin publishes a valid product and shopper views its detail page", () -> {
                    let ok = TestSession.postForm("/admin/products",
                        ("slug", "desk-mat-wool") ::
                        ("title", "Merino Studio Desk Mat") ::
                        ("priceCents", "4500") ::
                        ("stock", "8") :: Nil,
                        app, admin
                    );
                    TestAssert.redirectsTo("/products/desk-mat-wool", ok);
                    let pdp = TestSession.get("/products/desk-mat-wool", app, shopper);
                    TestAssert.ok(pdp);
                    TestAssert.bodyContainsText("Merino Studio Desk Mat", pdp);
                    TestAssert.bodyContainsText("$45.00", pdp)
                })
            }
        )

    @Test
    pub def test0301VolumeAndPromoPricingThroughIdempotentCheckout(): Unit \ {IO, Assert} =
        behavior(
            "03 Cart & Checkout",
            "Shopper",
            "03.01 Stack volume and WELCOME10 discounts and complete idempotent checkout (builds on 02.01)",
            (_ctx, app) -> region rc {
                let s = TestSession.make(rc) |> TestSession.withAutoCsrf(true);

                Behavior.action("Add 3 units ($80 each -> 10% volume tier) and apply WELCOME10 (-10%)", () -> {
                    let _ = TestSession.get("/products/cnc-macropad", app, s);
                    let addRes = TestSession.postForm("/cart/add",
                        ("product_id", "1") :: ("quantity", "3") :: Nil, app, s);
                    TestAssert.redirectsTo("/cart", addRes);

                    let promoRes = TestSession.postForm("/cart/promo", ("code", "WELCOME10") :: Nil, app, s);
                    TestAssert.redirectsTo("/cart", promoRes);

                    let cart = TestSession.get("/cart", app, s);
                    TestAssert.ok(cart);
                    // 3 * $80 = $240.00 -> 10% volume ($216.00) -> 10% WELCOME10 ($194.40)
                    TestAssert.bodyContainsText("$194.40", cart)
                });

                Behavior.action("Complete checkout and verify replay with same idempotency_key returns existing order", () -> {
                    let chk1 = TestSession.postForm("/checkout",
                        ("email", "ada@example.com") ::
                        ("payment_token", "tok_visa_ok") ::
                        ("idempotency_key", "idem-order-1") :: Nil,
                        app, s
                    );
                    TestAssert.redirectsTo("/orders/1", chk1);

                    // Add again and replay identical idempotency key -> returns /orders/1 without double charge
                    let _ = TestSession.postForm("/cart/add", ("product_id", "1") :: ("quantity", "1") :: Nil, app, s);
                    let chk2 = TestSession.postForm("/checkout",
                        ("email", "ada@example.com") ::
                        ("payment_token", "tok_visa_ok") ::
                        ("idempotency_key", "idem-order-1") :: Nil,
                        app, s
                    );
                    TestAssert.redirectsTo("/orders/1", chk2)
                })
            }
        )

    @Test
    pub def test0302DeclinedCardRollsBackStockAndCsrfBlocksForgedPosts(): Unit \ {IO, Assert} =
        behavior(
            "03 Cart & Checkout",
            "Shopper",
            "03.02 Roll back stock atomically on declined card (422) and block stock overflow (409) & forged CSRF (403) (protects 03.01)",
            (_ctx, app) -> region rc {
                let raw = TestSession.make(rc);
                let s = TestSession.make(rc) |> TestSession.withAutoCsrf(true);

                Behavior.action("Forged POST without CSRF token is rejected with 403", () -> {
                    let forged = TestSession.postForm("/cart/add", ("product_id", "1") :: ("quantity", "1") :: Nil, app, raw);
                    TestAssert.status(403, forged)
                });

                Behavior.action("Requesting more than available stock returns 409 Conflict", () -> {
                    let _ = TestSession.get("/products/cnc-macropad", app, s);
                    let over = TestSession.postForm("/cart/add", ("product_id", "1") :: ("quantity", "15") :: Nil, app, s);
                    TestAssert.status(409, over)
                });

                Behavior.action("Declined card fails with 422 and rolls back all 10 units of stock", () -> {
                    let _ = TestSession.postForm("/cart/add", ("product_id", "1") :: ("quantity", "10") :: Nil, app, s);
                    let declined = TestSession.postForm("/checkout",
                        ("email", "ada@example.com") ::
                        ("payment_token", "tok_declined") :: Nil,
                        app, s
                    );
                    TestAssert.status(422, declined);

                    // All 10 units are still available because Db.transactionHttp rolled back!
                    let pdp = TestSession.get("/products/cnc-macropad", app, s);
                    TestAssert.bodyContainsText("Stock: 10", pdp)
                })
            }
        )

    @Test
    pub def test0401SignedWebhookReconcilesAuthorizedOrderAndRejectsTampering(): Unit \ {IO, Assert} =
        behavior(
            "04 Webhooks & Outbox",
            "API Client",
            "04.01 Reconcile authorized order via HMAC-signed webhook and reject bad signatures with 401 (builds on 03.01)",
            (_ctx, app) -> region rc {
                let s = TestSession.make(rc) |> TestSession.withAutoCsrf(true);

                Behavior.action("Place an authorize-only order awaiting async capture", () -> {
                    let _ = TestSession.get("/products/usbc-dac-amp", app, s);
                    let _ = TestSession.postForm("/cart/add", ("product_id", "2") :: ("quantity", "1") :: Nil, app, s);
                    let chk = TestSession.postForm("/checkout",
                        ("email", "ada@example.com") ::
                        ("payment_token", "tok_authorize_only") :: Nil,
                        app, s
                    );
                    TestAssert.redirectsTo("/orders/1", chk);
                    let rec = TestSession.get("/orders/1", app, s);
                    TestAssert.bodyContainsText("Payment: authorized", rec)
                });

                let payload = "{\"event\":\"payment.succeeded\",\"gatewayRef\":\"pay_cap_99\",\"orderId\":1}";

                Behavior.action("Tampered webhook signature is rejected with 401 Unauthorized", () -> {
                    let badReq = Request.post("/webhooks/payments")
                        |> Request.withHeader("Content-Type", "application/json")
                        |> Request.withHeader("X-Webhook-Signature", "deadbeef")
                        |> Request.withBody(payload);
                    TestAssert.status(401, TestSession.send(badReq, app, s))
                });

                Behavior.action("Valid HMAC-SHA256 webhook marks order paid", () -> {
                    let sig = Checkout.signWebhookPayload(testWebhookSecret(), payload);
                    let okReq = Request.post("/webhooks/payments")
                        |> Request.withHeader("Content-Type", "application/json")
                        |> Request.withHeader("X-Webhook-Signature", sig)
                        |> Request.withBody(payload);
                    let whRes = TestSession.send(okReq, app, s);
                    TestAssert.ok(whRes);

                    let rec = TestSession.get("/orders/1", app, s);
                    TestAssert.bodyContainsText("Payment: paid", rec)
                })
            }
        )

    @Test
    pub def test0501AdminConsoleAndJwtApiFulfillOrdersOverSharedEffects(): Unit \ {IO, Assert} =
        behavior(
            "05 Admin Console & API",
            "Admin",
            "05.01 Fulfill orders from Weft.Admin action modal and Bearer JWT REST API (builds on 01.01, 03.01)",
            (_ctx, app) -> region rc {
                let shopper = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
                let admin = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
                let api = TestSession.make(rc);

                Behavior.action("Shopper places two orders", () -> {
                    let _ = TestSession.get("/products/usbc-dac-amp", app, shopper);
                    let _ = TestSession.postForm("/cart/add", ("product_id", "2") :: ("quantity", "1") :: Nil, app, shopper);
                    TestAssert.redirectsTo("/orders/1", TestSession.postForm("/checkout", ("email", "a@example.com") :: ("payment_token", "tok_visa_ok") :: Nil, app, shopper));

                    let _ = TestSession.postForm("/cart/add", ("product_id", "2") :: ("quantity", "1") :: Nil, app, shopper);
                    TestAssert.redirectsTo("/orders/2", TestSession.postForm("/checkout", ("email", "b@example.com") :: ("payment_token", "tok_visa_ok") :: Nil, app, shopper))
                });

                Behavior.action("Admin signs in to /admin/console and fulfills order #1 via typed modal", () -> {
                    let _ = TestSession.submitLoginForm("/login",
                        ("email", "owner@weftdesk.dev") :: ("password", "admin1234") :: Nil, app, admin);
                    let modal = TestSession.get("/admin/console/orders/1/actions/fulfill", app, admin);
                    TestAssert.ok(modal);
                    TestAssert.bodyContainsText("Ship & Fulfill", modal);

                    let ship = TestSession.postForm("/admin/console/orders/1/actions/fulfill",
                        ("carrier", "DHL") :: ("trackingNumber", "DHL-101") :: Nil, app, admin);
                    TestAssert.redirectsTo("/admin/console/orders/1", ship)
                });

                Behavior.action("API client mints Bearer JWT, fulfills order #2, and gets 409 on duplicate fulfill", () -> {
                    TestAssert.status(401, TestSession.get("/api/admin/products", app, api));
                    let tokRes = TestSession.postJson("/api/auth/token",
                        JObject(Map#{"email" => JString("owner@weftdesk.dev"), "password" => JString("admin1234")}),
                        app, api
                    );
                    TestAssert.ok(tokRes);
                    let jwt = match Json.parse(Response.body(tokRes)) {
                        case Ok(j) => Result.getWithDefault("", FromJson.decodeAtKey("token", j))
                        case Err(_) => ""
                    };

                    let fulBody = "{\"carrier\":\"FedEx\",\"trackingNumber\":\"FX-202\"}";
                    let okFul = TestSession.postBearerJson("/api/admin/orders/2/fulfill", jwt, fulBody, app, api);
                    TestAssert.ok(okFul);
                    TestAssert.jsonPathEq("trackingNumber", JString("FedEx:FX-202"), okFul);

                    let dupFul = TestSession.postBearerJson("/api/admin/orders/2/fulfill", jwt, fulBody, app, api);
                    TestAssert.status(409, dupFul)
                })
            }
        )

    // =========================================================================
    // Pure Pricing, Strict Schema Drift, Outbox Drain & Generative ContractFuzz
    // =========================================================================

    @Test
    pub def testPurePricingAndProductionStartupValidation(): Unit \ Assert = {
        let summary = Domain.computeTotals(8000i64, 3, "welcome10");
        Assert.assertEq(expected = 24000i64, summary#subtotalCents);
        Assert.assertEq(expected = 4560i64, summary#discountCents);
        Assert.assertEq(expected = 19440i64, summary#totalCents);

        let prodBad = Env.runWithMap(Map#{"APP_ENV" => "production"}, LiveEdge.loadConfig);
        Assert.assertTrue(Result.isErr(prodBad));

        let prodOk = Env.runWithMap(Map#{
            "APP_ENV"        => "production",
            "SESSION_SECRET" => "prod-32-byte-high-entropy-secret-key!!"
        }, LiveEdge.loadConfig);
        Assert.assertTrue(Result.isOk(prodOk))
    }

    @Test
    pub def testStrictSqliteSchemaDriftAndTransactionalOutboxDrain(): Unit \ {IO, Assert} =
        DbTest.withTempWalDb("weft-desk-outbox", 2, db -> region rc {
            let schemaCheck = run {
                let _ = Migration.runAll(Schema.migrations(Db.dialect()));
                SessionStore.initSchema();
                RateLimiter.initSchema();
                JobStore.initSchema();
                ScheduleStore.initSchema();
                Audit.initSchema();
                LiveEdge.seedCatalogIfEmpty();
                DbTest.assertSchemaStrict(Schema.allTableDefs());
                DbTest.assertNoSpecDiff(Schema.allTableSpecs(), Nil)
            } with Sqlite.runWith(db)
              with DbError.runToResult;
            match schemaCheck {
                case Err((_, msg)) => Assert.fail("Schema check failed: ${msg}")
                case Ok(())        => ()
            };

            let ioApp = LiveEdge.wireSqliteApp(db, Health.makeDrainState(), testSecret(), testWebhookSecret(), 1000);
            let s = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
            let _ = TestSession.get("/setup", ioApp, s);
            let _ = TestSession.postForm("/setup",
                ("storeName", "Weft Desk") :: ("email", "owner@weftdesk.dev") :: ("password", "admin1234") :: Nil,
                ioApp, s);
            let _ = TestSession.get("/products/cnc-macropad", ioApp, s);
            let _ = TestSession.postForm("/cart/add", ("product_id", "1") :: ("quantity", "1") :: Nil, ioApp, s);
            let chk = TestSession.postForm("/checkout",
                ("email", "buyer@example.com") :: ("payment_token", "tok_visa_ok") :: Nil,
                ioApp, s);
            TestAssert.redirectsTo("/orders/1", chk);

            let reg = JobWorker.emptyRegistry()
                |> Checkout.registerJobs("https://erp.example.com/hooks/orders", "whsec_outbox_123");
            JobWorker.assertCoverage(Checkout.jobContracts(), reg);
            ContractFuzz.assertJobRegistryContracts(44i64, 8, reg);
            let (emails, webhookReqs) = DbTest.drainJobsRecording(db, reg);
            TestAssert.eq("Confirmation email sent from outbox", 1, List.length(emails));
            TestAssert.eq("Signed outgoing webhook sent from outbox", 1, List.length(webhookReqs));

            // Portal & OpenAPI endpoints render cleanly
            TestAssert.ok(TestClient.get("/_behaviors", ioApp));
            TestAssert.ok(TestClient.get("/_docs/openapi.json", ioApp))
        })

    @Test
    pub def testCodecLawsAndApiContractFuzzing(): Unit \ Assert = {
        ContractFuzz.assertCodecLawful(42i64, 25, Domain.productInputCodec());
        ContractFuzz.assertCodecLawful(43i64, 25, Domain.fulfillCodec());

        let apiRouter = AdminAndApi.apiRoutes(testSecret());
        let app = DeskApp.build(testSecret(), 1000);
        let jwt = AdminAndApi.mintAdminJwt(testSecret(), fixedNowMs(), 1i64, "owner@weftdesk.dev");
        let fuzzCfg = ContractFuzz.defaultConfig()
            |> ContractFuzz.withSamples(12)
            |> ContractFuzz.withBearer(jwt)
            |> ContractFuzz.withPathParam("id", "1");

        let _ = TestEffects.runWebInfra(fixedNowMs(), 99i64, Map.empty(), () -> {
            let pureApp = req ->
                run { app(req) }
                    with Checkout.runPure
                    with Catalog.runPure(seedProducts())
                    with Accounts.runPure(seededOwner() :: Nil)
                    with Checkout.runSandboxGateway(testWebhookSecret())
                    with JobQueue.runWithStore
                    with JobStore.runPure;
            let _ = ContractFuzz.assertContracts(fuzzCfg, pureApp, apiRouter);
            ()
        });
        ()
    }
}
