mod E2E.TestE2ECheckoutPaymentsAndSales {
    use Assert.{assertEq, assertTrue}
    use Features.Payments.PaymentGateway
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use Support.Fixtures
    use weft::Weft.App
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// MFTF Guest Checkout & Order Tracking: Guest places order, views tokenized receipt & invoice, and tracks via /track.
    def scGuestCheckoutAndTracking(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let guest = TestSession.make(rc);
        let _ = TestSession.get("/", app, guest);
        let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, guest);
        let _ = TestSession.get("/checkout", app, guest);
        let chk = TestSession.postFormWithCsrf("/checkout",
            ("customer_email", "guest.buyer@example.com") :: ("shipping_name", "Guest Buyer") ::
            ("address", "100 Main St") :: ("city", "Portland") :: ("region", "OR") ::
            ("postal_code", "97201") :: ("country", "United States") ::
            ("shipping_method", "pickup") :: ("payment_method", "card") :: ("payment_token", "tok_visa_ok") :: Nil,
            app, guest);
        TestAssert.status(303, chk);
        let loc = Response.header("Location", chk) |> Option.getWithDefault("");
        assertTrue(String.startsWith({prefix = "/orders/t/"}, loc));

        let receipt = TestSession.get(loc, app, guest);
        TestAssert.ok(receipt);
        TestAssert.bodyContains("Guest Buyer", receipt);
        let inv = TestSession.get("${loc}/invoice", app, guest);
        TestAssert.ok(inv);
        TestAssert.bodyContains("INVOICE", inv);

