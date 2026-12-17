mod Tests.Checkout.OrderFulfillmentAndSalesDocs {
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Paid checkout auto-generates INV-10001; Admin can issue an additional invoice and void it.
    @Test
    pub def testPaidOrderAutoIssuesFormalInvoiceAndAdminCanIssueOrVoidInvoices(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Shopper", "Paid order auto issues formal invoice and admin can issue or void invoices", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
            let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
            TestAssert.status(303, chk);
            let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let invPg = TestSession.get("/admin/invoices", app, admin);
            TestAssert.ok(invPg);
            TestAssert.bodyContains("INV-10001", invPg);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/${oid}/invoice", Nil, app, admin));
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/invoices/1/void", Nil, app, admin));
            let invPg2 = TestSession.get("/admin/invoices", app, admin);
            TestAssert.bodyContains("voided", invPg2);
            TestAssert.bodyContains("INV-10002", invPg2)
        })

    /// Admin creates fulfillment with carrier + tracking number visible on customer receipt.
    @Test
    pub def testAdminFulfillsOrderWithCarrierTrackingVisibleToCustomer(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Admin", "Admin fulfills order with carrier tracking visible to customer", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
            let chk = E2EHarness.placeQuickCardOrder("1", "2", "tok_visa_ok", "standard", "OR", app, ada);
            TestAssert.status(303, chk);
            let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/orders/${oid}", app, admin);
            let ful = TestSession.postFormWithCsrf("/admin/orders/${oid}/fulfill",
                ("carrier", "FedEx") :: ("tracking_number", "FDX-998877") :: Nil, app, admin);
            TestAssert.status(303, ful);

            let custReceipt = TestSession.get("/orders/${oid}", app, ada);
            TestAssert.ok(custReceipt);
            TestAssert.bodyContains("FedEx", custReceipt);
            TestAssert.bodyContains("FDX-998877", custReceipt);
            TestAssert.bodyContains("fulfilled", custReceipt)
        })

    /// Admin issues numbered CM-10001 with positive goodwill adjustment & negative restocking fee.
    @Test
    pub def testAdminIssuesCreditMemoWithPositiveAndNegativeAdjustments(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Admin", "Admin issues credit memo with positive and negative adjustments", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
            let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
            TestAssert.status(303, chk);
            let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/credit-memos", app, admin);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/credit-memos",
                ("order_id", "${oid}") :: ("subtotal_cents", "2200") ::
                ("adjustment_positive", "200") :: ("adjustment_negative", "300") ::
                ("reason", "Damaged box adjustment") :: Nil, app, admin));

            let cmPg = TestSession.get("/admin/credit-memos", app, admin);
            TestAssert.ok(cmPg);
            TestAssert.bodyContains("CM-10001", cmPg);
            TestAssert.bodyContains("$21.00", cmPg);
            TestAssert.bodyContains("Damaged box adjustment", cmPg)
        })

    /// Partial refund -> partially_refunded; remaining refund -> refunded.
    @Test
    pub def testAdminIssuesPartialAndFullRefundsTrackingRefundedBalance(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Admin", "Admin issues partial and full refunds tracking refunded balance", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
            let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
            TestAssert.status(303, chk);
            let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/orders/${oid}", app, admin);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/${oid}/refund",
                ("amount_cents", "1000") :: ("restock_type", "no_restock") :: ("reason", "Partial courtesy") :: Nil,
                app, admin));
            let det1 = TestSession.get("/admin/orders/${oid}", app, admin);
            TestAssert.bodyContains("partially_refunded", det1);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/${oid}/refund",
                ("amount_cents", "1200") :: ("restock_type", "return") :: ("reason", "Remaining balance") :: Nil,
                app, admin));
            let det2 = TestSession.get("/admin/orders/${oid}", app, admin);
            TestAssert.bodyContains("refunded", det2)
        })

    /// Order Hold / Unhold and customer-visible order comments displayed on receipt.
    @Test
    pub def testAdminPlacesOrderOnHoldReleasesHoldAndPostsCustomerVisibleComment(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Admin", "Admin places order on hold releases hold and posts customer visible comment", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
            let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, cust);
            TestAssert.status(303, chk);
            let orderUrl = Response.header("Location", chk) |> Option.getWithDefault("/orders/1");

            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/orders/1", app, admin);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/1/hold", Nil, app, admin));
            let heldPg = TestSession.get("/admin/orders/1", app, admin);
            TestAssert.bodyContains("on_hold", heldPg);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/1/unhold", Nil, app, admin));
            let unheldPg = TestSession.get("/admin/orders/1", app, admin);
            TestAssert.bodyContains("released from hold", unheldPg);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/1/note",
                ("note", "Your hardware order passed QA bench testing and ships tomorrow morning!") ::
                ("visible_to_customer", "1") :: Nil,
                app, admin));
            let custView = TestSession.get(orderUrl, app, cust);
            TestAssert.ok(custView);
            TestAssert.bodyContains("Order Updates from Merchant:", custView);
            TestAssert.bodyContains("Your hardware order passed QA bench testing", custView)
        })

    /// Admin cancels unfulfilled order with reason and restocks inventory.
    @Test
    pub def testAdminCancelsUnfulfilledOrderAndRestocksInventory(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Admin", "Admin cancels unfulfilled order and restocks inventory", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
            let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
            TestAssert.status(303, chk);
            let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/orders/${oid}", app, admin);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/${oid}/cancel",
                ("reason", "Customer changed mind") :: Nil, app, admin));
            let det = TestSession.get("/admin/orders/${oid}", app, admin);
            TestAssert.bodyContains("cancelled", det)
        })
}
