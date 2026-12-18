mod Tests.Checkout.DraftOrdersReturnsAndRollbacks {
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// B2B Draft Order: Admin creates draft order, sends invoice, and converts draft to live paid order.
    @Test
    pub def testAdminCreatesDraftOrderSendsInvoiceAndConvertsToLiveOrder(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Admin", "Admin creates draft order sends invoice and converts to live order", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/draft-orders", app, admin);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/draft-orders",
                ("customer_email", "procurement@studio.example") :: ("customer_name", "Sound Design Studio") ::
                ("variant_id", "1") :: ("quantity", "2") :: ("note", "Wholesale trial") :: Nil, app, admin));
            let drPg = TestSession.get("/admin/draft-orders", app, admin);
            TestAssert.bodyContains("Sound Design Studio", drPg);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/draft-orders/1/invoice", Nil, app, admin));
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/draft-orders/1/complete", Nil, app, admin));
            let ordersPg = TestSession.get("/admin/orders", app, admin);
            TestAssert.bodyContains("procurement@studio.example", ordersPg)
        })

    /// Customer submits RMA return request -> Admin approves with refund & restock.
    @Test
    pub def testCustomerRequestsReturnAndAdminApprovesWithRefund(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Customer", "Customer requests return and admin approves with refund", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
            let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
            TestAssert.status(303, chk);
            let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

            let _ = TestSession.get("/orders/${oid}", app, ada);
            TestAssert.status(303, TestSession.postFormWithCsrf("/orders/${oid}/return",
                ("reason", "Wrong connector type ordered by mistake") :: Nil, app, ada));

            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let retPg = TestSession.get("/admin/returns", app, admin);
            TestAssert.ok(retPg);
            TestAssert.bodyContains("Wrong connector type", retPg);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/returns/1/resolve",
                ("decision", "approve") :: ("refund_cents", "2200") :: ("restock", "1") :: ("note", "Approved RMA") :: Nil,
                app, admin));
            let retPg2 = TestSession.get("/admin/returns", app, admin);
            TestAssert.bodyContains("refunded", retPg2)
        })

    /// Declined payment token returns 422 and preserves cart items cleanly.
    @Test
    pub def testDeclinedCardRollsBackOrderAndKeepsCustomerCartIntact(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Customer", "Declined card rolls back order and keeps customer cart intact", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
            let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_declined", "pickup", "OR", app, ada);
            TestAssert.status(422, chk);
            TestAssert.bodyContains("Payment declined", chk);

            let cart = TestSession.get("/cart", app, ada);
            TestAssert.ok(cart);
            TestAssert.bodyContains("Pulse USB-C DAC", cart)
        })

    /// Concurrent stock depletion between add-to-cart and checkout returns 409 Conflict with zero partial state.
    @Test
    pub def testConcurrentStockDepletionBeforeCheckoutReturns409AndPreservesCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Customer", "Concurrent stock depletion before checkout returns 409 and preserves cart", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);

            Behavior.action("Customer adds in-stock Pulse USB-C DAC and applies $50 gift card", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let _ = TestSession.get("/", app, ada);
                TestAssert.ok(TestSession.hxPostFormWithCsrf("/cart/items",
                    ("variant_id", "1") :: ("quantity", "1") :: Nil, app, ada));
                let gcRes = TestSession.hxPostFormWithCsrf("/cart/gift-card",
                    ("gift_card_code", "GIFT-WE-5000") :: Nil, app, ada);
                TestAssert.ok(gcRes);
                TestAssert.bodyContains("GIFT-WE-5000", gcRes)
            });

            Behavior.action("Admin concurrently depletes variant stock to 0", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/products/1/edit", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/variants/1/update",
                    ("stock", "0") :: Nil, app, admin))
            });

            Behavior.action("Customer attempts checkout and gets 409 Conflict while cart stays intact", () -> {
                let _ = TestSession.get("/checkout", app, ada);
                let rConflict = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "ada@example.com") :: ("shipping_name", "Ada Lovelace") ::
                    ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") :: ("payment_token", "tok_visa_ok") :: Nil,
                    app, ada);
                TestAssert.status(409, rConflict);

                let cartAfter = TestSession.get("/cart", app, ada);
                TestAssert.ok(cartAfter);
                TestAssert.bodyContains("Pulse USB-C DAC", cartAfter)
            })
        })
}
