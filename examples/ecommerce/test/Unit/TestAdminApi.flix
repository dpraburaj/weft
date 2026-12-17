mod Unit.TestAdminApi {
    use Assert.{assertEq, assertTrue}
    use Features.Api.AdminApiFeature
    use Features.Checkout.WebhookStore
    use Shared.Domain.{Order, OrderItem}
    use Support.Fixtures
    use Support.PureHarness
    use weft::Weft.Body
    use weft::Weft.ClientRequest
    use weft::Weft.ClientResponse
    use weft::Weft.Crypto
    use weft::Weft.Endpoint
    use weft::Weft.Headers
    use weft::Weft.HttpClient
    use weft::Weft.Job
    use weft::Weft.JobQueue
    use weft::Weft.JobStore
    use weft::Weft.JobWorker
    use weft::Weft.Json
    use weft::Weft.Mailer
    use weft::Weft.Method
    use weft::Weft.OpenApi
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Status
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestEffects
    use weft::Weft.WorkerConfig

    @Test
    pub def testPureJwtTokenIssuanceGuardsAndKeysetPagination(): Unit \ Assert = {
        let seedOrder: Order = {
            id = 1i64, orderNumber = "WE-SEED-1", userId = Some(1i64), customerEmail = "ada@example.com",
            accessToken = "tok-seed-1", idempotencyKey = None, paymentMethod = "card", currencyCode = "USD",
            shippingName = "Ada", address = "12 Engine Way", city = "Portland", stateRegion = "OR",
            postalCode = "97209", country = "United States", shippingMethod = "standard",
            promoCode = None, giftCardCode = None, subtotalCents = 4400i64, discountCents = 0i64,
            shippingCents = 800i64, taxCents = 0i64, giftCardCents = 0i64, totalCents = 5200i64,
            refundedCents = 0i64, status = "paid", financialStatus = "paid",
            fulfillmentStatus = "unfulfilled", customerNote = "", internalNote = "", createdAt = "2026-01-01"
        };
        let seedItem: OrderItem = {
            id = 1i64, orderId = 1i64, productId = 1i64, variantId = 1i64,
            variantTitle = "USB-C / Matte Black", sku = "AUD-DAC-01",
            productName = "Pulse USB-C DAC & Headphone Amp", unitCents = 2200i64,
            quantity = 2, fulfilledQuantity = 0, refundedQuantity = 0, lineTotalCents = 4400i64
        };
        let _ = PureHarness.runPureShopWithOrders(seedOrder :: Nil, seedItem :: Nil, app -> {
            // Unauthenticated Admin API request rejected (401)
            TestAssert.status(401, TestClient.get("/api/admin/v1/products", app));

            // Customer cannot mint Admin JWT (401)
            let custTokRes = TestClient.send(
                Request.make(Method.Post, "/api/auth/token")
                    |> Request.withHeader("Content-Type", "application/json")
                    |> Request.withBody("{\"email\":\"ada@example.com\",\"password\":\"tech123\"}"),
                app
            );
            TestAssert.status(401, custTokRes);

            // Admin mints HS256 JWT (200)
            let adminTokRes = TestClient.send(
                Request.make(Method.Post, "/api/auth/token")
                    |> Request.withHeader("Content-Type", "application/json")
                    |> Request.withBody("{\"email\":\"admin@weftelectronics.com\",\"password\":\"admin123\"}"),
                app
            );
            TestAssert.ok(adminTokRes);
            let tok = match Json.parse(Response.body(adminTokRes)) {
                case Ok(j) => match Json.getField("token", j) { case Some(Json.JString(s)) => s case _ => "" }
                case Err(_) => ""
            };
            assertTrue(String.length(tok) > 20);

            // Keyset cursor pagination across products
            let p1 = TestClient.send(
                Request.make(Method.Get, "/api/admin/v1/products?per_page=2")
                    |> Request.withHeader("Authorization", "Bearer ${tok}"),
                app
            );
            TestAssert.ok(p1);
            TestAssert.bodyContains("\"has_more\":true", p1);

            let p2 = TestClient.send(
                Request.make(Method.Get, "/api/admin/v1/products?per_page=2&after=2")
                    |> Request.withHeader("Authorization", "Bearer ${tok}"),
                app
            );
            TestAssert.ok(p2);
            TestAssert.bodyContains("Apex 75% CNC Mechanical Keyboard", p2);

            // Fulfill + partial refund via Admin API
            let fulRes = TestClient.send(
                Request.make(Method.Post, "/api/admin/v1/orders/1/fulfill")
                    |> Request.withHeader("Authorization", "Bearer ${tok}")
                    |> Request.withHeader("Content-Type", "application/json")
                    |> Request.withBody("{\"carrier\":\"UPS\",\"trackingNumber\":\"1ZAPI777\"}"),
                app
            );
            TestAssert.status(201, fulRes);

            let refRes = TestClient.send(
                Request.make(Method.Post, "/api/admin/v1/orders/1/refund")
                    |> Request.withHeader("Authorization", "Bearer ${tok}")
                    |> Request.withHeader("Content-Type", "application/json")
                    |> Request.withBody("{\"amountCents\":1200,\"restockType\":\"no_restock\",\"reason\":\"API courtesy\"}"),
                app
            );
            TestAssert.status(201, refRes);
            TestAssert.bodyContains("partially_refunded", refRes)
        });
        ()
    }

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
