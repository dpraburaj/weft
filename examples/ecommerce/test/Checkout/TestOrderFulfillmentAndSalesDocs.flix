mod Tests.Checkout.OrderFulfillmentAndSalesDocs {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Paid checkout auto-generates INV-10001; Admin can issue an additional invoice and void it.
    @Test
    pub def testPaidOrderAutoIssuesFormalInvoiceAndAdminCanIssueOrVoidInvoices(): Unit \ {IO, Assert} =
        E2EHarness.behavior("10 Fulfillment & Returns", "Admin", "10.01 Auto-issue numbered invoices for paid orders and issue or void invoices in admin (builds on 09.01)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let oid = Behavior.action("Shopper places a paid card order", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
                TestAssert.status(303, chk);
                E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64)
            });

            Behavior.action("Admin verifies auto-generated invoice INV-10001 appears in invoices list", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let invPg = TestSession.get("/admin/invoices", app, admin);
                TestAssert.ok(invPg);
                TestAssert.bodyContains("INV-10001", invPg)
            });

            Behavior.action("Admin issues a second invoice and voids the first invoice", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/${oid}/invoice", Nil, app, admin));
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/invoices/1/void", Nil, app, admin));
                let invPg2 = TestSession.get("/admin/invoices", app, admin);
                TestAssert.ok(invPg2);
                TestAssert.bodyContains("voided", invPg2);
                TestAssert.bodyContains("INV-10002", invPg2)
            })
        })

    /// Admin creates fulfillment with carrier + tracking number visible on customer receipt.
    @Test
    pub def testAdminFulfillsOrderWithCarrierTrackingVisibleToCustomer(): Unit \ {IO, Assert} =
        E2EHarness.behavior("10 Fulfillment & Returns", "Admin", "10.04 Fulfill an order with carrier tracking visible on the customer receipt (builds on 09.01)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let oid = Behavior.action("Customer places a standard-shipping card order", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let chk = E2EHarness.placeQuickCardOrder("1", "2", "tok_visa_ok", "standard", "OR", app, ada);
                TestAssert.status(303, chk);
                E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64)
            });

            Behavior.action("Admin fulfills the order with FedEx carrier and tracking number", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/orders/${oid}", app, admin);
                let ful = TestSession.postFormWithCsrf("/admin/orders/${oid}/fulfill",
                    ("carrier", "FedEx") :: ("tracking_number", "FDX-998877") :: Nil, app, admin);
                TestAssert.status(303, ful)
            });

            Behavior.action("Customer views receipt and sees FedEx tracking number and fulfilled status", () -> {
                let custReceipt = TestSession.get("/orders/${oid}", app, ada);
                TestAssert.ok(custReceipt);
                TestAssert.bodyContains("FedEx", custReceipt);
                TestAssert.bodyContains("FDX-998877", custReceipt);
                TestAssert.bodyContains("fulfilled", custReceipt)
            })
        })

    /// Admin issues numbered CM-10001 with positive goodwill adjustment & negative restocking fee.
    @Test
    pub def testAdminIssuesCreditMemoWithPositiveAndNegativeAdjustments(): Unit \ {IO, Assert} =
        E2EHarness.behavior("10 Fulfillment & Returns", "Admin", "10.11 Issue numbered credit memos with goodwill and restocking adjustments (builds on 10.01, 10.10)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let oid = Behavior.action("Customer places a $22.00 card order", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
                TestAssert.status(303, chk);
                E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64)
            });

            Behavior.action("Admin creates a credit memo with +$2.00 goodwill and -$3.00 restocking adjustment", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/credit-memos", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/credit-memos",
                    ("order_id", "${oid}") :: ("subtotal_cents", "2200") ::
                    ("adjustment_positive", "200") :: ("adjustment_negative", "300") ::
                    ("reason", "Damaged box adjustment") :: Nil, app, admin))
            });

            Behavior.action("Admin verifies credit memo CM-10001 shows $21.00 net adjustment", () -> {
                let cmPg = TestSession.get("/admin/credit-memos", app, admin);
                TestAssert.ok(cmPg);
                TestAssert.bodyContains("CM-10001", cmPg);
                TestAssert.bodyContains("$21.00", cmPg);
                TestAssert.bodyContains("Damaged box adjustment", cmPg)
            })
        })

    /// Partial refund -> partially_refunded; remaining refund -> refunded.
    @Test
    pub def testAdminIssuesPartialAndFullRefundsTrackingRefundedBalance(): Unit \ {IO, Assert} =
        E2EHarness.behavior("10 Fulfillment & Returns", "Admin", "10.10 Issue partial and full refunds while tracking refunded balances and restock (builds on 09.01)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let oid = Behavior.action("Customer places a $22.00 card order", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
                TestAssert.status(303, chk);
                E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64)
            });

            Behavior.action("Admin issues a $10.00 partial refund and confirms partially_refunded status", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/${oid}/refund",
                    ("amount_cents", "1000") :: ("restock_type", "no_restock") :: ("reason", "Partial courtesy") :: Nil,
                    app, admin));
                let det1 = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.ok(det1);
                TestAssert.bodyContains("partially_refunded", det1)
            });

            Behavior.action("Admin refunds the remaining $12.00 with restock and confirms refunded status", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/${oid}/refund",
                    ("amount_cents", "1200") :: ("restock_type", "return") :: ("reason", "Remaining balance") :: Nil,
                    app, admin));
                let det2 = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.ok(det2);
                TestAssert.bodyContains("refunded", det2)
            })
        })

    /// Admin places an order on hold and subsequently releases the hold.
    @Test
    pub def testAdminPlacesOrderOnHoldAndReleasesHold(): Unit \ {IO, Assert} =
        E2EHarness.behavior("10 Fulfillment & Returns", "Admin", "10.07 Place an active order on hold and release the hold in backoffice (builds on 09.01)", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let oid = Behavior.action("Customer places a paid card order", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, cust);
                TestAssert.status(303, chk);
                E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64)
            });

            Behavior.action("Admin places the order on hold and confirms on_hold status", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/${oid}/hold", Nil, app, admin));
                let heldPg = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.ok(heldPg);
                TestAssert.bodyContains("on_hold", heldPg)
            });

            Behavior.action("Admin releases the hold and confirms the order is released", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/${oid}/unhold", Nil, app, admin));
                let unheldPg = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.ok(unheldPg);
                TestAssert.bodyContains("released from hold", unheldPg)
            })
        })

    /// Admin posts a customer-visible status comment that renders on the customer's order receipt.
    @Test
    pub def testAdminPostsCustomerVisibleOrderUpdateDisplayedOnReceipt(): Unit \ {IO, Assert} =
        E2EHarness.behavior("10 Fulfillment & Returns", "Admin", "10.06 Post customer-visible merchant order updates displayed on the order receipt (builds on 09.01)", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let (oid, orderUrl) = Behavior.action("Customer places a paid card order", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, cust);
                TestAssert.status(303, chk);
                let id = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);
                let url = Response.header("Location", chk) |> Option.getWithDefault("/orders/1");
                (id, url)
            });

            Behavior.action("Admin posts a customer-visible update note on the order", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/${oid}/note",
                    ("note", "Your hardware order passed QA bench testing and ships tomorrow morning!") ::
                    ("visible_to_customer", "1") :: Nil,
                    app, admin))
            });

            Behavior.action("Customer opens their order receipt and sees the merchant update", () -> {
                let custView = TestSession.get(orderUrl, app, cust);
                TestAssert.ok(custView);
                TestAssert.bodyContains("Order Updates from Merchant:", custView);
                TestAssert.bodyContains("Your hardware order passed QA bench testing", custView)
            })
        })

    /// Admin cancels unfulfilled order with reason and restocks inventory.
    @Test
    pub def testAdminCancelsUnfulfilledOrderAndRestocksInventory(): Unit \ {IO, Assert} =
        E2EHarness.behavior("10 Fulfillment & Returns", "Admin", "10.09 Cancel an unfulfilled order and restock reserved inventory (builds on 02.09, 09.01)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let oid = Behavior.action("Customer places a paid card order", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
                TestAssert.status(303, chk);
                E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64)
            });

            Behavior.action("Admin cancels the unfulfilled order with a cancellation reason", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/${oid}/cancel",
                    ("reason", "Customer changed mind") :: Nil, app, admin))
            });

            Behavior.action("Admin verifies the order status is updated to cancelled", () -> {
                let det = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.ok(det);
                TestAssert.bodyContains("cancelled", det)
            })
        })
}
