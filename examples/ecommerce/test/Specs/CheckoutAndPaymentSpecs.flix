pub mod Specs.CheckoutAndPaymentSpecs {
    use Features.Payments.PaymentGateway
    use Specs.SpecSupport
    use Support.DbHarness
    use Support.Fixtures
    use weft::Weft.Email
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Spec
    use weft::Weft.Spec.JourneyReport
    use weft::Weft.TestSession

    pub def runners(): List[Unit -> Result[String, JourneyReport] \ IO] =
        atomicCheckoutSettlementSpec ::
        guestCheckoutTrackingAndGatewayWebhookSpec ::
        insufficientStockRollbackSpec ::
        Nil

    def atomicCheckoutSettlementSpec(): Result[String, JourneyReport] \ IO =
        SpecSupport.runShopJourney(
            "Atomic Checkout, Payments & Transactional Outbox",
            "Valid checkout atomically reserves SQLite variant stock, charges PaymentGateway, records payment_transactions & order with promo pricing, clears cart, and dispatches confirmation email",
            "Order Settlement, Payment Ledger, Inventory Deduction & Outbox Email Fact Sheet",
            (db, app) -> {
                Spec.tag("smoke");
                Spec.tag("checkout");
                let stockBefore = DbHarness.variantStock(db, 1i64);
                let ordersBefore = DbHarness.orderCount(db);
                region rc {
                    let ada = TestSession.make(rc);
                    Spec.whenStep("Ada validates shipping (422 on blank) and settles a 2-bag WELCOME10 order", ada, () -> {
                        let _ = DbHarness.loginAs("ada@example.com", "coffee123", app, ada);
                        let _ = TestSession.get("/", app, ada);
                        let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "2") :: Nil, app, ada);
                        let _ = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "WELCOME10") :: Nil, app, ada);
                        Spec.expectStatus("Authenticated GET /checkout", 200, TestSession.get("/checkout", app, ada));

                        let rInvalid = TestSession.postFormWithCsrf("/checkout",
                            ("shipping_name", "") :: ("address", "1") :: ("city", "") :: ("postal_code", "") :: ("country", "") :: Nil, app, ada);
                        Spec.expectStatus("Blank shipping form validation", 422, rInvalid);

                        let rPlace = TestSession.postFormWithCsrf("/checkout",
                            ("shipping_name", "Ada Lovelace") :: ("address", "12 Analytical Engine Way") ::
                            ("city", "Portland") :: ("region", "OR") :: ("postal_code", "97209") ::
                            ("country", "United States") :: ("shipping_method", "standard") :: Nil, app, ada);
                        Spec.expectStatus("Order placement redirect", 303, rPlace);
                        let receipt = TestSession.follow(rPlace, app, ada);
                        Spec.expectContains("Settled receipt total ($44.00 - $4.40 + $8.00)", "$47.60", Response.body(receipt))
                    });

                    Spec.check("SQLite transaction, payment ledger & outbox post-conditions hold", () -> {
                        Spec.expectDelta("Variant #1 warehouse stock", stockBefore, DbHarness.variantStock(db, 1i64), -2);
                        Spec.expectDelta64("Persisted SQLite orders", ordersBefore, DbHarness.orderCount(db), 1i64);
                        Spec.expectEq("Payment transaction ledger rows", 1i64, DbHarness.paymentTxCount(db));
                        Spec.expectEq("Ada's post-checkout cart item count", 0, SpecSupport.cartItemCount(db, "user:1"));
                        let emails = DbHarness.drainJobs(db);
                        Spec.expectEq("Confirmation emails dispatched", 1, List.length(emails));
                        match emails {
                            case e :: _ =>
                                Spec.expectEq("Confirmation email recipient", "ada@example.com", String.intercalate(", ", Email.to(e)));
                                Spec.expectContains("Confirmation email subject", "Confirmed", Email.subject(e))
                            case Nil => Assert.fail("Expected confirmation email")
                        }
                    })
                }
            }
        )

    def guestCheckoutTrackingAndGatewayWebhookSpec(): Result[String, JourneyReport] \ IO =
        SpecSupport.runShopJourney(
            "Atomic Checkout, Payments & Transactional Outbox",
            "Guests can checkout without an account, look up orders via /track, and signed webhooks from any payment gateway transition authorized orders to paid while forged signatures fail 401",
            "Guest Checkout, Public Order Tracker & Gateway-Agnostic Webhook Verification",
            (db, app) -> {
                Spec.tag("checkout");
                Spec.tag("payments");
                region rc {
                    let guest = TestSession.make(rc);
                    Spec.whenStep("Guest with empty cart redirects from /checkout to /cart, then places an authorized guest order", guest, () -> {
                        Spec.expectStatus("Empty-cart GET /checkout redirects", 303, TestSession.get("/checkout", app, guest));
                        let _ = TestSession.get("/", app, guest);
                        let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "1") :: Nil, app, guest);
                        Spec.expectStatus("Guest GET /checkout", 200, TestSession.get("/checkout", app, guest));
                        let rPlace = TestSession.postFormWithCsrf("/checkout",
                            ("customer_email", "guest@weft.shop") :: ("shipping_name", "Guest Shopper") ::
                            ("address", "42 Cedar Lane") :: ("city", "Portland") :: ("region", "OR") ::
                            ("postal_code", "97209") :: ("country", "United States") ::
                            ("shipping_method", "pickup") :: ("payment_method", "card") ::
                            ("payment_token", "tok_authorize_only") :: Nil, app, guest);
                        Spec.expectStatus("Guest order placement redirect", 303, rPlace)
                    });

                    let oid = DbHarness.latestOrderId(db);
                    let orderNum = DbHarness.latestOrderNumber(db);

                    Spec.whenStep("Public /track rejects unknown orders (404) and redirects matching order+email (303)", guest, () -> {
                        Spec.expectStatus("GET /track page", 200, TestSession.get("/track", app, guest));
                        Spec.expectStatus("Unknown order lookup 404", 404, TestSession.postFormWithCsrf("/track", ("order_number", "WR-NONE") :: ("email", "guest@weft.shop") :: Nil, app, guest));
                        Spec.expectStatus("Valid guest order lookup 303", 303, TestSession.postFormWithCsrf("/track", ("order_number", orderNum) :: ("email", "guest@weft.shop") :: Nil, app, guest))
                    });

                    Spec.whenStep("Gateway webhook rejects forged HMAC (401) and marks authorized order paid on valid signature (200)", guest, () -> {
                        let payload = "{\"event\":\"payment.succeeded\",\"gatewayRef\":\"gw_spec_1\",\"orderId\":${oid},\"amountCents\":2200}";
                        let badReq = Request.make(Method.Post, "/webhooks/payments/generic")
                            |> Request.withHeader("Content-Type", "application/json")
                            |> Request.withHeader("X-Payment-Signature", "t=1700000000,v1=invalid")
                            |> Request.withBody(payload);
                        Spec.expectStatus("Forged payment webhook rejected", 401, TestSession.send(badReq, app, guest));

                        let sig = PaymentGateway.signTimestampedHmac(Fixtures.testPaymentWebhookSecret(), 1700000000i64, payload);
                        let okReq = Request.make(Method.Post, "/webhooks/payments/generic")
                            |> Request.withHeader("Content-Type", "application/json")
                            |> Request.withHeader("X-Payment-Signature", sig)
                            |> Request.withBody(payload);
                        Spec.expectStatus("Signed payment webhook applied", 200, TestSession.send(okReq, app, guest));
                        Spec.expectEq("Order transitioned to paid", "paid", DbHarness.latestOrderFinancialStatus(db))
                    })
                }
            }
        )

    def insufficientStockRollbackSpec(): Result[String, JourneyReport] \ IO =
        SpecSupport.runShopJourney(
            "Atomic Checkout, Payments & Transactional Outbox",
            "If concurrent purchases reduce stock below cart quantity before settlement, checkout aborts with 409 Conflict and zero partial side effects",
            "Insufficient-Stock Atomic Rollback Fact Sheet",
            (db, app) -> {
                Spec.tag("checkout");
                Spec.tag("atomicity");
                region rc {
                    let ada = TestSession.make(rc);
                    Spec.givenStep("Ada places 3 bags in cart before concurrent depletion reduces stock to 1", ada, () -> {
                        let _ = DbHarness.loginAs("ada@example.com", "coffee123", app, ada);
                        let _ = TestSession.get("/", app, ada);
                        let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "3") :: Nil, app, ada);
                        let _ = TestSession.get("/checkout", app, ada);
                        DbHarness.forceProductStock(db, 1i64, 1)
                    });

                    let ordersBefore = DbHarness.orderCount(db);
                    let stockBefore = DbHarness.variantStock(db, 1i64);

                    Spec.whenStep("Ada submits /checkout when cart quantity (3) exceeds remaining stock (1)", ada, () -> {
                        let rConflict = TestSession.postFormWithCsrf("/checkout",
                            ("shipping_name", "Ada Lovelace") :: ("address", "12 Engine Way") ::
                            ("city", "Portland") :: ("region", "OR") :: ("postal_code", "97209") :: ("country", "United States") :: Nil, app, ada);
                        Spec.expectStatus("Checkout stock conflict response", 409, rConflict)
                    });

                    Spec.check("Transaction rolled back completely with zero orders, zero stock change, and preserved cart", () -> {
                        Spec.expectDelta64("Persisted SQLite orders", ordersBefore, DbHarness.orderCount(db), 0i64);
                        Spec.expectDelta("Remaining warehouse stock", stockBefore, DbHarness.variantStock(db, 1i64), 0);
                        Spec.expectEq("Customer cart preserved for adjustment", 3, SpecSupport.cartItemCount(db, "user:1"));
                        Spec.expectEq("Outbound confirmation emails sent", 0, List.length(DbHarness.drainJobs(db)))
                    })
                }
            }
        )

}
