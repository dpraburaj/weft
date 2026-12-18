mod Tests.Checkout.GuestAndMultiCurrencyCheckout {
    use Assert.{assertEq, assertTrue}
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.App
    use weft::Weft.Behavior
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    def submitCheckoutFull(
        fields: List[(String, String)],
        app: App[ef],
        browser: TestSession[r]
    ): String \ ef + r + Assert = {
        let _ = TestSession.get("/checkout", app, browser);
        let r = TestSession.postFormWithCsrf("/checkout", fields, app, browser);
        TestAssert.status(303, r);
        match Response.header("Location", r) {
            case Some(loc) => loc
            case None      => { Assert.fail("Expected 303 redirect from /checkout"); "" }
        }
    }

    /// Guest places order, views tokenized receipt & invoice, and tracks via /track.
    @Test
    pub def testGuestCompletesCheckoutViewsReceiptInvoiceAndTracksOrder(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Guest", "Guest completes checkout views receipt invoice and tracks order", (_ctx, app) -> region rc {
            let guest = TestSession.make(rc);
            let loc = Behavior.action("Guest adds Pulse USB-C DAC and completes card checkout", () -> {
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
                let target = Response.header("Location", chk) |> Option.getWithDefault("");
                Behavior.verify("Redirects to private tokenized order URL (/orders/t/...)", String.startsWith({prefix = "/orders/t/"}, target));
                target
            });

            let receiptBody = Behavior.action("Guest views tokenized order receipt and printable invoice", () -> {
                let receipt = TestSession.get(loc, app, guest);
                TestAssert.ok(receipt);
                TestAssert.bodyContains("Guest Buyer", receipt);
                let inv = TestSession.get("${loc}/invoice", app, guest);
                TestAssert.ok(inv);
                TestAssert.bodyContains("INVOICE", inv);
                Response.body(receipt)
            });

            Behavior.action("Guest looks up order by order number and email on /track", () -> {
                match E2EHarness.extractOrderNumberFromHtml(receiptBody) {
                    case None => Assert.fail("Expected WE-* order number on guest receipt")
                    case Some(orderNum) =>
                        let _ = TestSession.get("/track", app, guest);
                        let trk = TestSession.postFormWithCsrf("/track",
                            ("order_number", orderNum) :: ("email", "guest.buyer@example.com") :: Nil, app, guest);
                        TestAssert.status(303, trk);
                        TestAssert.redirectsTo(loc, trk)
                }
            })
        })

    /// Submitting the same idempotency_key twice returns the exact same order without double-charging.
    @Test
    pub def testSubmittingSameIdempotencyKeyTwiceDoesNotCreateDuplicateOrder(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Shopper", "Submitting same idempotency key twice does not create duplicate order", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
            let _ = TestSession.get("/", app, ada);
            let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, ada);
            let _ = TestSession.get("/checkout", app, ada);
            let fields =
                ("customer_email", "ada@example.com") :: ("shipping_name", "Ada") ::
                ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
                ("postal_code", "97209") :: ("country", "United States") ::
                ("shipping_method", "pickup") :: ("payment_method", "card") ::
                ("payment_token", "tok_visa_ok") :: ("idempotency_key", "idem-checkout-001") :: Nil;
            let r1 = TestSession.postFormWithCsrf("/checkout", fields, app, ada);
            TestAssert.status(303, r1);
            let loc1 = Response.header("Location", r1);

            let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, ada);
            let r2 = TestSession.postFormWithCsrf("/checkout", fields, app, ada);
            TestAssert.status(303, r2);
            assertEq(expected = loc1, Response.header("Location", r2))
        })

    /// Multi-currency Store View persists EUR currency code, converted total & exchange rate onto placed order.
    @Test
    pub def testSwitchingToEuStoreViewPersistsEuroCurrencyAndExchangeRateOnOrder(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Shopper", "Switching to EU store view persists euro currency and exchange rate on order", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);
            let _ = TestSession.get("/", app, s);

            TestAssert.status(303, TestSession.postFormWithCsrf("/store/switch",
                ("store_view", "eu") :: ("return_to", "/") :: Nil, app, s));
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "1") :: Nil, app, s));

            let loc = submitCheckoutFull(
                ("customer_email", "eu@example.com") :: ("shipping_name", "EU Buyer") ::
                ("address", "10 Strasse") :: ("city", "Portland") :: ("region", "OR") ::
                ("postal_code", "97209") :: ("country", "United States") ::
                ("shipping_method", "pickup") :: ("payment_method", "card") ::
                ("payment_token", "tok_visa_ok") :: Nil,
                app, s
            );
            let receipt = TestSession.get(loc, app, s);
            TestAssert.ok(receipt);
            TestAssert.bodyContains("EUR", receipt);
            TestAssert.bodyContains("€20.24", receipt);
            TestAssert.bodyContains("9200 bps", receipt)
        })

    /// Separate billing vs shipping addresses persisted and displayed on order receipt.
    @Test
    pub def testGuestChecksOutWithSeparateBillingAndShippingAddresses(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Guest", "Guest checks out with separate billing and shipping addresses", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);
            let _ = TestSession.get("/", app, s);
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "1") :: Nil, app, s));

            let loc = submitCheckoutFull(
                ("customer_email", "corp@example.com") :: ("shipping_name", "Warehouse Receiving") ::
                ("address", "412 NW 11th Ave") :: ("city", "Portland") :: ("region", "OR") ::
                ("postal_code", "97209") :: ("country", "United States") ::
                ("billing_same_as_shipping", "0") ::
                ("billing_name", "Acme Finance Dept") :: ("billing_address", "500 Market St Suite 900") ::
                ("billing_city", "San Francisco") :: ("billing_region", "CA") ::
                ("billing_postal_code", "94105") :: ("billing_country", "United States") ::
                ("shipping_method", "pickup") :: ("payment_method", "card") ::
                ("payment_token", "tok_visa_ok") :: Nil,
                app, s
            );
            let receipt = TestSession.get(loc, app, s);
            TestAssert.ok(receipt);
            TestAssert.bodyContains("412 NW 11th Ave", receipt);
            TestAssert.bodyContains("Bill To:", receipt);
            TestAssert.bodyContains("Acme Finance Dept", receipt);
            TestAssert.bodyContains("500 Market St Suite 900", receipt)
        })

    /// Digital-only cart auto-waives shipping fee ($0.00) and physical shipping address fields.
    @Test
    pub def testDigitalOnlyOrderAutoWaivesShippingFeeAndPhysicalAddress(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout, Payments & Fulfillment", "Customer", "Digital only order auto waives shipping fee and physical address", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);
            let _ = TestSession.get("/products/qmk-firmware-dsp-manual", app, s);
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "11") :: ("quantity", "1") :: Nil, app, s));

            let coPg = TestSession.get("/checkout", app, s);
            TestAssert.ok(coPg);
            TestAssert.bodyContains("$14.00", coPg);

            let loc = submitCheckoutFull(
                ("customer_email", "digital@example.com") :: ("shipping_name", "Digital Reader") ::
                ("address", "") :: ("city", "") :: ("region", "") ::
                ("postal_code", "") :: ("country", "") ::
                ("shipping_method", "standard") :: ("payment_method", "card") ::
                ("payment_token", "tok_visa") :: Nil,
                app, s
            );
            let receipt = TestSession.get(loc, app, s);
            TestAssert.ok(receipt);
            TestAssert.bodyContains("QMK Firmware &amp; Audio DSP Manual", receipt);
            TestAssert.bodyContains("$14.00", receipt);
            TestAssert.bodyContains("FREE", receipt)
        })
}
