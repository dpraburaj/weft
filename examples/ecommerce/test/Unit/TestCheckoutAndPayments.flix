mod Unit.TestCheckoutAndPayments {
    use Assert.{assertEq, assertTrue}
    use Features.Payments.Drivers.GenericHttpDriver
    use Features.Payments.Drivers.RazorpayDriver
    use Features.Payments.Drivers.StripeDriver
    use Features.Payments.PaymentGateway
    use Shared.Config
    use Shared.Config.{MailerProvider, PaymentProvider, StorageBackend}
    use Support.Fixtures
    use Support.PureHarness
    use weft::Weft.App
    use weft::Weft.Body
    use weft::Weft.ClientRequest
    use weft::Weft.ClientResponse
    use weft::Weft.Headers
    use weft::Weft.HttpClient
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestSession

    @Test
    pub def testPureGuestCheckoutPaymentDeclineIdempotencyTrackingAndReturns(): Unit \ Assert = {
        let _ = PureHarness.runPureShop(app -> {
            region rc {
                let guest = TestSession.make(rc);
                let _ = TestSession.get("/", app, guest);
                let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "2") :: Nil, app, guest);

                // Guest opens /checkout directly without logging in!
                let chk = TestSession.get("/checkout", app, guest);
                TestAssert.ok(chk);
                TestAssert.bodyContains("Express Guest Checkout", chk);

                // Live HTMX regional tax recalculation (CA 8.25% on $44.00 = $3.63)
                let taxSum = TestSession.hxGet("/checkout/summary?country=United%20States&region=CA&shipping_method=standard", app, guest);
                TestAssert.ok(taxSum);
                TestAssert.bodyContains("$3.63", taxSum);

                // Declined card token returns 422 with clear error and preserves checkout form
                let rDeclined = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "guest@buyer.io") :: ("shipping_name", "Guest Buyer") ::
                    ("address", "55 Market St") :: ("city", "San Francisco") :: ("region", "CA") ::
                    ("postal_code", "94105") :: ("country", "United States") ::
                    ("shipping_method", "standard") :: ("payment_method", "card") ::
                    ("payment_token", "tok_declined") :: ("idempotency_key", "idem-decline-1") :: Nil,
                    app, guest
                );
                TestAssert.status(422, rDeclined);
                TestAssert.bodyContains("Your card was declined", rDeclined);

                // Valid payment with idempotency key succeeds and redirects to /orders/t/:token
                let rOk = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "guest@buyer.io") :: ("shipping_name", "Guest Buyer") ::
                    ("address", "55 Market St") :: ("city", "San Francisco") :: ("region", "CA") ::
                    ("postal_code", "94105") :: ("country", "United States") ::
                    ("shipping_method", "standard") :: ("payment_method", "card") ::
                    ("payment_token", "tok_visa_ok") :: ("idempotency_key", "idem-guest-1") :: Nil,
                    app, guest
                );
                TestAssert.status(303, rOk);
                let loc = Option.getWithDefault("", Response.header("Location", rOk));
                assertTrue(String.startsWith({prefix = "/orders/t/"}, loc));

                let receipt = TestSession.follow(rOk, app, guest);
                TestAssert.ok(receipt);
                TestAssert.bodyContains("WE-PURE-1", receipt);
                TestAssert.bodyContains("$55.63", receipt);

                // Printable guest invoice works
                let inv = TestSession.get("${loc}/invoice", app, guest);
                TestAssert.ok(inv);
                TestAssert.bodyContains("INVOICE", inv);

                // Public /track lookup finds the guest order and redirects to tokenized portal
                let _ = TestSession.get("/track", app, guest);
                let rTrackMiss = TestSession.postFormWithCsrf("/track", ("order_number", "WE-NOPE") :: ("email", "guest@buyer.io") :: Nil, app, guest);
                TestAssert.status(404, rTrackMiss);

                let rTrackHit = TestSession.postFormWithCsrf("/track", ("order_number", "WE-PURE-1") :: ("email", "guest@buyer.io") :: Nil, app, guest);
                TestAssert.status(303, rTrackHit);
                TestAssert.redirectsTo(loc, rTrackHit);

                // Guest submits self-service return request (RMA)
                let rRet = TestSession.postFormWithCsrf("${loc}/return", ("reason", "Ordered wrong connector type") :: Nil, app, guest);
                TestAssert.status(303, rRet);
                let afterRet = TestSession.follow(rRet, app, guest);
                TestAssert.bodyContains("Ordered wrong connector type", afterRet)
            }
        });
        ()
    }

    def sendWebhook(
        path: String,
        sigHeader: String,
        sigVal: String,
        payload: String,
        app: App[ShopApp.ShopEffects]
    ): Response \ ShopApp.ShopEffects = {
        let req = Request.make(Method.Post, path)
            |> Request.withHeader("Content-Type", "application/json")
            |> Request.withHeader(sigHeader, sigVal)
            |> Request.withBody(payload);
        TestClient.send(req, app)
    }

    @Test
    pub def testPureMultiGatewayWebhooksGenericStripeAndRazorpay(): Unit \ Assert = {
        let _ = PureHarness.runPureShop(app -> {
            region rc {
                let buyer = TestSession.make(rc);
                let _ = TestSession.get("/", app, buyer);
                let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "1") :: Nil, app, buyer);
                let _ = TestSession.get("/checkout", app, buyer);

                // Place order with authorized payment -> financialStatus = authorized
                let rAuth = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "multi@buyer.io") :: ("shipping_name", "Multi Gateway Buyer") ::
                    ("address", "10 Main St") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") ::
                    ("payment_token", "tok_authorize_only") :: Nil,
                    app, buyer
                );
                TestAssert.status(303, rAuth);

                let secret = Fixtures.testPaymentWebhookSecret();

                // 1. Canonical Generic HTTP gateway webhook (`X-Payment-Signature`)
                let genPayload = "{\"event\":\"payment.succeeded\",\"gatewayRef\":\"custom_tx_1\",\"orderId\":1,\"amountCents\":2200}";
                TestAssert.status(401, sendWebhook("/webhooks/payments/generic", "X-Payment-Signature", "t=1700000000,v1=deadbeef", genPayload, app));

                let genSig = PaymentGateway.signTimestampedHmac(secret, 1700000000i64, genPayload);
                let okGenRes = sendWebhook("/webhooks/payments/generic", "X-Payment-Signature", genSig, genPayload, app);
                TestAssert.ok(okGenRes);
                TestAssert.bodyContains("\"provider\":\"generic\"", okGenRes);
                TestAssert.bodyContains("\"applied\":true", okGenRes);

                // 2. Razorpay webhook (`X-Razorpay-Signature`, raw hex HMAC) syncs partial refund
                let rzpPayload = "{\"event\":\"refund.processed\",\"payload\":{\"refund\":{\"entity\":{\"id\":\"rfnd_1\",\"payment_id\":\"pay_rzp_1\",\"amount\":700,\"notes\":{\"order_id\":\"1\"}}}}}";
                TestAssert.status(401, sendWebhook("/webhooks/payments/razorpay", "X-Razorpay-Signature", "000000", rzpPayload, app));

                let rzpSig = RazorpayDriver.signWebhook(secret, rzpPayload);
                let okRzpRes = sendWebhook("/webhooks/payments/razorpay", "X-Razorpay-Signature", rzpSig, rzpPayload, app);
                TestAssert.ok(okRzpRes);
                TestAssert.bodyContains("\"provider\":\"razorpay\"", okRzpRes);
                TestAssert.bodyContains("\"applied\":true", okRzpRes);

                // 3. Stripe webhook (`Stripe-Signature`) also works seamlessly on `/webhooks/payments/stripe`
                let stripePayload = "{\"type\":\"charge.refunded\",\"data\":{\"object\":{\"id\":\"ch_stripe_1\",\"amount\":1500,\"metadata\":{\"order_id\":\"1\"}}}}";
                let stripeSig = StripeDriver.signWebhook(secret, 1700000000i64, stripePayload);
                let okStripeRes = sendWebhook("/webhooks/payments/stripe", "Stripe-Signature", stripeSig, stripePayload, app);
                TestAssert.ok(okStripeRes);
                TestAssert.bodyContains("\"provider\":\"stripe\"", okStripeRes);
                TestAssert.bodyContains("\"applied\":true", okStripeRes)
            }
        });
        ()
    }

    @Test
    pub def testPurePluggablePaymentDriversHttpProtocolAndConfigValidation(): Unit \ Assert = {
        let secret = Fixtures.testPaymentWebhookSecret();

        // 1. GenericHttpDriver sends Bearer JSON to configured baseUrl with Idempotency-Key
        let genResp = ClientResponse.make(200, Headers.empty(), Body.text("{\"gatewayRef\":\"acme_ch_99\",\"status\":\"succeeded\"}"));
        let (genRes, genReqs) = HttpClient.runRecording(_ -> Ok(genResp), () ->
            GenericHttpDriver.runGateway("acme-pay", "https://pay.acme.test/", "pk_live_acme", secret, () ->
                PaymentGateway.charge(3400i64, "EUR", "card", "tok_acme_1", Some("idem-acme-1"), "Order #1")
            )
        );
        match genRes {
            case Ok(ch) =>
                assertEq(expected = "acme-pay", ch#gateway);
                assertEq(expected = "acme_ch_99", ch#gatewayRef);
                assertEq(expected = "succeeded", ch#status)
            case Err(e) => Assert.fail("GenericHttpDriver charge failed: ${e}")
        };
        assertEq(expected = 1, List.length(genReqs));
        match genReqs {
            case r :: _ =>
                assertEq(expected = "https://pay.acme.test/charge", ClientRequest.url(r));
                assertEq(expected = Some("Bearer pk_live_acme"), ClientRequest.header("Authorization", r));
                assertEq(expected = Some("idem-acme-1"), ClientRequest.header("Idempotency-Key", r))
            case Nil => Assert.fail("Expected GenericHttpDriver HTTP request")
        };

        // 2. RazorpayDriver sends Basic Auth JSON to /v1/payments/:id/capture and normalizes status
        let rzpResp = ClientResponse.make(200, Headers.empty(), Body.text("{\"id\":\"pay_rzp_42\",\"status\":\"captured\"}"));
        let (rzpRes, rzpReqs) = HttpClient.runRecording(_ -> Ok(rzpResp), () ->
            RazorpayDriver.runGateway("rzp_test_key", "rzp_test_sec", secret, () ->
                PaymentGateway.charge(50000i64, "INR", "card", "pay_rzp_42", None, "Order #2")
            )
        );
        match rzpRes {
            case Ok(ch) =>
                assertEq(expected = "razorpay", ch#gateway);
                assertEq(expected = "pay_rzp_42", ch#gatewayRef);
                assertEq(expected = "succeeded", ch#status)
            case Err(e) => Assert.fail("RazorpayDriver charge failed: ${e}")
        };
        match rzpReqs {
            case r :: _ =>
                assertEq(expected = "https://api.razorpay.com/v1/payments/pay_rzp_42/capture", ClientRequest.url(r));
                assertTrue(ClientRequest.header("Authorization", r) |> Option.map(String.startsWith({prefix = "Basic "})) |> Option.getWithDefault(false))
            case Nil => Assert.fail("Expected RazorpayDriver HTTP request")
        };

        // 3. StripeDriver sends Bearer form-urlencoded to /v1/payment_intents with Idempotency-Key
        let stResp = ClientResponse.make(200, Headers.empty(), Body.text("{\"id\":\"pi_stripe_77\",\"status\":\"succeeded\"}"));
        let (stRes, stReqs) = HttpClient.runRecording(_ -> Ok(stResp), () ->
            StripeDriver.runGateway("sk_test_123", secret, () ->
                PaymentGateway.charge(2200i64, "USD", "card", "pm_card_visa", Some("idem-st-1"), "Order #3")
            )
        );
        match stRes {
            case Ok(ch) =>
                assertEq(expected = "stripe", ch#gateway);
                assertEq(expected = "pi_stripe_77", ch#gatewayRef)
            case Err(e) => Assert.fail("StripeDriver charge failed: ${e}")
        };
        match stReqs {
            case r :: _ =>
                assertEq(expected = "https://api.stripe.com/v1/payment_intents", ClientRequest.url(r));
                assertEq(expected = Some("Bearer sk_test_123"), ClientRequest.header("Authorization", r));
                assertEq(expected = Some("idem-st-1"), ClientRequest.header("Idempotency-Key", r))
            case Nil => Assert.fail("Expected StripeDriver HTTP request")
        };

        // 4. Production startup validation rejects Sandbox & missing provider keys, accepts configured custom/razorpay/manual
        let baseCfg = {
            appEnv = "production", port = 8080, baseUrl = "https://shop.example.com",
            dbPath = "store.db", dbReadPoolSize = 4,
            sessionSecret = "prod-random-secret-at-least-32-chars-ok",
            publicDir = "public", seedDemo = false,
            storageBackend = StorageBackend.LocalDir("uploads"),
            paymentProvider = PaymentProvider.Sandbox(secret),
            mailerProvider = MailerProvider.Logging,
            paymentWebhookSec = secret
        };
        assertTrue(Result.isErr(Config.validateForStartup(baseCfg)));
        assertTrue(Result.isErr(Config.validateForStartup({ paymentProvider = PaymentProvider.Razorpay("", "sec", secret) | baseCfg })));
        assertTrue(Result.isErr(Config.validateForStartup({ paymentProvider = PaymentProvider.GenericHttp("acme", "", "key", secret) | baseCfg })));
        assertTrue(Result.isOk(Config.validateForStartup({ paymentProvider = PaymentProvider.GenericHttp("acme", "https://pay.acme.test", "key", secret) | baseCfg })));
        assertTrue(Result.isOk(Config.validateForStartup({ paymentProvider = PaymentProvider.Razorpay("kid", "ksec", secret) | baseCfg })));
        assertTrue(Result.isOk(Config.validateForStartup({ paymentProvider = PaymentProvider.Manual(secret) | baseCfg })))
    }

}
