mod Tests.Api.AdminRestApi {
    use Assert.{assertEq, assertTrue}
    use Features.Api.AdminApiFeature
    use Features.Checkout.WebhookStore
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use Support.Fixtures
    use weft::Weft.Body
    use weft::Weft.ClientRequest
    use weft::Weft.ClientResponse
    use weft::Weft.Crypto
    use weft::Weft.Endpoint
    use weft::Weft.Headers
    use weft::Weft.HttpClient
    use weft::Weft.JobQueue
    use weft::Weft.JobStore
    use weft::Weft.JobWorker
    use weft::Weft.Json
    use weft::Weft.Mailer
    use weft::Weft.OpenApi
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession
    use weft::Weft.WorkerConfig

    /// JWT issuance rejects non-admins (401), paginates products by keyset cursor, creates product & adjusts inventory.
    @Test
    pub def testAdminRestApiRequiresJwtToCreateProductsAndAdjustInventory(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "API Client", "Admin REST API requires JWT to create products and adjust inventory", (_ctx, app) -> region rc {
            let api = TestSession.make(rc);
            TestAssert.status(401, E2EHarness.postJson("/api/auth/token", "{\"email\":\"ada@example.com\",\"password\":\"tech123\"}", app, api));
            TestAssert.status(401, TestSession.get("/api/admin/v1/products", app, api));

            let tokRes = E2EHarness.postJson("/api/auth/token", "{\"email\":\"admin@weftelectronics.com\",\"password\":\"admin123\"}", app, api);
            TestAssert.ok(tokRes);
            let tok = match Json.parse(Response.body(tokRes)) {
                case Ok(j) => match Json.getField("token", j) { case Some(Json.JString(s)) => s case _ => "" }
                case Err(_) => ""
            };
            assertTrue(not String.isEmpty(tok));

            let p1 = E2EHarness.getBearer("/api/admin/v1/products?per_page=2", tok, app, api);
            TestAssert.ok(p1);
            TestAssert.bodyContains("AUD-DAC-01", p1);
            TestAssert.bodyContains("\"has_more\":true", p1);

            let p2 = E2EHarness.getBearer("/api/admin/v1/products?per_page=2&after=2", tok, app, api);
            TestAssert.ok(p2);
            TestAssert.bodyContains("\"id\":3", p2);
            TestAssert.bodyContains("\"has_more\":true", p2);

            let mkRes = E2EHarness.postBearer("/api/admin/v1/products", tok,
                "{\"sku\":\"AUD-MIC-77\",\"name\":\"Studio USB-C Condenser Mic\",\"category\":\"audio\",\"description\":\"Cardioid USB-C broadcast condenser microphone.\",\"priceCents\":2150,\"stock\":18}",
                app, api);
            TestAssert.status(201, mkRes);

            let adjRes = E2EHarness.postBearer("/api/admin/v1/variants/1/inventory", tok,
                "{\"delta\":4,\"reason\":\"restock\"}", app, api);
            TestAssert.ok(adjRes)
        })

    /// Fulfill, prevent double-fulfill (409), partial refund, analytics, and outgoing webhook over JWT Admin REST API.
    @Test
    pub def testAdminRestApiFulfillsRefundsFetchesAnalyticsAndCreatesWebhooks(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "API Client", "Admin REST API fulfills refunds fetches analytics and creates webhooks", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let api = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
            let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
            TestAssert.status(303, chk);
            let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

            let tokRes = E2EHarness.postJson("/api/auth/token", "{\"email\":\"admin@weftelectronics.com\",\"password\":\"admin123\"}", app, api);
            let tok = match Json.parse(Response.body(tokRes)) {
                case Ok(j) => match Json.getField("token", j) { case Some(Json.JString(s)) => s case _ => "" }
                case Err(_) => ""
            };

            TestAssert.status(200, E2EHarness.getBearer("/api/admin/v1/orders", tok, app, api));
            TestAssert.status(201, E2EHarness.postBearer("/api/admin/v1/orders/${oid}/fulfill", tok, "{\"carrier\":\"DHL\",\"trackingNumber\":\"DHL-555\"}", app, api));
            TestAssert.status(409, E2EHarness.postBearer("/api/admin/v1/orders/${oid}/fulfill", tok, "{\"carrier\":\"DHL\",\"trackingNumber\":\"DHL-555\"}", app, api));
            TestAssert.status(201, E2EHarness.postBearer("/api/admin/v1/orders/${oid}/refund", tok, "{\"amountCents\":500,\"restockType\":\"no_restock\",\"reason\":\"API partial\"}", app, api));
            TestAssert.status(200, E2EHarness.getBearer("/api/admin/v1/analytics", tok, app, api));
            TestAssert.status(201, E2EHarness.postBearer("/api/admin/v1/webhooks", tok, "{\"topic\":\"orders/create\",\"targetUrl\":\"https://hooks.example.com/e2e\",\"secret\":\"whsec_e2e_12345\"}", app, api))
        })

    /// Pure OpenAPI 3.0 derivation check and HMAC-SHA256 outgoing webhook job signature verification.
    @Test
    pub def testPureOpenApiDerivationAndHmacWebhookJobSignature(): Unit \ Assert = {
        let doc = Endpoint.toOpenApi("Weft Commerce Admin API", "3.0.0", AdminApiFeature.adminEndpointMetas());
        let docJson = Json.encode(OpenApi.toJson(doc));
        assertTrue(String.contains({substr = "/api/admin/v1/products"}, docJson));
        assertTrue(String.contains({substr = "/api/admin/v1/orders/{id}/fulfill"}, docJson));

        let secret = "whsec_test_987654321";
        let bodyJson = Json.obj(("orderNumber", Json.str("WE-HMAC-1")) :: Nil);
        let mockResp = ClientResponse.make(200, Headers.empty(), Body.text("{\"received\":true}"));
        let reg = ShopApp.jobRegistry(Fixtures.testBaseUrl());
        let sentReqs = TestEffects.runStandard(1735689600000i64, 99i64, () ->
            WebhookStore.runPure(() ->
                JobStore.runPure(() ->
                    JobQueue.runWithStore(() -> {
                        let _ = JobQueue.dispatch("webhook.deliver", Json.obj(
                            ("subscriptionId", Json.int64(1i64)) ::
                            ("topic", Json.str("orders/create")) ::
                            ("targetUrl", Json.str("https://hooks.example.com/orders")) ::
                            ("secret", Json.str(secret)) ::
                            ("body", bodyJson) ::
                            Nil
                        ));
                        let (_, reqs) = HttpClient.runRecording(_ -> Ok(mockResp), () ->
                            Mailer.runPure(() -> JobWorker.drain(WorkerConfig.default(), reg))
                        );
                        reqs
                    })
                )
            )
        );
        assertEq(expected = 1, List.length(sentReqs));
        match sentReqs {
            case req :: _ =>
                let expectedSig = Crypto.hmacSha256Base64Url(secret, Json.encode(bodyJson));
                assertEq(expected = Some(expectedSig), ClientRequest.header("X-Weft-Hmac-Sha256", req))
            case Nil => Assert.fail("Expected webhook HTTP request")
        }
    }
}
