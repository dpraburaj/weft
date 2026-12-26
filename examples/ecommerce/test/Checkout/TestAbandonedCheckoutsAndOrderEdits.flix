mod Tests.Checkout.AbandonedCheckoutsAndOrderEdits {
    use Support.E2EHarness
    use weft::Weft.App
    use weft::Weft.Behavior
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.JArray
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    def extractOrderId(loc: String): String =
        String.stripPrefix({substr = "/orders/"}, loc) |> Option.getWithDefault("1")

    def findVariantIdBySku(slug: String, targetSku: String, app: App[IO], s: TestSession[r]): String \ {IO, Read[r], Write[r], Assert} = {
        let res = TestSession.get("/api/products/${slug}", app, s);
        TestAssert.ok(res);
        match Json.parse(Response.body(res)) {
            case Ok(j) =>
                match FromJson.getAtKey("variants", j) {
                    case Ok(JArray(vs)) =>
                        let hit = Vector.find(v -> Result.toOption(FromJson.decodeAtKey("sku", v)) == Some(targetSku), vs);
                        match hit |> Option.flatMap(v -> (Result.toOption(FromJson.decodeAtKey("id", v)): Option[Int64])) {
                            case Some(vid) => "${vid}"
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
        E2EHarness.behavior("09 Checkout & Payments", "Shopper", "09.07 Recover an abandoned checkout via tokenized link and convert it to an order (builds on 05.01, 09.01)", (_ctx, app) -> region rc {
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
                        match (FromJson.decodeAtKey("recoveryToken", j): Result[_, String]) {
                            case Ok(t)  => t
                            case Err(_) => { Assert.fail("Missing recoveryToken in JSON: ${bodyStr}"); "" }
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
                TestAssert.ok(afterSend);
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
        E2EHarness.behavior("10 Fulfillment & Returns", "Admin", "10.02 Edit unfulfilled order items with stock recalculation and block edits after fulfillment (builds on 09.01)", (_ctx, app) -> region rc {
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

            Behavior.action("Admin adds a Nova Studio IEM, increases DAC quantity to 2, and removes the extra item", () -> {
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
                TestAssert.ok(afterAdd);
                TestAssert.bodyContains("Nova Studio In-Ear Monitors", afterAdd);
                TestAssert.bodyContains("$46.00", afterAdd);

                let qtyRes = TestSession.postFormWithCsrf("/admin/orders/${oid}/edit/qty",
                    ("item_id", "1") :: ("quantity", "2") :: Nil,
                    app, admin);
                TestAssert.status(303, qtyRes);
                let afterQty = TestSession.get("/admin/orders/${oid}/edit", app, admin);
                TestAssert.ok(afterQty);
                TestAssert.bodyContains("$68.00", afterQty);

                let remRes = TestSession.postFormWithCsrf("/admin/orders/${oid}/edit/remove",
                    ("item_id", "2") :: Nil,
                    app, admin);
                TestAssert.status(303, remRes);
                let afterRem = TestSession.get("/admin/orders/${oid}/edit", app, admin);
                TestAssert.ok(afterRem);
                TestAssert.bodyContains("$44.00", afterRem)
            });

            Behavior.action("Admin fulfills the order with carrier tracking", () -> {
                let _ = TestSession.get("/admin/orders/${oid}", app, admin);
                let fulRes = TestSession.postFormWithCsrf("/admin/orders/${oid}/fulfill",
                    ("carrier", "UPS") :: ("tracking_number", "1Z999EDIT") :: Nil,
                    app, admin);
                TestAssert.status(303, fulRes)
            });

            Behavior.action("Further edit attempts on the fulfilled order are rejected with 409 Conflict", () -> {
                let blockedRes = TestSession.postFormWithCsrf("/admin/orders/${oid}/edit/add",
                    ("variant_id", "1") :: ("quantity", "1") :: Nil,
                    app, admin);
                TestAssert.status(409, blockedRes)
            })
        })

    /// Admin processes a return variant exchange from Pro Kit ($72) to Standard ($22) and credits the $50 difference to Store Credit.
    @Test
    pub def testAdminProcessesReturnVariantExchangeAndCreditsPriceDifference(): Unit \ {IO, Assert} =
        E2EHarness.behavior("10 Fulfillment & Returns", "Admin", "10.14 Exchange a returned variant, adjust stock, and credit price difference to store credit (builds on 07.12, 10.12)", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let (stdVid, proVid) = Behavior.action("Customer buys Pro Kit variant ($72.00) and requests a return", () -> {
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
                (sv, pv)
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
                TestAssert.bodyContains("Credited $50.00 to customer Store Credit", afterRet)
            });

            Behavior.action("Customer sees the $50.00 exchange credit on their Account page", () -> {
                let acct = TestSession.get("/account", app, cust);
                TestAssert.ok(acct);
                TestAssert.bodyContains("$50.00", acct);
                TestAssert.bodyContains("exchange_credit", acct)
            })
        })

    /// Checkout captures optional shopper tip and UTM campaign attribution across receipts, invoices, and analytics.
    @Test
    pub def testCheckoutCapturesTipAndUtmCampaignAttribution(): Unit \ {IO, Assert} =
        E2EHarness.behavior("09 Checkout & Payments", "Shopper", "09.06 Capture optional shopper tip and UTM campaign attribution on checkout (extends 09.01)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let admin = TestSession.make(rc);

            Behavior.action("Shopper arrives via UTM campaign link and previews checkout summary with a $3.00 tip", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, shopper);
                let _ = TestSession.get("/?utm_source=newsletter&utm_medium=email&utm_campaign=q2_audio", app, shopper);
                let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper);
                let _ = TestSession.get("/checkout", app, shopper);
                let liveSummary = TestSession.get("/checkout/summary?shipping_method=pickup&tip_cents=300", app, shopper);
                TestAssert.ok(liveSummary);
                TestAssert.bodyContains("$25.00", liveSummary)
            });

            let oid = Behavior.action("Shopper completes checkout with a $3.00 tip and sees it on the receipt", () -> {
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

            Behavior.action("Admin verifies order detail and invoice reflect the $25.00 total with tip", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let ordDetail = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.ok(ordDetail);
                TestAssert.bodyContains("Edit Order", ordDetail);
                TestAssert.bodyContains("Packing Slip", ordDetail);
                TestAssert.bodyContains("$25.00", ordDetail);

                let invList = TestSession.get("/admin/invoices", app, admin);
                TestAssert.ok(invList);
                TestAssert.bodyContains("$25.00", invList)
            });

            Behavior.action("Admin inspects UTM campaign attribution and tip analytics", () -> {
                let attrPage = TestSession.get("/admin/marketing-attribution", app, admin);
                TestAssert.ok(attrPage);
                TestAssert.bodyContains("newsletter", attrPage);
                TestAssert.bodyContains("q2_audio", attrPage);
                TestAssert.bodyContains("$3.00", attrPage)
            })
        })

    /// Printable packing slip shows item SKUs for warehouse fulfillment while omitting order prices.
    @Test
    pub def testPrintablePackingSlipListsItemsAndOmitsPrices(): Unit \ {IO, Assert} =
        E2EHarness.behavior("10 Fulfillment & Returns", "Admin", "10.03 Generate a printable warehouse packing slip listing SKUs without prices (builds on 09.01)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let oid = Behavior.action("Shopper places an order for a Pulse USB-C DAC with a $3.00 tip ($25.00 total)", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, shopper);
                let _ = TestSession.get("/", app, shopper);
                let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper);
                let _ = TestSession.get("/checkout", app, shopper);
                let chk = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "ada@example.com") :: ("shipping_name", "Ada Lovelace") ::
                    ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") ::
                    ("payment_token", "tok_visa_ok") :: ("tip_cents", "300") :: Nil,
                    app, shopper);
                TestAssert.status(303, chk);
                extractOrderId(Response.header("Location", chk) |> Option.getWithDefault("/orders/1"))
            });

            Behavior.action("Admin opens the order detail page and verifies the $25.00 total and Packing Slip link", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let ordDetail = TestSession.get("/admin/orders/${oid}", app, admin);
                TestAssert.ok(ordDetail);
                TestAssert.bodyContains("Packing Slip", ordDetail);
                TestAssert.bodyContains("$25.00", ordDetail)
            });

            Behavior.action("Admin opens the printable packing slip and verifies header and item SKU are listed", () -> {
                let slip = TestSession.get("/admin/orders/${oid}/packing-slip", app, admin);
                TestAssert.ok(slip);
                TestAssert.bodyContains("PACKING SLIP", slip);
                TestAssert.bodyContains("AUD-DAC-01", slip)
            });

            Behavior.action("Admin confirms prices are omitted from the printable packing slip", () -> {
                let slip = TestSession.get("/admin/orders/${oid}/packing-slip", app, admin);
                TestAssert.ok(slip);
                TestAssert.bodyNotContains("$25.00", slip)
            })
        })

    /// Admin applies bulk tags to orders and verifies tags appear in the reporting view.
    @Test
    pub def testAdminBulkTagsOrdersForReporting(): Unit \ {IO, Assert} =
        E2EHarness.behavior("10 Fulfillment & Returns", "Admin", "10.08 Bulk-tag orders for fulfillment queues and operational reporting (builds on 09.01)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let oid = Behavior.action("Shopper places a card order", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, shopper);
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, shopper);
                TestAssert.status(303, chk);
                extractOrderId(Response.header("Location", chk) |> Option.getWithDefault("/orders/1"))
            });

            Behavior.action("Admin bulk-tags the order as vip-rush from the orders list", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/orders", app, admin);
                let bulkRes = TestSession.postFormWithCsrf("/admin/orders/bulk",
                    ("order_ids", oid) :: ("bulk_action", "tag") :: ("tag_value", "vip-rush") :: Nil,
                    app, admin);
                TestAssert.status(303, bulkRes)
            });

            Behavior.action("Admin verifies the vip-rush tag appears on the order reporting view", () -> {
                let attrPage = TestSession.get("/admin/marketing-attribution", app, admin);
                TestAssert.ok(attrPage);
                TestAssert.bodyContains("vip-rush", attrPage)
            })
        })

    /// Market cross-border import duty applies dynamically in checkout preview and final order total.
    @Test
    pub def testCrossBorderMarketImportDutyAppliesAtCheckout(): Unit \ {IO, Assert} =
        E2EHarness.behavior("09 Checkout & Payments", "Shopper", "09.05 Calculate and charge cross-border market import duty at checkout (builds on 01.06, 09.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let cust = TestSession.make(rc);

            Behavior.action("Admin configures tax-exclusive APAC market for Japan with 5% import duty", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/markets", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/markets",
                    ("store_view_code", "apac") :: ("countries_csv", "Japan,Singapore") ::
                    ("duty_rate_bps", "500") :: Nil,
                    app, admin))
            });

            Behavior.action("Shopper previews checkout summary for Japan showing 5% import duty ($1.10)", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
                let _ = TestSession.get("/", app, cust);
                let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, cust);
                let liveDuty = TestSession.get("/checkout/summary?country=Japan&shipping_method=pickup", app, cust);
                TestAssert.ok(liveDuty);
                TestAssert.bodyContains("$1.10", liveDuty);
                TestAssert.bodyContains("$23.10", liveDuty)
            });

            Behavior.action("Shopper completes checkout shipping to Japan and verifies $23.10 receipt total", () -> {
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
                TestAssert.bodyContains("$23.10", receipt)
            })
        })

    /// Admin resolves an approved return by refunding directly to the customer's store credit ledger.
    @Test
    pub def testAdminRefundsReturnDirectlyToCustomerStoreCredit(): Unit \ {IO, Assert} =
        E2EHarness.behavior("10 Fulfillment & Returns", "Admin", "10.13 Refund an approved return directly to customer store credit (builds on 07.12, 10.12)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let cust = TestSession.make(rc);

            Behavior.action("Customer places a $22.00 order and submits a return request", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, cust);
                TestAssert.status(303, chk);
                let oid = extractOrderId(Response.header("Location", chk) |> Option.getWithDefault("/orders/1"));
                let _ = TestSession.get("/orders/${oid}", app, cust);
                TestAssert.status(303, TestSession.postFormWithCsrf("/orders/${oid}/return",
                    ("reason", "Ordered wrong plug standard") :: Nil,
                    app, cust))
            });

            Behavior.action("Admin reviews the return and approves a $22.00 refund to store credit", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let retAdmin = TestSession.get("/admin/returns", app, admin);
                TestAssert.ok(retAdmin);
                TestAssert.bodyContains("To Store Credit", retAdmin);

                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/returns/1/resolve",
                    ("decision", "approve") :: ("refund_cents", "2200") ::
                    ("refund_to_store_credit", "1") :: ("resolution_note", "Refunded to store credit") :: Nil,
                    app, admin))
            });

            Behavior.action("Customer verifies the $22.00 return credit on their Account page", () -> {
                let acct = TestSession.get("/account", app, cust);
                TestAssert.ok(acct);
                TestAssert.bodyContains("Store Credit Balance: $22.00", acct);
                TestAssert.bodyContains("return_credit", acct)
            })
        })
}
