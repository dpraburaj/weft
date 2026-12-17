pub mod Specs.StorefrontAndApiSpecs {
    use Features.Api.AdminApiFeature
    use Shared.Domain.{Order, OrderItem}
    use Specs.SpecSupport
    use Support.DbHarness
    use Support.Fixtures
    use Support.PureHarness
    use weft::Weft.ContractRouter
    use weft::Weft.Json
    use weft::Weft.Jwt
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Spec
    use weft::Weft.Spec.JourneyReport
    use weft::Weft.TestSession

    pub def runners(): List[Unit -> Result[String, JourneyReport] \ IO] =
        storefrontSeoApiAndObservabilitySpec ::
        adminApiContractFuzzSpec ::
        Nil

    def storefrontSeoApiAndObservabilitySpec(): Result[String, JourneyReport] \ IO =
        SpecSupport.runShopJourney(
            "Storefront, SEO, Admin JWT API & Observability",
            "Storefront SSR, HTMX variants, collections, CMS, robots.txt & sitemap.xml, JSON/SSE API, HS256 JWT Admin API, and /metrics /healthz /readyz probes satisfy all contracts",
            "End-to-End Storefront, SEO, Admin JWT API & Observability Verification",
            (db, app) -> {
                Spec.tag("smoke");
                Spec.tag("api");
                region rc {
                    let client = TestSession.make(rc);
                    Spec.whenStep("Shopper browses storefront, HTMX grid, variant switcher, collections, CMS & SEO endpoints", client, () -> {
                        Spec.expectStatus("GET / homepage", 200, TestSession.get("/", app, client));
                        Spec.expectStatus("HTMX GET /products/grid", 200, TestSession.hxGet("/products/grid?category=coffee", app, client));
                        Spec.expectStatus("GET /products/:slug", 200, TestSession.get("/products/ethiopia-yirgacheffe", app, client));
                        Spec.expectStatus("HTMX GET /products/:slug/variant", 200, TestSession.hxGet("/products/ethiopia-yirgacheffe/variant?variant_id=2", app, client));
                        Spec.expectStatus("GET /collections", 200, TestSession.get("/collections", app, client));
                        Spec.expectStatus("GET /collections/:handle", 200, TestSession.get("/collections/single-origin", app, client));
                        Spec.expectStatus("GET /pages/:handle", 200, TestSession.get("/pages/our-story", app, client));
                        Spec.expectStatus("GET /robots.txt", 200, TestSession.get("/robots.txt", app, client));
                        Spec.expectStatus("GET /sitemap.xml", 200, TestSession.get("/sitemap.xml", app, client))
                    });

                    Spec.whenStep("Storefront API & Observability probes (/metrics, /healthz, /readyz) respond cleanly", client, () -> {
                        Spec.expectStatus("GET /api/products", 200, TestSession.get("/api/products", app, client));
                        Spec.expectStatus("GET /api/products/:slug (found)", 200, TestSession.get("/api/products/ethiopia-yirgacheffe", app, client));
                        Spec.expectStatus("GET /api/products/:slug (missing)", 404, TestSession.get("/api/products/does-not-exist", app, client));
                        Spec.expectStatus("GET /api/collections", 200, TestSession.get("/api/collections", app, client));
                        let sseRes = TestSession.get("/api/events/catalog", app, client);
                        Spec.expectStatus("GET /api/events/catalog SSE", 200, sseRes);
                        Spec.expectContains("SSE event frame", "event: catalog.summary", Response.body(sseRes));

                        Spec.expectStatus("GET /healthz", 200, TestSession.get("/healthz", app, client));
                        Spec.expectStatus("GET /readyz", 200, TestSession.get("/readyz", app, client));
                        let metRes = TestSession.get("/metrics", app, client);
                        Spec.expectStatus("GET /metrics Prometheus", 200, metRes);
                        Spec.expectContains("HTTP request counter", "weft_http_requests_total", Response.body(metRes))
                    });

                    // Seed 1 order so Admin JWT API can exercise fulfill + refund (201, 404, 409)
                    let ada = TestSession.make(rc);
                    let _ = DbHarness.loginAs("ada@example.com", "coffee123", app, ada);
                    let _ = TestSession.get("/", app, ada);
                    let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "1") :: Nil, app, ada);
                    let _ = TestSession.get("/checkout", app, ada);
                    let _ = TestSession.postFormWithCsrf("/checkout",
                        ("shipping_name", "Ada") :: ("address", "12 Engine Way") :: ("city", "Portland") ::
                        ("region", "OR") :: ("postal_code", "97209") :: ("country", "United States") :: Nil, app, ada);
                    let oid = DbHarness.latestOrderId(db);

                    Spec.whenStep("Admin API enforces JWT auth (401), validates payloads (400/422), issues HS256 token, and executes all v1 endpoints", client, () -> {
                        let badJson = Request.make(Method.Post, "/api/auth/token") |> Request.withHeader("Content-Type", "application/json") |> Request.withBody("{bad");
                        Spec.expectStatus("Unparseable JSON POST /api/auth/token rejected", 400, TestSession.send(badJson, app, client));

                        let invalidTok = Request.make(Method.Post, "/api/auth/token") |> Request.withHeader("Content-Type", "application/json") |> Request.withBody("{\"email\":\"bad\",\"password\":\"12\"}");
                        Spec.expectStatus("Malformed POST /api/auth/token rejected", 422, TestSession.send(invalidTok, app, client));

                        let badTok = Request.make(Method.Post, "/api/auth/token") |> Request.withHeader("Content-Type", "application/json") |> Request.withBody("{\"email\":\"ada@example.com\",\"password\":\"coffee123\"}");
                        Spec.expectStatus("Non-admin POST /api/auth/token rejected", 401, TestSession.send(badTok, app, client));

                        let okTok = Request.make(Method.Post, "/api/auth/token") |> Request.withHeader("Content-Type", "application/json") |> Request.withBody("{\"email\":\"admin@weftroasters.com\",\"password\":\"admin123\"}");
                        let tokRes = TestSession.send(okTok, app, client);
                        Spec.expectStatus("Admin POST /api/auth/token", 200, tokRes);
                        let tok = match Json.parse(Response.body(tokRes)) {
                            case Ok(j) => match Json.getField("token", j) { case Some(Json.JString(s)) => s case _ => "" }
                            case Err(_) => ""
                        };

                        let authGet = path -> TestSession.send(Request.make(Method.Get, path) |> Request.withHeader("Authorization", "Bearer ${tok}"), app, client);
                        let authPost = (path, bodyStr) -> TestSession.send(
                            Request.make(Method.Post, path) |> Request.withHeader("Authorization", "Bearer ${tok}")
                                |> Request.withHeader("Content-Type", "application/json") |> Request.withBody(bodyStr),
                            app, client
                        );

                        Spec.expectStatus("GET /api/admin/v1/products", 200, authGet("/api/admin/v1/products"));
                        Spec.expectStatus("POST /api/admin/v1/products", 201, authPost("/api/admin/v1/products",
                            "{\"sku\":\"COF-GUA-99\",\"name\":\"Guatemala Huehuetenango\",\"category\":\"coffee\",\"description\":\"Caramel apple and cocoa.\",\"priceCents\":2300,\"stock\":10}"));
                        Spec.expectStatus("POST /api/admin/v1/variants/1/inventory", 200, authPost("/api/admin/v1/variants/1/inventory", "{\"delta\":5,\"reason\":\"restock\"}"));
                        Spec.expectStatus("POST /api/admin/v1/variants/999/inventory missing", 404, authPost("/api/admin/v1/variants/999/inventory", "{\"delta\":5,\"reason\":\"restock\"}"));
                        Spec.expectStatus("GET /api/admin/v1/orders", 200, authGet("/api/admin/v1/orders"));
                        Spec.expectStatus("POST /api/admin/v1/orders/:id/fulfill", 201, authPost("/api/admin/v1/orders/${oid}/fulfill", "{\"carrier\":\"UPS\",\"trackingNumber\":\"1Z888999\"}"));
                        Spec.expectStatus("POST /api/admin/v1/orders/:id/fulfill duplicate", 409, authPost("/api/admin/v1/orders/${oid}/fulfill", "{\"carrier\":\"UPS\",\"trackingNumber\":\"1Z888999\"}"));
                        Spec.expectStatus("POST /api/admin/v1/orders/999/fulfill missing", 404, authPost("/api/admin/v1/orders/999/fulfill", "{\"carrier\":\"UPS\",\"trackingNumber\":\"1Z888999\"}"));
                        Spec.expectStatus("POST /api/admin/v1/orders/:id/refund", 201, authPost("/api/admin/v1/orders/${oid}/refund", "{\"amountCents\":1000,\"restockType\":\"no_restock\",\"reason\":\"Courtesy credit\"}"));
                        Spec.expectStatus("POST /api/admin/v1/orders/:id/refund over-limit", 409, authPost("/api/admin/v1/orders/${oid}/refund", "{\"amountCents\":99999,\"restockType\":\"no_restock\",\"reason\":\"Too high\"}"));
                        Spec.expectStatus("POST /api/admin/v1/orders/999/refund missing", 404, authPost("/api/admin/v1/orders/999/refund", "{\"amountCents\":500,\"restockType\":\"no_restock\",\"reason\":\"Missing\"}"));
                        Spec.expectStatus("GET /api/admin/v1/analytics", 200, authGet("/api/admin/v1/analytics"));
                        Spec.expectStatus("POST /api/admin/v1/webhooks", 201, authPost("/api/admin/v1/webhooks", "{\"topic\":\"orders/create\",\"targetUrl\":\"https://hooks.example.com/spec\",\"secret\":\"whsec_spec_12345\"}"))
                    })
                }
            }
        )

    def adminApiContractFuzzSpec(): Result[String, JourneyReport] \ IO = {
        let seedOrder: Order = {
            id = 1i64, orderNumber = "WR-FUZZ-1", userId = Some(1i64), customerEmail = "ada@example.com",
            accessToken = "tok-fuzz-1", idempotencyKey = None, paymentMethod = "card", currencyCode = "USD",
            shippingName = "Ada", address = "12 Engine Way", city = "Portland", stateRegion = "OR",
            postalCode = "97209", country = "United States", shippingMethod = "standard",
            promoCode = None, giftCardCode = None, subtotalCents = 4400i64, discountCents = 0i64,
            shippingCents = 800i64, taxCents = 0i64, giftCardCents = 0i64, totalCents = 5200i64,
            refundedCents = 0i64, status = "paid", financialStatus = "paid",
            fulfillmentStatus = "unfulfilled", customerNote = "", internalNote = "", createdAt = "2026-01-01"
        };
        let seedItem: OrderItem = {
            id = 1i64, orderId = 1i64, productId = 1i64, variantId = 1i64,
            variantTitle = "250g / Whole Bean", sku = "COF-ETH-01",
            productName = "Ethiopia Yirgacheffe Washed", unitCents = 2200i64,
            quantity = 2, fulfilledQuantity = 0, refundedQuantity = 0, lineTotalCents = 4400i64
        };
        let cr = AdminApiFeature.protectedContractRouter(Fixtures.testSecret());
        let claims = Jwt.claims()
            |> Jwt.withSubject("2")
            |> Jwt.withIssuer("weft-roasters")
            |> Jwt.withIssuedAt(1735689600i64)
            |> Jwt.withExpiresAt(1735776000i64)
            |> Jwt.withClaim("name", Json.str("Store Admin"))
            |> Jwt.withClaim("roles", Json.arr(Json.str("admin") :: Nil));
        let token = Jwt.signHs256(Fixtures.testSecret(), claims);
        let cfg = ContractRouter.defaultFuzzConfig()
            |> ContractRouter.withFuzzSeed(2026i64)
            |> ContractRouter.withFuzzSamples(3)
            |> ContractRouter.withFuzzBearer(token)
            |> ContractRouter.withFuzzPathParam("id", "1");
        let (rep, _) = PureHarness.runPureShopWithOrdersIO(seedOrder :: Nil, seedItem :: Nil, app ->
            Spec.fuzzContracts(cfg, app, cr)
        );
        Ok(rep)
    }

}
