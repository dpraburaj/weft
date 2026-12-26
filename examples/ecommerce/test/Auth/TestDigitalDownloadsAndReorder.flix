mod Tests.Auth.DigitalDownloadsAndReorder {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Purchase digital product #11 -> unlock in /account/downloads -> download 5 times -> 6th returns 403.
    @Test
    pub def testPurchasingDigitalHandbookUnlocksDownloadAndEnforcesLimit(): Unit \ {IO, Assert} =
        E2EHarness.behavior("10 Fulfillment & Returns", "Customer", "10.05 Unlock digital downloads after purchase and enforce download limits with 403 (builds on 09.03)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            Behavior.action("Customer signs in, views digital handbook, and purchases it", () -> {
                TestAssert.status(303, E2EHarness.login("ada@example.com", "tech123", app, ada));
                let pdp = TestSession.get("/products/qmk-firmware-dsp-manual", app, ada);
                TestAssert.ok(pdp);
                TestAssert.bodyContains("Instant Digital Download", pdp);
                let chk = E2EHarness.placeQuickCardOrder("11", "1", "tok_visa_ok", "pickup", "OR", app, ada);
                TestAssert.status(303, chk)
            });

            let dlUrl = Behavior.action("Purchased digital handbook appears in account downloads", () -> {
                let dlPage = TestSession.get("/account/downloads", app, ada);
                TestAssert.ok(dlPage);
                TestAssert.bodyContains("QMK Firmware", dlPage);
                match E2EHarness.extractHrefWithPrefix("/downloads/", Response.body(dlPage)) {
                    case None => {
                        Assert.fail("Expected /downloads/<token> link in /account/downloads");
                        ""
                    }
                    case Some(u) => {
                        Behavior.verify("Download link uses tokenized /downloads/ path", true);
                        u
                    }
                }
            });

            Behavior.action("Customer downloads the manual up to the 5-download limit", () -> {
                let r1 = TestSession.get(dlUrl, app, ada);
                TestAssert.ok(r1);
                TestAssert.bodyContains("Weft QMK Firmware & Audio DSP Manual", r1);
                let _ = TestSession.get(dlUrl, app, ada);
                let _ = TestSession.get(dlUrl, app, ada);
                let _ = TestSession.get(dlUrl, app, ada);
                TestAssert.ok(TestSession.get(dlUrl, app, ada))
            });

            Behavior.action("Exceeding the 5-download limit is rejected with 403 Forbidden", () -> {
                TestAssert.status(403, TestSession.get(dlUrl, app, ada))
            })
        })

    /// Customer places order, clicks One-Click Reorder, items restored to bag.
    @Test
    pub def testOneClickReorderRestoresPreviousOrderItemsIntoCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("11 Subscriptions & CRM", "Customer", "11.01 Restore previous order items into cart with one-click reorder (builds on 05.01, 09.01)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let oid = Behavior.action("Customer signs in and places an order for two monitors", () -> {
                TestAssert.status(303, E2EHarness.login("ada@example.com", "tech123", app, ada));
                let chk = E2EHarness.placeQuickCardOrder("2", "2", "tok_visa_ok", "pickup", "OR", app, ada);
                TestAssert.status(303, chk);
                E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64)
            });

            Behavior.action("Cart is empty after checkout completes", () -> {
                let emptyCart = TestSession.get("/cart", app, ada);
                TestAssert.ok(emptyCart);
                TestAssert.bodyContains("empty", emptyCart)
            });

            Behavior.action("Customer triggers one-click reorder and previous items return to cart", () -> {
                let reRes = TestSession.postFormWithCsrf("/orders/${oid}/reorder", Nil, app, ada);
                TestAssert.status(303, reRes);
                TestAssert.redirectsTo("/cart", reRes);
                let cartPg = TestSession.get("/cart", app, ada);
                TestAssert.ok(cartPg);
                TestAssert.bodyContains("Nova Studio In-Ear Monitors", cartPg);
                TestAssert.bodyContains("$48.00", cartPg)
            })
        })
}
