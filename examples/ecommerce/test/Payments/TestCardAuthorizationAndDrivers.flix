mod Tests.Payments.CardAuthorizationAndDrivers {
    use Assert.{assertEq, assertTrue}
    use Features.Payments.Drivers.GenericHttpDriver
    use Features.Payments.Drivers.RazorpayDriver
    use Features.Payments.Drivers.StripeDriver
    use Features.Payments.PaymentGateway
    use Shared.Config
    use Shared.Config.{MailerProvider, PaymentProvider, StorageBackend}
    use Support.E2EHarness
    use Support.Fixtures
    use weft::Weft.Behavior
    use weft::Weft.Body
    use weft::Weft.ClientRequest
    use weft::Weft.ClientResponse
    use weft::Weft.Headers
    use weft::Weft.HttpClient
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Authorize-only checkout creates 'authorized' order, then Admin captures payment -> 'paid'.
    @Test
    pub def testAuthorizeOnlyCardPlacesPendingOrderAndAdminCapturesPayment(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Shopper", "Authorize-only card places pending order and admin captures payment", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let oid = Behavior.action("Shopper checks out with an authorize-only card token", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_authorize_only", "pickup", "OR", app, ada);
                TestAssert.status(303, chk);
                E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64)
            });

            Behavior.action("Admin opens the order and confirms authorized payment status", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let det1 = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.ok(det1);
                TestAssert.bodyContains("authorized", det1)
            });

            Behavior.action("Admin captures the authorized payment and confirms paid status", () -> {
                let cap = TestSession.postFormWithCsrf("/admin/orders/${oid}/capture", Nil, app, admin);
                TestAssert.status(303, cap);
                let det2 = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.ok(det2);
                TestAssert.bodyContains("paid", det2)
            })
        })

    /// Pure protocol & startup config validation for pluggable GenericHttp, Razorpay, and Stripe payment drivers.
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

        // 4. Production startup validation rejects Sandbox & missing provider keys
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
