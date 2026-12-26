mod Tests.Payments.PaymentWebhooks {
    use Features.Payments.Drivers.RazorpayDriver
    use Features.Payments.Drivers.StripeDriver
    use Features.Payments.PaymentGateway
    use Support.E2EHarness
    use Support.Fixtures
    use weft::Weft.Behavior
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Gateway-agnostic /webhooks/payments/generic verifies HMAC & reconciles order state while rejecting bad signature (401).
    @Test
    pub def testSignedPaymentWebhookReconcilesOrderWhileBadSignatureReturns401(): Unit \ {IO, Assert} =
        E2EHarness.behavior("09 Checkout & Payments", "API Client", "09.10 Reconcile authorized orders via signed payment webhooks and reject bad HMAC with 401 (extends 09.09)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let webhookClient = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let oid = Behavior.action("Customer places an authorize-only card order", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_authorize_only", "pickup", "OR", app, ada);
                TestAssert.status(303, chk);
                E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64)
            });

            let secret = Fixtures.testPaymentWebhookSecret();
            let payload = "{\"event\":\"payment.succeeded\",\"gatewayRef\":\"gw_e2e_1\",\"orderId\":${oid},\"amountCents\":2200}";

            Behavior.action("Generic payment webhook with an invalid HMAC signature is rejected with 401", () -> {
                let badReq = Request.make(Method.Post, "/webhooks/payments/generic")
                    |> Request.withHeader("Content-Type", "application/json")
                    |> Request.withHeader("X-Payment-Signature", "invalid")
                    |> Request.withBody(payload);
                TestAssert.status(401, TestSession.send(badReq, app, webhookClient))
            });

            Behavior.action("Generic payment webhook with a valid HMAC signature is accepted", () -> {
                let sig = PaymentGateway.signTimestampedHmac(secret, 1735689600i64, payload);
                let okReq = Request.make(Method.Post, "/webhooks/payments/generic")
                    |> Request.withHeader("Content-Type", "application/json")
                    |> Request.withHeader("X-Payment-Signature", sig)
                    |> Request.withBody(payload);
                let whRes = TestSession.send(okReq, app, webhookClient);
                TestAssert.ok(whRes)
            });

            Behavior.action("Admin verifies the order status is reconciled to paid", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let det = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.ok(det);
                TestAssert.bodyContains("paid", det)
            })
        })

    /// Multi-provider gateway webhooks: Generic captures payment, Razorpay syncs partial refund, Stripe completes refund.
    @Test
    pub def testMultiProviderWebhooksCaptureViaGenericAndSyncRefundsViaRazorpayAndStripe(): Unit \ {IO, Assert} =
        E2EHarness.behavior("09 Checkout & Payments", "API Client", "09.11 Reconcile captures and partial or full refunds across Generic, Razorpay, and Stripe webhooks (extends 09.10)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let webhookClient = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let oid = Behavior.action("Customer places an authorize-only $22.00 order", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_authorize_only", "pickup", "OR", app, ada);
                TestAssert.status(303, chk);
                E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64)
            });

            let secret = Fixtures.testPaymentWebhookSecret();

            Behavior.action("Generic payment webhook captures the $22.00 payment", () -> {
                let genPayload = "{\"event\":\"payment.succeeded\",\"gatewayRef\":\"gw_multi_1\",\"orderId\":${oid},\"amountCents\":2200}";
                let genSig = PaymentGateway.signTimestampedHmac(secret, 1735689600i64, genPayload);
                let genRes = TestSession.send(
                    Request.make(Method.Post, "/webhooks/payments/generic")
                        |> Request.withHeader("Content-Type", "application/json")
                        |> Request.withHeader("X-Payment-Signature", genSig)
                        |> Request.withBody(genPayload),
                    app, webhookClient
                );
                TestAssert.ok(genRes);
                TestAssert.bodyContains("\"provider\":\"generic\"", genRes);
                TestAssert.bodyContains("\"applied\":true", genRes)
            });

            let rzpPayload = "{\"event\":\"refund.processed\",\"payload\":{\"refund\":{\"entity\":{\"id\":\"rfnd_multi_1\",\"payment_id\":\"pay_rzp_1\",\"amount\":700,\"notes\":{\"order_id\":\"${oid}\"}}}}}";

            Behavior.action("Razorpay refund webhook with an invalid signature is rejected with 401", () -> {
                TestAssert.status(401, TestSession.send(
                    Request.make(Method.Post, "/webhooks/payments/razorpay")
                        |> Request.withHeader("Content-Type", "application/json")
                        |> Request.withHeader("X-Razorpay-Signature", "badhex")
                        |> Request.withBody(rzpPayload),
                    app, webhookClient
                ))
            });

            Behavior.action("Signed Razorpay webhook syncs a $7.00 partial refund and marks order partially_refunded", () -> {
                let rzpSig = RazorpayDriver.signWebhook(secret, rzpPayload);
                let rzpRes = TestSession.send(
                    Request.make(Method.Post, "/webhooks/payments/razorpay")
                        |> Request.withHeader("Content-Type", "application/json")
                        |> Request.withHeader("X-Razorpay-Signature", rzpSig)
                        |> Request.withBody(rzpPayload),
                    app, webhookClient
                );
                TestAssert.ok(rzpRes);
                TestAssert.bodyContains("\"provider\":\"razorpay\"", rzpRes);

                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let detPartial = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.ok(detPartial);
                TestAssert.bodyContains("partially_refunded", detPartial)
            });

            Behavior.action("Signed Stripe webhook syncs the remaining $15.00 refund", () -> {
                let stripePayload = "{\"type\":\"charge.refunded\",\"data\":{\"object\":{\"id\":\"ch_stripe_1\",\"amount\":1500,\"metadata\":{\"order_id\":\"${oid}\"}}}}";
                let stripeSig = StripeDriver.signWebhook(secret, 1735689600i64, stripePayload);
                let stripeRes = TestSession.send(
                    Request.make(Method.Post, "/webhooks/payments/stripe")
                        |> Request.withHeader("Content-Type", "application/json")
                        |> Request.withHeader("Stripe-Signature", stripeSig)
                        |> Request.withBody(stripePayload),
                    app, webhookClient
                );
                TestAssert.ok(stripeRes);
                TestAssert.bodyContains("\"provider\":\"stripe\"", stripeRes);
                TestAssert.bodyContains("\"applied\":true", stripeRes)
            })
        })
}
