mod Tests.Catalog.MerchandisingAndReviews {
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Admin links Up-Sell and Cross-Sell products displayed on PDP and Cart.
    @Test
    pub def testStorefrontShowsUpSellOnProductPageAndCrossSellInCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Shopper", "Storefront shows up sell on product page and cross sell in cart", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);

            let _ = TestSession.get("/admin/products/2/extras", app, admin);
            let upRes = TestSession.postFormWithCsrf("/admin/products/2/links",
                ("link_type", "upsell") :: ("linked_product_id", "3") :: Nil, app, admin);
            TestAssert.status(303, upRes);
            let csRes = TestSession.postFormWithCsrf("/admin/products/2/links",
                ("link_type", "crosssell") :: ("linked_product_id", "1") :: Nil, app, admin);
            TestAssert.status(303, csRes);

            let pdp = TestSession.get("/products/nova-studio-in-ear-monitors", app, shopper);
            TestAssert.ok(pdp);
            TestAssert.bodyContains("Recommended Upgrades (Up-Sell)", pdp);

            let addRes = TestSession.postFormWithCsrf("/cart/items", ("product_id", "2") :: ("quantity", "1") :: Nil, app, shopper);
            TestAssert.status(303, addRes);
            let cartPg = TestSession.get("/cart", app, shopper);
            TestAssert.ok(cartPg);
            TestAssert.bodyContains("Complete Your Setup (Cross-Sell)", cartPg);
            TestAssert.bodyContains("Pulse USB-C DAC", cartPg)
        })

    /// Shopper compares products side-by-side inspecting EAV specs, then removes one.
    @Test
    pub def testShopperComparesProductsSideBySideAndRemovesThem(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Shopper", "Shopper compares products side by side and removes them", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let _ = TestSession.get("/", app, shopper);
            TestAssert.status(303, TestSession.postFormWithCsrf("/compare/add", ("product_id", "1") :: Nil, app, shopper));
            TestAssert.status(303, TestSession.postFormWithCsrf("/compare/add", ("product_id", "2") :: Nil, app, shopper));

            let cmp = TestSession.get("/compare", app, shopper);
            TestAssert.ok(cmp);
            TestAssert.bodyContains("Pulse USB-C DAC", cmp);
            TestAssert.bodyContains("Nova Studio", cmp);
            TestAssert.bodyContains("USB-C 3.2 Gen 2", cmp);

            TestAssert.status(303, TestSession.postFormWithCsrf("/compare/remove", ("product_id", "1") :: Nil, app, shopper));
            let cmp2 = TestSession.get("/compare", app, shopper);
            TestAssert.ok(cmp2);
            TestAssert.bodyContains("Nova Studio", cmp2)
        })

    /// Recently Viewed shelf remembers visited products across session.
    @Test
    pub def testRecentlyViewedShelfRemembersVisitedProductsInSession(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Shopper", "Recently viewed shelf remembers visited products in session", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            TestAssert.ok(TestSession.get("/products/pulse-usbc-dac-amp", app, shopper));
            let p2 = TestSession.get("/products/nova-studio-in-ear-monitors", app, shopper);
            TestAssert.ok(p2);
            TestAssert.bodyContains("Recently Viewed", p2);
            TestAssert.bodyContains("Pulse USB-C DAC", p2)
        })

    /// Verified customer submits a product review via HTMX and admin moderates it.
    @Test
    pub def testShopperSubmitsProductReviewAndAdminModeratesIt(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Shopper", "Shopper submits product review and admin moderates it", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
            let _ = TestSession.get("/products/pulse-usbc-dac-amp", app, cust);

            let revRes = TestSession.hxPostFormWithCsrf("/products/pulse-usbc-dac-amp/reviews",
                ("author_name", "Ada Lovelace") :: ("rating", "5") ::
                ("title", "Ultra-clean noise floor") :: ("body", "Drives studio planar headphones effortlessly.") :: Nil,
                app, cust);
            TestAssert.ok(revRes);
            TestAssert.bodyContains("Ultra-clean noise floor", revRes);
            TestAssert.bodyContains("Verified Buyer", revRes);

            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let revAdmin = TestSession.get("/admin/reviews", app, admin);
            TestAssert.ok(revAdmin);
            TestAssert.bodyContains("Ultra-clean noise floor", revAdmin)
        })

    /// Shopper subscribes to back-in-stock and price-drop alerts; admin dispatches notifications.
    @Test
    pub def testShopperSubscribesToBackInStockAlertAndAdminNotifies(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Shopper", "Shopper subscribes to back in stock alert and admin notifies", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let admin = TestSession.make(rc);
            let _ = TestSession.get("/products/pulse-usbc-dac-amp", app, shopper);
            TestAssert.status(303, TestSession.postFormWithCsrf("/products/1/alerts",
                ("email", "alert-buyer@example.com") :: ("alert_type", "stock") :: Nil, app, shopper));
            TestAssert.status(303, TestSession.postFormWithCsrf("/products/1/alerts",
                ("email", "price-watcher@example.com") :: ("alert_type", "price") :: Nil, app, shopper));

            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let sysPg = TestSession.get("/admin/system", app, admin);
            TestAssert.ok(sysPg);
            TestAssert.bodyContains("alert-buyer@example.com", sysPg);
            TestAssert.bodyContains("price-watcher@example.com", sysPg);

            let notifyRes = TestSession.postFormWithCsrf("/admin/system/alerts/1/notify", Nil, app, admin);
            TestAssert.status(303, notifyRes);
            let sysAfter = TestSession.get("/admin/system", app, admin);
            TestAssert.bodyContains("Dispatched stock/price alert notifications", sysAfter)
        })
}
