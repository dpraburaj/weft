mod Tests.Api.AdminRestApi {
    use Assert.{assertEq, assertTrue}
    use Features.Api.AdminApiFeature
    use Features.Checkout.WebhookStore
    use Support.DbHarness
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use Support.Fixtures
    use weft::Weft.Behavior
    use weft::Weft.Body
    use weft::Weft.ContractFuzz
    use weft::Weft.Crypto
    use weft::Weft.Headers
    use weft::Weft.HttpClient
    use weft::Weft.JobQueue
    use weft::Weft.JobStore
    use weft::Weft.JobWorker
    use Util.Json
    use Util.Json.Json.{JBool, JObject, JString}
    use Util.Json.ToJson
    use weft::Weft.Mailer
    use weft::Weft.OpenApi
    use weft::Weft.Router
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    /// JWT issuance rejects non-admins (401), paginates products by keyset cursor, creates product & adjusts inventory.
    @Test
    pub def testAdminRestApiRequiresJwtToCreateProductsAndAdjustInventory(): Unit \ {IO, Assert} =
        E2EHarness.behavior("14 APIs & Webhooks", "API Client", "14.10 Authenticate via Admin JWT to paginate products, create items, and adjust stock (builds on 02.03, 02.09)", (_ctx, app) -> region rc {
            let api = TestSession.make(rc);

            Behavior.action("Reject non-admin token requests and unauthenticated product calls with 401", () -> {
                TestAssert.unauthorized(E2EHarness.postJson("/api/auth/token", "{\"email\":\"ada@example.com\",\"password\":\"tech123\"}", app, api));
                TestAssert.unauthorized(TestSession.get("/api/admin/v1/products", app, api))
            });

            let tok = Behavior.action("Mint an admin Bearer JWT via /api/auth/token", () -> {
                let tokRes = E2EHarness.postJson("/api/auth/token", "{\"email\":\"admin@weftelectronics.com\",\"password\":\"admin123\"}", app, api);
                TestAssert.ok(tokRes);
                let issued = TestAssert.jsonPathString("token", tokRes);
                Behavior.verify("Issued admin JWT token is non-empty", not String.isEmpty(issued));
                issued
            });

            Behavior.action("Paginate products using keyset cursor pagination", () -> {
                let p1 = E2EHarness.getBearer("/api/admin/v1/products?per_page=2", tok, app, api);
                TestAssert.ok(p1);
                TestAssert.bodyContains("AUD-DAC-01", p1);
                TestAssert.jsonPathEq("hasMore", JBool(true), p1);

                let p2 = E2EHarness.getBearer("/api/admin/v1/products?per_page=2&after=2", tok, app, api);
                TestAssert.ok(p2);
                TestAssert.bodyContains("\"id\":3", p2);
                TestAssert.jsonPathEq("hasMore", JBool(true), p2)
            });

            Behavior.action("Create a new catalog product and adjust variant inventory via Bearer JWT", () -> {
                let mkRes = E2EHarness.postBearer("/api/admin/v1/products", tok,
                    "{\"sku\":\"AUD-MIC-77\",\"name\":\"Studio USB-C Condenser Mic\",\"category\":\"audio\",\"description\":\"Cardioid USB-C broadcast condenser microphone.\",\"priceCents\":2150,\"stock\":18}",
                    app, api);
                TestAssert.created(mkRes);

                let adjRes = E2EHarness.postBearer("/api/admin/v1/variants/1/inventory", tok,
                    "{\"delta\":4,\"reason\":\"restock\"}", app, api);
                TestAssert.ok(adjRes)
            })
        })

    /// Fulfill an order, prevent duplicate fulfillment (409), and issue a partial refund via Admin REST API.
    @Test
    pub def testAdminRestApiFulfillsOrdersAndIssuesPartialRefund(): Unit \ {IO, Assert} =
        E2EHarness.behavior("14 APIs & Webhooks", "API Client", "14.11 Fulfill orders, prevent duplicate fulfillment with 409, and refund via Admin REST API (builds on 10.04, 10.10, 14.10)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let api = TestSession.make(rc);

            let (oid, tok) = Behavior.action("Customer places a card order and admin mints a Bearer JWT", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
                TestAssert.status(303, chk);
                let orderId = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

                let tokRes = E2EHarness.postJson("/api/auth/token", "{\"email\":\"admin@weftelectronics.com\",\"password\":\"admin123\"}", app, api);
                TestAssert.ok(tokRes);
                let issued = TestAssert.jsonPathString("token", tokRes);
                (orderId, issued)
            });

            Behavior.action("List orders and fulfill the order with DHL tracking", () -> {
                TestAssert.ok(E2EHarness.getBearer("/api/admin/v1/orders", tok, app, api));
                TestAssert.created(E2EHarness.postBearer("/api/admin/v1/orders/${oid}/fulfill", tok, "{\"carrier\":\"DHL\",\"trackingNumber\":\"DHL-555\"}", app, api))
            });

            Behavior.action("Attempt to fulfill the same order a second time and receive 409 Conflict", () -> {
                TestAssert.conflict(E2EHarness.postBearer("/api/admin/v1/orders/${oid}/fulfill", tok, "{\"carrier\":\"DHL\",\"trackingNumber\":\"DHL-555\"}", app, api))
            });

            Behavior.action("Issue a $5.00 partial refund against the order via REST API", () -> {
                TestAssert.created(E2EHarness.postBearer("/api/admin/v1/orders/${oid}/refund", tok, "{\"amountCents\":500,\"restockType\":\"no_restock\",\"reason\":\"API partial\"}", app, api))
            })
        })

    /// Fetch store analytics and subscribe an outgoing webhook over the JWT Admin REST API.
    @Test
    pub def testAdminRestApiFetchesAnalyticsAndCreatesWebhooks(): Unit \ {IO, Assert} =
        E2EHarness.behavior("14 APIs & Webhooks", "API Client", "14.12 Fetch revenue analytics and register webhook subscriptions via Admin REST API (builds on 12.01, 14.10)", (_ctx, app) -> region rc {
            let api = TestSession.make(rc);

            let tok = Behavior.action("Mint an admin Bearer JWT via /api/auth/token", () -> {
                let tokRes = E2EHarness.postJson("/api/auth/token", "{\"email\":\"admin@weftelectronics.com\",\"password\":\"admin123\"}", app, api);
                TestAssert.ok(tokRes);
                TestAssert.jsonPathString("token", tokRes)
            });

            Behavior.action("Fetch store revenue analytics via /api/admin/v1/analytics", () -> {
                TestAssert.ok(E2EHarness.getBearer("/api/admin/v1/analytics", tok, app, api))
            });

            Behavior.action("Create an outgoing orders/create webhook subscription", () -> {
                TestAssert.created(E2EHarness.postBearer("/api/admin/v1/webhooks", tok, "{\"topic\":\"orders/create\",\"targetUrl\":\"https://hooks.example.com/e2e\",\"secret\":\"whsec_e2e_12345\"}", app, api))
            })
        })

    /// Pure OpenAPI 3.0 derivation check and HMAC-SHA256 outgoing webhook job signature verification.
    @Test
    pub def testPureOpenApiDerivationAndHmacWebhookJobSignature(): Unit \ Assert = {
        let doc = Router.toOpenApi("Weft Commerce Admin API", "3.0.0", AdminApiFeature.routes("openapi-doc"));
        let docJson = Json.toCompactString(OpenApi.toJson(doc));
        assertTrue(String.contains({substr = "/api/admin/v1/products"}, docJson));
        assertTrue(String.contains({substr = "/api/admin/v1/orders/{id}/fulfill"}, docJson));

        let secret = "whsec_test_987654321";
        let bodyJson = JObject(Map#{"orderNumber" => JString("WE-HMAC-1")});
        let mockResp = HttpClient.makeResponse(200, Headers.empty(), Body.text("{\"received\":true}"));
        let reg = ShopApp.jobRegistry(Fixtures.testBaseUrl());
        let sentReqs = TestEffects.runStandard(1735689600000i64, 99i64, () ->
            run {
                JobStore.runPure(() ->
                    JobQueue.runWithStore(() -> {
                        let _ = JobQueue.dispatch("webhook.deliver", JObject(Map#{
                            "subscriptionId" => ToJson.toJson(1i64),
                            "topic"          => JString("orders/create"),
                            "targetUrl"      => JString("https://hooks.example.com/orders"),
                            "secret"         => JString(secret),
                            "body"           => bodyJson
                        }));
                        let (_, reqs) = HttpClient.runRecording(_ -> Ok(mockResp), () ->
                            Mailer.runPure(() -> JobWorker.drain(JobWorker.defaultConfig(), reg))
                        );
                        reqs
                    })
                )
            } with handler WebhookStore {
                def listWebhooks(k)                           = k(Nil)
                def createWebhook(_, _, _, k)                 = k(1i64)
                def toggleWebhook(_, k)                       = k(false)
                def deleteWebhook(_, k)                       = k(false)
                def listWebhookDeliveries(_, k)               = k(Nil)
                def recordWebhookDelivery(_, _, _, _, _, _, _, k) = k()
            }
        );
        assertEq(expected = 1, List.length(sentReqs));
        match sentReqs {
            case req :: _ =>
                let expectedSig = Crypto.hmacSha256Base64Url(secret, Json.toCompactString(bodyJson));
                assertEq(expected = Some(expectedSig), HttpClient.reqHeader("X-Weft-Hmac-Sha256", req))
            case Nil => Assert.fail("Expected webhook HTTP request")
        }
    }

    /// Generative & boundary contract fuzzing across all Admin API endpoints via `Weft.ContractFuzz` on real PostgreSQL.
    @Test
    pub def testAdminApiContractFuzzing(): Unit \ {IO, Assert} =
        DbHarness.withTestEnv((_db, app) -> region rc {
            let api = TestSession.make(rc);
            let tokRes = E2EHarness.postJson("/api/auth/token", "{\"email\":\"admin@weftelectronics.com\",\"password\":\"admin123\"}", app, api);
            TestAssert.ok(tokRes);
            let tok = TestAssert.jsonPathString("token", tokRes);

            let fuzzCfg = ContractFuzz.defaultConfig()
                |> ContractFuzz.withSeed(77i64)
                |> ContractFuzz.withSamples(3)
                |> ContractFuzz.withBearer(tok)
                |> ContractFuzz.withPathParam("id", "1");
            let summary = ContractFuzz.assertContracts(fuzzCfg, app, AdminApiFeature.protectedRoutes(Fixtures.testSecret()));
            assertTrue(ContractFuzz.passed(summary));
            assertEq(expected = 8, ContractFuzz.endpointsChecked(summary))
        })
}
