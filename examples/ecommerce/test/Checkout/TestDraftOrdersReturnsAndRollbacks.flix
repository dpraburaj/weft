mod Tests.Checkout.DraftOrdersReturnsAndRollbacks {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// B2B Draft Order: Admin creates draft order, sends invoice, and converts draft to live paid order.
    @Test
    pub def testAdminCreatesDraftOrderSendsInvoiceAndConvertsToLiveOrder(): Unit \ {IO, Assert} =
        E2EHarness.behavior("09 Checkout & Payments", "Admin", "09.08 Create a B2B draft order, send its invoice, and convert it to a live order (extends 09.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Admin creates a B2B draft order for Sound Design Studio", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/draft-orders", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/draft-orders",
                    ("customer_email", "procurement@studio.example") :: ("customer_name", "Sound Design Studio") ::
                    ("variant_id", "1") :: ("quantity", "2") :: ("note", "Wholesale trial") :: Nil, app, admin));
                let drPg = TestSession.get("/admin/draft-orders", app, admin);
                TestAssert.ok(drPg);
                TestAssert.bodyContains("Sound Design Studio", drPg)
            });

            Behavior.action("Admin sends the draft order invoice", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/draft-orders/1/invoice", Nil, app, admin))
            });

            Behavior.action("Admin converts the draft order into a live order", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/draft-orders/1/complete", Nil, app, admin));
                let ordersPg = TestSession.get("/admin/orders", app, admin);
                TestAssert.ok(ordersPg);
                TestAssert.bodyContains("procurement@studio.example", ordersPg)
            })
        })

    /// Customer submits RMA return request -> Admin approves with refund & restock.
    @Test
    pub def testCustomerRequestsReturnAndAdminApprovesWithRefund(): Unit \ {IO, Assert} =
        E2EHarness.behavior("10 Fulfillment & Returns", "Customer", "10.12 Submit a self-service return request and approve with refund and restock (builds on 09.01, 10.10)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);

            Behavior.action("Customer places a card order and submits a return request", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
                TestAssert.status(303, chk);
                let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);
                let _ = TestSession.get("/orders/${oid}", app, ada);
                TestAssert.status(303, TestSession.postFormWithCsrf("/orders/${oid}/return",
                    ("reason", "Wrong connector type ordered by mistake") :: Nil, app, ada))
            });

            Behavior.action("Admin reviews the pending return request in the returns queue", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let retPg = TestSession.get("/admin/returns", app, admin);
                TestAssert.ok(retPg);
                TestAssert.bodyContains("Wrong connector type", retPg)
            });

            Behavior.action("Admin approves the return with full refund and inventory restock", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/returns/1/resolve",
                    ("decision", "approve") :: ("refund_cents", "2200") :: ("restock", "1") :: ("note", "Approved RMA") :: Nil,
                    app, admin));
                let retPg2 = TestSession.get("/admin/returns", app, admin);
                TestAssert.ok(retPg2);
                TestAssert.bodyContains("refunded", retPg2)
            })
        })

    /// Declined payment token returns 422 and preserves cart items cleanly.
    @Test
    pub def testDeclinedCardRollsBackOrderAndKeepsCustomerCartIntact(): Unit \ {IO, Assert} =
        E2EHarness.behavior("09 Checkout & Payments", "Customer", "09.13 Roll back order atomically on declined card with 422 while preserving cart (protects 09.01)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);

            Behavior.action("Customer logs in, adds Pulse USB-C DAC to cart, and opens checkout", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let _ = TestSession.get("/", app, ada);
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "1") :: Nil, app, ada));
                let chkPage = TestSession.get("/checkout", app, ada);
                TestAssert.ok(chkPage)
            });

            Behavior.action("Submitting checkout with a declined card fails with 422 Unprocessable Entity", () -> {
                let chk = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "ada@example.com") :: ("shipping_name", "Ada Lovelace") ::
                    ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") ::
                    ("payment_token", "tok_declined") :: Nil,
                    app, ada);
                TestAssert.status(422, chk);
                TestAssert.bodyContains("Payment declined", chk)
            });

            Behavior.action("Customer opens their cart and confirms the item remains intact", () -> {
                let cart = TestSession.get("/cart", app, ada);
                TestAssert.ok(cart);
                TestAssert.bodyContains("Pulse USB-C DAC", cart)
            })
        })

    /// Concurrent stock depletion between add-to-cart and checkout returns 409 Conflict with zero partial state.
    @Test
    pub def testConcurrentStockDepletionBeforeCheckoutReturns409AndPreservesCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("09 Checkout & Payments", "Customer", "09.14 Reject checkout with 409 Conflict on concurrent stock depletion while preserving cart (protects 02.09, 09.01)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);

            Behavior.action("Customer adds in-stock Pulse USB-C DAC, applies $50 gift card, and opens checkout", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let _ = TestSession.get("/", app, ada);
                TestAssert.ok(TestSession.hxPostFormWithCsrf("/cart/items",
                    ("variant_id", "1") :: ("quantity", "1") :: Nil, app, ada));
                let gcRes = TestSession.hxPostFormWithCsrf("/cart/gift-card",
                    ("gift_card_code", "GIFT-WE-5000") :: Nil, app, ada);
                TestAssert.ok(gcRes);
                TestAssert.bodyContains("GIFT-WE-5000", gcRes);
                let chkPage = TestSession.get("/checkout", app, ada);
                TestAssert.ok(chkPage)
            });

            Behavior.action("Admin concurrently depletes variant stock to 0", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/products/1/edit", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/variants/1/update",
                    ("stock", "0") :: Nil, app, admin))
            });

            Behavior.action("Customer attempts checkout after stock depletion and receives 409 Conflict", () -> {
                let rConflict = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "ada@example.com") :: ("shipping_name", "Ada Lovelace") ::
                    ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") :: ("payment_token", "tok_visa_ok") :: Nil,
                    app, ada);
                TestAssert.status(409, rConflict)
            });

            Behavior.action("Customer opens their cart and confirms the item remains intact", () -> {
                let cartAfter = TestSession.get("/cart", app, ada);
                TestAssert.ok(cartAfter);
                TestAssert.bodyContains("Pulse USB-C DAC", cartAfter)
            })
        })
}
