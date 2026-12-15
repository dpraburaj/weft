mod TestShopSpec {
    use Assert.assertEq
    use weft::Weft.Spec
    use weft::Weft.TestAssert
    use weft::Weft.TestClient

    @Test
    pub def testPureCatalogApiSpecAndFullCoverage(): Unit \ Assert = {
        let report = ShopSpec.runCatalogApiSpecsPure();
        Spec.assertAll(report);
        Spec.assertFullCoverage(report);
        assertEq(expected = 100, Spec.coveragePercent(report))
    }

    @Test
    pub def testFullBusinessSpecificationAndSpecUiPortal(): Unit \ {IO, Assert} = {
        let report = ShopSpec.runFullBusinessSpec();
        Spec.assertAll(report);
        Spec.assertFullCoverage(report);
        assertEq(expected = 14, Spec.reportTotalScenarios(report));
        assertEq(expected = 100, Spec.coveragePercent(report));

        TestHarness.withTestEnv((db, _) -> {
            let appWithSpec = ShopApp.buildWithSpec("test-session-secret-0123456789", 1000, Some(report));
            let wired = TestHarness.wireTestApp(db, TestHarness.defaultStaticAssets(), appWithSpec);

            let specsPage = TestClient.get("/_specs", wired);
            TestAssert.ok(specsPage);
            TestAssert.bodyContains("Weft Roasters", specsPage);
            TestAssert.bodyContains("14/14 scenarios passing", specsPage);
            TestAssert.bodyContains("100% route coverage", specsPage);
            TestAssert.bodyContains("Storefront &amp; Product Discovery", specsPage);
            TestAssert.bodyContains("Shopping Cart &amp; Promotional Pricing", specsPage);
            TestAssert.bodyContains("Customer Accounts &amp; Guest Cart Continuity", specsPage);
            TestAssert.bodyContains("Atomic Checkout &amp; Order Confirmation", specsPage);
            TestAssert.bodyContains("Merchant Administration &amp; Order Fulfillment", specsPage);
            TestAssert.bodyContains("Business Guarantees", specsPage);
            TestAssert.bodyContains("JobQueue.enqueue", specsPage);
            TestAssert.bodyContains("seq-svg", specsPage);

            let oa = TestClient.get("/_specs/openapi.json", wired);
            TestAssert.ok(oa);
            TestAssert.bodyContains("/api/products/{slug}", oa)
        })
    }

}