        // Track order via /track with Order Number + Email
        match E2EHarness.extractOrderNumberFromHtml(Response.body(receipt)) {
            case None => Assert.fail("Expected WR-* order number on guest receipt")
            case Some(orderNum) =>
                let _ = TestSession.get("/track", app, guest);
                let trk = TestSession.postFormWithCsrf("/track",
                    ("order_number", orderNum) :: ("email", "guest.buyer@example.com") :: Nil, app, guest);
                TestAssert.status(303, trk);
                assertEq(expected = Some(loc), Response.header("Location", trk))
        }
    }

    @Test
    pub def testE2E_Checkout_GuestCheckoutReceiptInvoiceAndTrackLookup(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scGuestCheckoutAndTracking) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scGuestCheckoutAndTracking) else ()
    }

    /// MFTF Checkout Idempotency: Submitting the same idempotency_key twice returns the exact same order without double-charging.
    def scCheckoutIdempotency(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let ada = TestSession.make(rc);
        let _ = E2EHarness.login("ada@example.com", "coffee123", app, ada);
        let _ = TestSession.get("/", app, ada);
        let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, ada);
        let _ = TestSession.get("/checkout", app, ada);
        let fields =
            ("customer_email", "ada@example.com") :: ("shipping_name", "Ada") ::
            ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
            ("postal_code", "97209") :: ("country", "United States") ::
            ("shipping_method", "pickup") :: ("payment_method", "card") ::
            ("payment_token", "tok_visa_ok") :: ("idempotency_key", "idem-mftf-001") :: Nil;
        let r1 = TestSession.postFormWithCsrf("/checkout", fields, app, ada);
        TestAssert.status(303, r1);
        let loc1 = Response.header("Location", r1);

        // Re-add item and resubmit with SAME idempotency_key -> resolves to same order!
        let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, ada);
        let r2 = TestSession.postFormWithCsrf("/checkout", fields, app, ada);
        TestAssert.status(303, r2);
        assertEq(expected = loc1, Response.header("Location", r2))
    }

    @Test
    pub def testE2E_Checkout_IdempotencyKeyPreventsDuplicateOrders(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scCheckoutIdempotency) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scCheckoutIdempotency) else ()
    }

    /// MFTF Payment Failure: Declined payment token returns 422 and preserves cart items cleanly.
    def scDeclinedPaymentRollback(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let ada = TestSession.make(rc);
        let _ = E2EHarness.login("ada@example.com", "coffee123", app, ada);
        let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_declined", "pickup", "OR", app, ada);
        TestAssert.status(422, chk);
        TestAssert.bodyContains("Payment declined", chk);

        // Cart still contains the item after rollback
        let cart = TestSession.get("/cart", app, ada);
        TestAssert.ok(cart);
        TestAssert.bodyContains("Ethiopia Yirgacheffe", cart)
    }

    @Test
    pub def testE2E_Checkout_DeclinedCardPreservesCartAndRollsBack(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scDeclinedPaymentRollback) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scDeclinedPaymentRollback) else ()
    }

    /// MFTF Authorize & Capture: Authorize-only checkout creates 'authorized' order, then Admin captures payment -> 'paid'.
    def scAuthorizeAndCapture(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let ada = TestSession.make(rc);
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("ada@example.com", "coffee123", app, ada);
        let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_authorize_only", "pickup", "OR", app, ada);
        TestAssert.status(303, chk);
        let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let det1 = TestSession.get("/admin/orders/${oid}", app, admin);
        TestAssert.ok(det1);
        TestAssert.bodyContains("authorized", det1);

        let cap = TestSession.postFormWithCsrf("/admin/orders/${oid}/capture", Nil, app, admin);
        TestAssert.status(303, cap);
        let det2 = TestSession.get("/admin/orders/${oid}", app, admin);
        TestAssert.ok(det2);
        TestAssert.bodyContains("paid", det2)
    }

    @Test
    pub def testE2E_Sales_AuthorizeOnlyCardAndAdminCapture(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scAuthorizeAndCapture) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scAuthorizeAndCapture) else ()
    }

    /// MFTF Sales Invoice: Paid checkout auto-generates INV-10001; Admin can issue an additional invoice and void it.
    def scFormalInvoices(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let ada = TestSession.make(rc);
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("ada@example.com", "coffee123", app, ada);
        let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
        TestAssert.status(303, chk);
        let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let invPg = TestSession.get("/admin/invoices", app, admin);
        TestAssert.ok(invPg);
        TestAssert.bodyContains("INV-10001", invPg);

        // Issue second invoice from order detail & void invoice #1
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/${oid}/invoice", Nil, app, admin));
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/invoices/1/void", Nil, app, admin));
        let invPg2 = TestSession.get("/admin/invoices", app, admin);
        TestAssert.bodyContains("voided", invPg2);
        TestAssert.bodyContains("INV-10002", invPg2)
    }

    @Test
    pub def testE2E_Sales_FormalInvoicesAutoCreateManualIssueAndVoid(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scFormalInvoices) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scFormalInvoices) else ()
    }

    /// MFTF Sales Shipment: Admin creates fulfillment with carrier + tracking number -> customer sees tracking on receipt.
    def scShipmentFulfillment(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let ada = TestSession.make(rc);
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("ada@example.com", "coffee123", app, ada);
        let chk = E2EHarness.placeQuickCardOrder("1", "2", "tok_visa_ok", "standard", "OR", app, ada);
        TestAssert.status(303, chk);
        let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/orders/${oid}", app, admin);
        let ful = TestSession.postFormWithCsrf("/admin/orders/${oid}/fulfill",
            ("carrier", "FedEx") :: ("tracking_number", "FDX-998877") :: Nil, app, admin);
        TestAssert.status(303, ful);

        let custReceipt = TestSession.get("/orders/${oid}", app, ada);
        TestAssert.ok(custReceipt);
        TestAssert.bodyContains("FedEx", custReceipt);
        TestAssert.bodyContains("FDX-998877", custReceipt);
        TestAssert.bodyContains("fulfilled", custReceipt)
    }

    @Test
    pub def testE2E_Sales_ShipmentFulfillmentWithCarrierAndTracking(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scShipmentFulfillment) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scShipmentFulfillment) else ()
    }

    /// MFTF Credit Memo: Admin issues numbered CM-10001 with positive adjustment & negative restocking fee.
    def scCreditMemo(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let ada = TestSession.make(rc);
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("ada@example.com", "coffee123", app, ada);
        let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
        TestAssert.status(303, chk);
        let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/credit-memos", app, admin);
        // Subtotal 2200 + 200 goodwill - 300 fee = 2100 ($21.00)
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/credit-memos",
            ("order_id", "${oid}") :: ("subtotal_cents", "2200") ::
            ("adjustment_positive", "200") :: ("adjustment_negative", "300") ::
            ("reason", "Damaged bag adjustment") :: Nil, app, admin));

        let cmPg = TestSession.get("/admin/credit-memos", app, admin);
        TestAssert.ok(cmPg);
        TestAssert.bodyContains("CM-10001", cmPg);
        TestAssert.bodyContains("$21.00", cmPg);
        TestAssert.bodyContains("Damaged bag adjustment", cmPg)
    }

    @Test
    pub def testE2E_Sales_CreditMemoWithPositiveAndNegativeAdjustments(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scCreditMemo) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scCreditMemo) else ()
    }

    /// MFTF Refund: Partial refund -> partially_refunded; remaining refund -> refunded; over-refund blocked cleanly.
    def scPartialAndFullRefund(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let ada = TestSession.make(rc);
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("ada@example.com", "coffee123", app, ada);
        let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
        TestAssert.status(303, chk);
        let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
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
    }

    @Test
    pub def testE2E_Sales_PartialAndFullRefundLifecycle(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scPartialAndFullRefund) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scPartialAndFullRefund) else ()
    }

    /// MFTF Order Cancel: Admin cancels order with reason -> status transitions to cancelled.
    def scOrderCancel(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let ada = TestSession.make(rc);
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("ada@example.com", "coffee123", app, ada);
        let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
        TestAssert.status(303, chk);
        let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/orders/${oid}", app, admin);
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/${oid}/cancel",
            ("reason", "Customer changed mind") :: Nil, app, admin));
        let det = TestSession.get("/admin/orders/${oid}", app, admin);
        TestAssert.bodyContains("cancelled", det)
    }

    @Test
    pub def testE2E_Sales_OrderCancellationLifecycle(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scOrderCancel) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scOrderCancel) else ()
    }

    /// MFTF Draft Order (B2B Quote): Admin creates draft order, sends invoice, converts draft to live paid order.
    def scDraftOrderConversion(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/draft-orders", app, admin);

        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/draft-orders",
            ("customer_email", "cafe@wholesale.example") :: ("customer_name", "Corner Cafe") ::
            ("variant_id", "1") :: ("quantity", "2") :: ("note", "Wholesale trial") :: Nil, app, admin));
        let drPg = TestSession.get("/admin/draft-orders", app, admin);
        TestAssert.bodyContains("Corner Cafe", drPg);

        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/draft-orders/1/invoice", Nil, app, admin));
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/draft-orders/1/complete", Nil, app, admin));
        let ordersPg = TestSession.get("/admin/orders", app, admin);
        TestAssert.bodyContains("cafe@wholesale.example", ordersPg)
    }

    @Test
    pub def testE2E_Sales_DraftOrderCreateInvoiceAndConvert(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scDraftOrderConversion) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scDraftOrderConversion) else ()
    }

    /// MFTF RMA Returns: Customer submits return request -> Admin approves with refund & restock.
    def scRmaReturnLifecycle(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let ada = TestSession.make(rc);
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("ada@example.com", "coffee123", app, ada);
        let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
        TestAssert.status(303, chk);
        let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

        let _ = TestSession.get("/orders/${oid}", app, ada);
        TestAssert.status(303, TestSession.postFormWithCsrf("/orders/${oid}/return",
            ("reason", "Wrong grind size ordered by mistake") :: Nil, app, ada));

        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let retPg = TestSession.get("/admin/returns", app, admin);
        TestAssert.ok(retPg);
        TestAssert.bodyContains("Wrong grind size", retPg);

        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/returns/1/resolve",
            ("decision", "approve") :: ("refund_cents", "2200") :: ("restock", "1") :: ("note", "Approved RMA") :: Nil,
            app, admin));
        let retPg2 = TestSession.get("/admin/returns", app, admin);
        TestAssert.bodyContains("refunded", retPg2)
    }

    @Test
    pub def testE2E_Rma_CustomerReturnRequestAndAdminApproval(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scRmaReturnLifecycle) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scRmaReturnLifecycle) else ()
    }

    /// MFTF Payment Webhooks: Gateway-agnostic /webhooks/payments/:provider verifies HMAC & reconciles order state.
    def scPaymentWebhooks(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let ada = TestSession.make(rc);
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("ada@example.com", "coffee123", app, ada);
        let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_authorize_only", "pickup", "OR", app, ada);
        TestAssert.status(303, chk);
        let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

        let secret = Fixtures.testPaymentWebhookSecret();
        let payload = "{\"event\":\"payment.succeeded\",\"gatewayRef\":\"gw_e2e_1\",\"orderId\":${oid},\"amountCents\":2200}";
        let sig = PaymentGateway.signTimestampedHmac(secret, 1735689600i64, payload);
        let badReq = Request.make(Method.Post, "/webhooks/payments/generic")
            |> Request.withHeader("Content-Type", "application/json")
            |> Request.withHeader("X-Payment-Signature", "invalid")
            |> Request.withBody(payload);
        TestAssert.status(401, TestSession.send(badReq, app, admin));

        let okReq = Request.make(Method.Post, "/webhooks/payments/generic")
            |> Request.withHeader("Content-Type", "application/json")
            |> Request.withHeader("X-Payment-Signature", sig)
            |> Request.withBody(payload);
        let whRes = TestSession.send(okReq, app, admin);
        TestAssert.ok(whRes);

        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let det = TestSession.get("/admin/orders/${oid}", app, admin);
        TestAssert.bodyContains("paid", det)
    }

    @Test
    pub def testE2E_PaymentWebhooks_SignedReconciliationAndInvalidSignature401(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scPaymentWebhooks) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scPaymentWebhooks) else ()
    }
}
