mod Tests.Auth.DigitalDownloadsAndReorder {
    use Assert.assertEq
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Purchase digital product #11 -> unlock in /account/downloads -> download 5 times -> 6th returns 403.
    @Test
    pub def testPurchasingDigitalHandbookUnlocksDownloadAndEnforcesLimit(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Customer", "Purchasing digital handbook unlocks download and enforces limit", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);

            let pdp = TestSession.get("/products/qmk-firmware-dsp-manual", app, ada);
            TestAssert.ok(pdp);
            TestAssert.bodyContains("Instant Digital Download", pdp);

            let chk = E2EHarness.placeQuickCardOrder("11", "1", "tok_visa_ok", "pickup", "OR", app, ada);
            TestAssert.status(303, chk);

            let dlPage = TestSession.get("/account/downloads", app, ada);
            TestAssert.ok(dlPage);
            TestAssert.bodyContains("QMK Firmware", dlPage);
            match E2EHarness.extractHrefWithPrefix("/downloads/", Response.body(dlPage)) {
                case None => Assert.fail("Expected /downloads/<token> link in /account/downloads")
                case Some(dlUrl) =>
                    let r1 = TestSession.get(dlUrl, app, ada);
                    TestAssert.ok(r1);
                    TestAssert.bodyContains("Weft QMK Firmware & Audio DSP Manual", r1);
                    let _ = TestSession.get(dlUrl, app, ada);
                    let _ = TestSession.get(dlUrl, app, ada);
                    let _ = TestSession.get(dlUrl, app, ada);
                    TestAssert.ok(TestSession.get(dlUrl, app, ada));
                    TestAssert.status(403, TestSession.get(dlUrl, app, ada))
            }
        })

    /// Customer places order, clicks One-Click Reorder, items restored to bag.
    @Test
    pub def testOneClickReorderRestoresPreviousOrderItemsIntoCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Customer", "One click reorder restores previous order items into cart", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
            let chk = E2EHarness.placeQuickCardOrder("2", "2", "tok_visa_ok", "pickup", "OR", app, ada);
            TestAssert.status(303, chk);
            let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

            let emptyCart = TestSession.get("/cart", app, ada);
            TestAssert.bodyContains("empty", emptyCart);

            let reRes = TestSession.postFormWithCsrf("/orders/${oid}/reorder", Nil, app, ada);
            TestAssert.status(303, reRes);
            assertEq(expected = Some("/cart"), Response.header("Location", reRes));
            let cartPg = TestSession.get("/cart", app, ada);
            TestAssert.ok(cartPg);
            TestAssert.bodyContains("Nova Studio In-Ear Monitors", cartPg);
            TestAssert.bodyContains("$48.00", cartPg)
        })
}
