mod Integration.TestAtomicCheckoutAndWebhooks {
    use Assert.{assertEq, assertTrue}
    use Features.Payments.Drivers.RazorpayDriver
    use Features.Payments.PaymentGateway
    use Support.DbHarness
    use Support.Fixtures
    use weft::Weft.ClientRequest
    use weft::Weft.Email
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestSession

    @Test
    pub def testAtomicCheckoutWithGiftCardIdempotencyPaymentLedgerEmailAndSignedWebhook(): Unit \ {IO, Assert} =
        DbHarness.withTestEnv((db, app) -> {
            region rc {
                let admin = TestSession.make(rc);
                let _ = DbHarness.loginAs("admin@weftroasters.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/webhooks", app, admin);
                let _ = TestSession.postFormWithCsrf("/admin/webhooks",
                    ("topic", "orders/create") ::
                    ("target_url", "https://erp.example.com/hooks/orders") ::
                    ("secret", "whsec_live_test_12345") :: Nil, app, admin);

                let ada = TestSession.make(rc);
                let _ = DbHarness.loginAs("ada@example.com", "coffee123", app, ada);
                let stockBefore = DbHarness.variantStock(db, 1i64);
                let gcBefore = DbHarness.giftCardBalance(db, "GIFT-WR-5000");

                let _ = TestSession.get("/", app, ada);
                let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "2") :: Nil, app, ada);
                let _ = TestSession.hxPostFormWithCsrf("/cart/gift-card", ("gift_card_code", "GIFT-WR-5000") :: Nil, app, ada);
                let _ = TestSession.get("/checkout", app, ada);

                // First submit with idempotency key
                let rPlace = TestSession.postFormWithCsrf("/checkout",
                    ("shipping_name", "Ada Lovelace") :: ("address", "12 Analytical Engine Way") ::
                    ("city", "Portland") :: ("region", "OR") :: ("postal_code", "97209") ::
                    ("country", "United States") :: ("shipping_method", "standard") ::
                    ("payment_method", "card") :: ("payment_token", "tok_visa_ok") ::
                    ("idempotency_key", "idem-sqlite-001") :: Nil, app, ada);
                TestAssert.status(303, rPlace);

                assertEq(expected = stockBefore - 2, DbHarness.variantStock(db, 1i64));
                assertEq(expected = gcBefore - 5000i64, DbHarness.giftCardBalance(db, "GIFT-WR-5000"));
                assertEq(expected = 1i64, DbHarness.orderCount(db));
                assertEq(expected = 1i64, DbHarness.paymentTxCount(db));

                // Drain outbox jobs -> 1 confirmation email + 1 HMAC-signed webhook HTTP request
                let (emails, reqs) = DbHarness.drainJobsWithHttp(db);
                assertEq(expected = 1, List.length(emails));
                assertEq(expected = 1, List.length(reqs));
                match (emails, reqs) {
                    case (e :: _, r :: _) =>
                        assertTrue(String.contains({substr = "Confirmed"}, Email.subject(e)));
                        assertTrue(Option.nonEmpty(ClientRequest.header("X-Weft-Hmac-Sha256", r)))
                    case _ => Assert.fail("Expected email and signed webhook")
                }
            }
        })

    @Test
    pub def testDeclinedCardAndInsufficientStockRollBackAtomicallyInSqlite(): Unit \ {IO, Assert} =
        DbHarness.withTestEnv((db, app) -> {
            region rc {
                let ada = TestSession.make(rc);
                let _ = DbHarness.loginAs("ada@example.com", "coffee123", app, ada);
                let stockBefore = DbHarness.variantStock(db, 1i64);
                let gcBefore = DbHarness.giftCardBalance(db, "GIFT-WR-5000");

                let _ = TestSession.get("/", app, ada);
                let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "2") :: ("quantity", "2") :: Nil, app, ada);
                let _ = TestSession.hxPostFormWithCsrf("/cart/gift-card", ("gift_card_code", "GIFT-WR-5000") :: Nil, app, ada);
                let _ = TestSession.get("/checkout", app, ada);

                // 1. Declined card rolls back stock deduction AND gift card deduction!
                let stockV2Before = DbHarness.variantStock(db, 2i64);
                let rDecline = TestSession.postFormWithCsrf("/checkout",
                    ("shipping_name", "Ada") :: ("address", "12 Engine Way") :: ("city", "Portland") ::
                    ("region", "OR") :: ("postal_code", "97209") :: ("country", "United States") ::
                    ("payment_method", "card") :: ("payment_token", "tok_declined") :: Nil, app, ada);
                TestAssert.status(422, rDecline);
                assertEq(expected = 0i64, DbHarness.orderCount(db));
                assertEq(expected = stockV2Before, DbHarness.variantStock(db, 2i64));
                assertEq(expected = gcBefore, DbHarness.giftCardBalance(db, "GIFT-WR-5000"));

                // 2. Concurrent stock depletion -> 409 Conflict with zero partial state
                DbHarness.forceProductStock(db, 1i64, 1);
                let _ = TestSession.hxDeleteWithCsrf("/cart/items/2", app, ada);
                let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "1") :: Nil, app, ada);
                DbHarness.forceProductStock(db, 1i64, 0);
                let _ = TestSession.get("/checkout", app, ada);
                let rConflict = TestSession.postFormWithCsrf("/checkout",
                    ("shipping_name", "Ada") :: ("address", "12 Engine Way") :: ("city", "Portland") ::
                    ("region", "OR") :: ("postal_code", "97209") :: ("country", "United States") :: Nil, app, ada);
                TestAssert.status(409, rConflict);
                assertEq(expected = 0i64, DbHarness.orderCount(db));
                assertEq(expected = gcBefore, DbHarness.giftCardBalance(db, "GIFT-WR-5000"));
                let _ = stockBefore;
                ()
            }
        })

    @Test
    pub def testSqliteAuthorizedOrderCapturedAndRefundedViaGatewayAgnosticWebhooks(): Unit \ {IO, Assert} =
        DbHarness.withTestEnv((db, app) -> {
            region rc {
                let guest = TestSession.make(rc);
                let _ = TestSession.get("/", app, guest);
                let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "1") :: Nil, app, guest);
                let _ = TestSession.get("/checkout", app, guest);
                let rAuth = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "guest@payments.dev") :: ("shipping_name", "Gateway Guest") ::
                    ("address", "10 Main St") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") ::
                    ("payment_token", "tok_authorize_only") :: Nil, app, guest);
                TestAssert.status(303, rAuth);
                let oid = DbHarness.latestOrderId(db);
                assertEq(expected = "authorized", DbHarness.latestOrderFinancialStatus(db));

                let secret = Fixtures.testPaymentWebhookSecret();

                // Capture via canonical provider-agnostic webhook (`/webhooks/payments/generic`)
                let capPayload = "{\"event\":\"payment.succeeded\",\"gatewayRef\":\"gw_live_999\",\"orderId\":${oid},\"amountCents\":2200}";
                let capSig = PaymentGateway.signTimestampedHmac(secret, 1735689600i64, capPayload);
                let capReq = Request.make(Method.Post, "/webhooks/payments/generic")
                    |> Request.withHeader("Content-Type", "application/json")
                    |> Request.withHeader("X-Payment-Signature", capSig)
                    |> Request.withBody(capPayload);
                let capRes = TestClient.send(capReq, app);
                TestAssert.ok(capRes);
                assertEq(expected = "paid", DbHarness.latestOrderFinancialStatus(db));
                assertEq(expected = 2i64, DbHarness.paymentTxCount(db));

                // Partial refund synced via Razorpay driver (`/webhooks/payments/razorpay`)
                let refPayload = "{\"event\":\"refund.processed\",\"payload\":{\"refund\":{\"entity\":{\"id\":\"rfnd_db_1\",\"payment_id\":\"pay_rzp_999\",\"amount\":1000,\"notes\":{\"order_id\":\"${oid}\"}}}}}";
                let refSig = RazorpayDriver.signWebhook(secret, refPayload);
                let refReq = Request.make(Method.Post, "/webhooks/payments/razorpay")
                    |> Request.withHeader("Content-Type", "application/json")
                    |> Request.withHeader("X-Razorpay-Signature", refSig)
                    |> Request.withBody(refPayload);
                let refRes = TestClient.send(refReq, app);
                TestAssert.ok(refRes);
                assertEq(expected = "partially_refunded", DbHarness.latestOrderFinancialStatus(db));
                assertEq(expected = 3i64, DbHarness.paymentTxCount(db))
            }
        })

}
