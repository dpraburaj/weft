mod Tests.Checkout.AbandonedCheckoutsAndOrderEdits {
    use Support.E2EHarness
    use weft::Weft.App
    use weft::Weft.Behavior
    use weft::Weft.Json
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    def extractOrderId(loc: String): String =
        String.stripPrefix({substr = "/orders/"}, loc) |> Option.getWithDefault("1")

    def findVariantIdBySku(slug: String, targetSku: String, app: App[IO], s: TestSession[r]): String \ {IO, r, Assert} = {
        let res = TestSession.get("/api/products/${slug}", app, s);
        TestAssert.ok(res);
        match Json.parse(Response.body(res)) {
            case Ok(j) =>
                match Json.getField("variants", j) {
                    case Some(Json.JArray(vs)) =>
                        let hit = List.find(v -> match Json.getField("sku", v) {
                            case Some(Json.JString(sk)) => sk == targetSku
                            case _ => false
                        }, vs);
                        match hit |> Option.flatMap(v -> Json.getField("id", v)) {
                            case Some(Json.JInt(vid)) => "${vid}"
                            case _ => { Assert.fail("SKU ${targetSku} not found in /api/products/${slug}"); "1" }
                        }
                    case _ => { Assert.fail("Missing variants array in /api/products/${slug}"); "1" }
                }
            case Err(e) => { Assert.fail("JSON parse failed: ${e}"); "1" }
        }
    }

    /// Shopper abandons checkout, admin sends recovery link, and fresh session recovers cart and completes purchase.
    @Test
    pub def testAbandonedCheckoutRecoveryRestoresCartAndMarksConverted(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout & Post-Purchase", "Shopper", "Abandoned checkout recovery restores cart and converts to an order", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let admin = TestSession.make(rc);
            let recoveryBrowser = TestSession.make(rc);

            let tok = Behavior.action("Shopper adds a DAC to cart and saves checkout progress before abandoning", () -> {
                let _ = TestSession.get("/", app, shopper);
                let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper);
                let saveRes = TestSession.postFormWithCsrf("/checkout/save-progress",
                    ("customer_email", "abandoner@example.com") :: Nil,
                    app, shopper);
                TestAssert.ok(saveRes);
                let bodyStr = Response.body(saveRes);
                match Json.parse(bodyStr) {
                    case Ok(j) =>
                        match Json.getField("recoveryToken", j) {
                            case Some(Json.JString(t)) => t
                            case _ => { Assert.fail("Missing recoveryToken in JSON: ${bodyStr}"); "" }
                        }
                    case Err(e) => { Assert.fail("Invalid JSON from save-progress: ${e}"); "" }
                }
            });

            Behavior.action("Admin reviews abandoned checkout and sends recovery link", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let listRes = TestSession.get("/admin/abandoned-checkouts", app, admin);
                TestAssert.ok(listRes);
                TestAssert.bodyContains("abandoner@example.com", listRes);
                TestAssert.bodyContains(tok, listRes);

                let sendRes = TestSession.postFormWithCsrf("/admin/abandoned-checkouts/1/recover", Nil, app, admin);
                TestAssert.status(303, sendRes);
                let afterSend = TestSession.get("/admin/abandoned-checkouts", app, admin);
                TestAssert.bodyContains("Recovery link sent", afterSend)
            });

            Behavior.action("Shopper opens recovery link in a fresh browser and completes checkout", () -> {
                let recRes = TestSession.get("/checkout/recover/${tok}", app, recoveryBrowser);
                TestAssert.status(303, recRes);
                let chkPage = TestSession.get("/checkout", app, recoveryBrowser);
                TestAssert.ok(chkPage);
                TestAssert.bodyContains("Your saved cart has been restored", chkPage);
                TestAssert.bodyContains("Pulse USB-C DAC", chkPage);

                let placeRes = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "abandoner@example.com") :: ("shipping_name", "Alex Guest") ::
                    ("address", "10 Recovery Rd") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") ::
                    ("payment_token", "tok_visa_ok") :: Nil,
                    app, recoveryBrowser);
                TestAssert.status(303, placeRes)
            });

            Behavior.action("Admin verifies abandoned checkout is marked recovered", () -> {
                let listAfter = TestSession.get("/admin/abandoned-checkouts", app, admin);
                TestAssert.ok(listAfter);
                TestAssert.bodyContains("recovered", listAfter)
            })
        })

    /// Admin edits line items on an unfulfilled order and is blocked from editing after fulfillment.
    @Test
    pub def testAdminEditsUnfulfilledOrderAndBlocksEditsAfterFulfillment(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout & Post-Purchase", "Merchant Admin", "Admin edits unfulfilled order items and blocks edits once fulfilled", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let oid = Behavior.action("Customer places an order for 1x Pulse USB-C DAC ($22.00)", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
                let _ = TestSession.get("/", app, cust);
                let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, cust);
                let _ = TestSession.get("/checkout", app, cust);
                let r = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "ada@example.com") :: ("shipping_name", "Ada Lovelace") ::
                    ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") ::
                    ("payment_token", "tok_visa_ok") :: Nil,
                    app, cust);
                TestAssert.status(303, r);
                extractOrderId(Response.header("Location", r) |> Option.getWithDefault("/orders/1"))
            });

            Behavior.action("Admin adds a Nova Studio IEM ($24.00) and updates DAC quantity to 2", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let iemVid = findVariantIdBySku("nova-studio-in-ear-monitors", "AUD-IEM-02", app, admin);
                let editPage = TestSession.get("/admin/orders/${oid}/edit", app, admin);
                TestAssert.ok(editPage);
                TestAssert.bodyContains("$22.00", editPage);

                let addRes = TestSession.postFormWithCsrf("/admin/orders/${oid}/edit/add",
                    ("variant_id", iemVid) :: ("quantity", "1") :: Nil,
                    app, admin);
                TestAssert.status(303, addRes);
                let afterAdd = TestSession.get("/admin/orders/${oid}/edit", app, admin);
                TestAssert.bodyContains("Nova Studio In-Ear Monitors", afterAdd);
                TestAssert.bodyContains("$46.00", afterAdd);

                let qtyRes = TestSession.postFormWithCsrf("/admin/orders/${oid}/edit/qty",
                    ("item_id", "1") :: ("quantity", "2") :: Nil,
                    app, admin);
                TestAssert.status(303, qtyRes);
                let afterQty = TestSession.get("/admin/orders/${oid}/edit", app, admin);
                TestAssert.bodyContains("$68.00", afterQty);

                let remRes = TestSession.postFormWithCsrf("/admin/orders/${oid}/edit/remove",
                    ("item_id", "2") :: Nil,
                    app, admin);
                TestAssert.status(303, remRes);
                let afterRem = TestSession.get("/admin/orders/${oid}/edit", app, admin);
                TestAssert.bodyContains("$44.00", afterRem)
            });

            Behavior.action("Admin fulfills the order and confirms further edits are rejected with 409", () -> {
                let _ = TestSession.get("/admin/orders/${oid}", app, admin);
                let fulRes = TestSession.postFormWithCsrf("/admin/orders/${oid}/fulfill",
                    ("carrier", "UPS") :: ("tracking_number", "1Z999EDIT") :: Nil,
                    app, admin);
                TestAssert.status(303, fulRes);

                let blockedRes = TestSession.postFormWithCsrf("/admin/orders/${oid}/edit/add",
                    ("variant_id", "1") :: ("quantity", "1") :: Nil,
                    app, admin);
                TestAssert.status(409, blockedRes)
            })
        })

    /// Admin processes a return variant exchange from Pro Kit ($72) to Standard ($22) and credits the $50 difference to Store Credit.
    @Test
    pub def testAdminProcessesReturnVariantExchangeAndCreditsPriceDifference(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout & Post-Purchase", "Merchant Admin", "Return variant exchange adjusts inventory and credits price difference to store credit", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let (stdVid, proVid, oid) = Behavior.action("Customer buys Pro Kit variant ($72.00) and requests a return", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
                let sv = findVariantIdBySku("pulse-usbc-dac-amp", "AUD-DAC-01", app, cust);
                let pv = findVariantIdBySku("pulse-usbc-dac-amp", "AUD-DAC-01-PRO", app, cust);
                let _ = TestSession.get("/", app, cust);
                let _ = TestSession.postFormWithCsrf("/cart/items", ("variant_id", pv) :: ("quantity", "1") :: Nil, app, cust);
                let _ = TestSession.get("/checkout", app, cust);
                let chk = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "ada@example.com") :: ("shipping_name", "Ada Lovelace") ::
                    ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") ::
                    ("payment_token", "tok_visa_ok") :: Nil,
                    app, cust);
                TestAssert.status(303, chk);
                let idStr = extractOrderId(Response.header("Location", chk) |> Option.getWithDefault("/orders/1"));
                let _ = TestSession.get("/orders/${idStr}", app, cust);
                let retRes = TestSession.postFormWithCsrf("/orders/${idStr}/return",
                    ("reason", "Prefer standard USB-C variant instead of Pro Kit") :: Nil,
                    app, cust);
                TestAssert.status(303, retRes);
                (sv, pv, idStr)
            });

            Behavior.action("Admin exchanges Pro Kit for Standard USB-C and auto-credits $50.00 store credit", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/returns", app, admin);
                let exRes = TestSession.postFormWithCsrf("/admin/returns/1/exchange",
                    ("returned_variant_id", proVid) :: ("exchange_variant_id", stdVid) :: ("quantity", "1") :: Nil,
                    app, admin);
                TestAssert.status(303, exRes);
                let afterRet = TestSession.get("/admin/returns", app, admin);
                TestAssert.ok(afterRet);
                TestAssert.bodyContains("Credited $50.00 to customer Store Credit", afterRet);
                let _ = oid;
                ()
            });

            Behavior.action("Customer sees the $50.00 exchange credit on their Account page", () -> {
                let acct = TestSession.get("/account", app, cust);
                TestAssert.ok(acct);
                TestAssert.bodyContains("$50.00", acct);
                TestAssert.bodyContains("exchange_credit", acct)
            })
        })

    /// Checkout tipping, UTM campaign attribution, printable packing slips (without prices), and bulk order tagging.
    @Test
    pub def testCheckoutTippingUtmAttributionPackingSlipAndBulkOrderActions(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout & Post-Purchase", "Shopper", "Checkout tip and UTM campaign are captured, packing slip omits prices, and bulk order tagging works", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let oid = Behavior.action("Shopper arrives via UTM campaign link and checks out with a $3.00 tip", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, shopper);
                let _ = TestSession.get("/?utm_source=newsletter&utm_medium=email&utm_campaign=q2_audio", app, shopper);
                let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper);
                let _ = TestSession.get("/checkout", app, shopper);
                // Live HTMX summary partial reflects pickup + $3.00 tip = $25.00
                let liveSummary = TestSession.get("/checkout/summary?shipping_method=pickup&tip_cents=300", app, shopper);
                TestAssert.ok(liveSummary);
                TestAssert.bodyContains("$25.00", liveSummary);

                let chk = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "ada@example.com") :: ("shipping_name", "Ada Lovelace") ::
                    ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") ::
                    ("payment_token", "tok_visa_ok") :: ("tip_cents", "300") :: Nil,
                    app, shopper);
                TestAssert.status(303, chk);
                let loc = Response.header("Location", chk) |> Option.getWithDefault("/orders/1");
                let receipt = TestSession.get(loc, app, shopper);
                TestAssert.ok(receipt);
                TestAssert.bodyContains("$25.00", receipt);
                TestAssert.bodyContains("$3.00 tip", receipt);
                extractOrderId(loc)
            });

            Behavior.action("Admin verifies order detail UI controls, payment transaction & invoice include tip, and packing slip omits prices", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let ordDetail = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.ok(ordDetail);
                TestAssert.bodyContains("Edit Order", ordDetail);
                TestAssert.bodyContains("Packing Slip", ordDetail);
                TestAssert.bodyContains("$25.00", ordDetail);

                let invList = TestSession.get("/admin/invoices", app, admin);
                TestAssert.ok(invList);
                TestAssert.bodyContains("$25.00", invList);

                let slip = TestSession.get("/admin/orders/${oid}/packing-slip", app, admin);
                TestAssert.ok(slip);
                TestAssert.bodyContains("PACKING SLIP", slip);
                TestAssert.bodyContains("AUD-DAC-01", slip);
                TestAssert.bodyNotContains("$25.00", slip)
            });

            Behavior.action("Admin bulk-tags the order and inspects UTM attribution and tip analytics", () -> {
                let _ = TestSession.get("/admin/orders", app, admin);
                let bulkRes = TestSession.postFormWithCsrf("/admin/orders/bulk",
                    ("order_ids", oid) :: ("bulk_action", "tag") :: ("tag_value", "vip-rush") :: Nil,
                    app, admin);
                TestAssert.status(303, bulkRes);

                let attrPage = TestSession.get("/admin/marketing-attribution", app, admin);
                TestAssert.ok(attrPage);
                TestAssert.bodyContains("newsletter", attrPage);
                TestAssert.bodyContains("q2_audio", attrPage);
                TestAssert.bodyContains("$3.00", attrPage);
                TestAssert.bodyContains("vip-rush", attrPage)
            })
        })

    /// Market cross-border import duty applies at checkout and return refund-to-store-credit credits customer ledger.
    @Test
    pub def testInternationalMarketDutyAndRefundToStoreCreditFlow(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Checkout & Post-Purchase", "Shopper", "Cross-border market import duty applies at checkout and return refunds directly to store credit", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let cust = TestSession.make(rc);

            Behavior.action("Admin configures tax-exclusive APAC market for Japan with 500 bps (5%) import duty", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/markets", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/markets",
                    ("store_view_code", "apac") :: ("countries_csv", "Japan,Singapore") ::
                    ("duty_rate_bps", "500") :: Nil,
                    app, admin))
            });

            let oid = Behavior.action("Customer checks out shipping to Japan and pays 5% import duty ($1.10 -> $23.10 total)", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
                let _ = TestSession.get("/", app, cust);
                let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, cust);
                let liveDuty = TestSession.get("/checkout/summary?country=Japan&shipping_method=pickup", app, cust);
                TestAssert.ok(liveDuty);
                TestAssert.bodyContains("$1.10", liveDuty);
                TestAssert.bodyContains("$23.10", liveDuty);

                let _ = TestSession.get("/checkout", app, cust);
                let chk = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "ada@example.com") :: ("shipping_name", "Ada Lovelace") ::
                    ("address", "1-1 Chiyoda") :: ("city", "Tokyo") :: ("region", "TK") ::
                    ("postal_code", "100-0001") :: ("country", "Japan") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") ::
                    ("payment_token", "tok_visa_ok") :: Nil,
                    app, cust);
                TestAssert.status(303, chk);
                let loc = Response.header("Location", chk) |> Option.getWithDefault("/orders/1");
                let receipt = TestSession.get(loc, app, cust);
                TestAssert.ok(receipt);
                TestAssert.bodyContains("$23.10", receipt);
                extractOrderId(loc)
            });

            Behavior.action("Customer requests return and Admin refunds $23.10 directly to Store Credit", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/orders/${oid}/return",
                    ("reason", "Ordered wrong plug standard for Tokyo") :: Nil,
                    app, cust));
                let retAdmin = TestSession.get("/admin/returns", app, admin);
                TestAssert.ok(retAdmin);
                TestAssert.bodyContains("To Store Credit", retAdmin);

                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/returns/1/resolve",
                    ("decision", "approve") :: ("refund_cents", "2310") ::
                    ("refund_to_store_credit", "1") :: ("resolution_note", "Refunded to store credit") :: Nil,
                    app, admin));
                let acct = TestSession.get("/account", app, cust);
                TestAssert.ok(acct);
                TestAssert.bodyContains("Store Credit Balance: $23.10", acct);
                TestAssert.bodyContains("return_credit", acct)
            })
        })
}
