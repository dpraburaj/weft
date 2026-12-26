mod Tests.Catalog.MerchandisingAndReviews {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Admin links Up-Sell and Cross-Sell products displayed on PDP and Cart.
    @Test
    pub def testStorefrontShowsUpSellOnProductPageAndCrossSellInCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("04 Discovery & Browsing", "Shopper", "04.08 Surface up-sell upgrades on product pages and cross-sell companions in cart (builds on 02.03)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin links an up-sell upgrade and a cross-sell companion to Nova Studio IEMs", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/products/2/extras", app, admin);
                let upRes = TestSession.postFormWithCsrf("/admin/products/2/links",
                    ("link_type", "upsell") :: ("linked_product_id", "3") :: Nil, app, admin);
                TestAssert.status(303, upRes);
                let csRes = TestSession.postFormWithCsrf("/admin/products/2/links",
                    ("link_type", "crosssell") :: ("linked_product_id", "1") :: Nil, app, admin);
                TestAssert.status(303, csRes)
            });

            Behavior.action("Shopper opens the product detail page and sees the up-sell recommendation", () -> {
                let pdp = TestSession.get("/products/nova-studio-in-ear-monitors", app, shopper);
                TestAssert.ok(pdp);
                TestAssert.bodyContains("Recommended Upgrades (Up-Sell)", pdp)
            });

            Behavior.action("Shopper adds the product to cart and sees the cross-sell recommendation", () -> {
                let addRes = TestSession.postFormWithCsrf("/cart/items", ("product_id", "2") :: ("quantity", "1") :: Nil, app, shopper);
                TestAssert.status(303, addRes);
                let cartPg = TestSession.get("/cart", app, shopper);
                TestAssert.ok(cartPg);
                TestAssert.bodyContains("Complete Your Setup (Cross-Sell)", cartPg);
                TestAssert.bodyContains("Pulse USB-C DAC", cartPg)
            })
        })

    /// Shopper compares products side-by-side inspecting EAV specs, then removes one.
    @Test
    pub def testShopperComparesProductsSideBySideAndRemovesThem(): Unit \ {IO, Assert} =
        E2EHarness.behavior("04 Discovery & Browsing", "Shopper", "04.06 Compare products and EAV specifications side by side and remove items (builds on 02.05)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);

            Behavior.action("Shopper adds two audio products to the comparison list", () -> {
                let _ = TestSession.get("/", app, shopper);
                TestAssert.status(303, TestSession.postFormWithCsrf("/compare/add", ("product_id", "1") :: Nil, app, shopper));
                TestAssert.status(303, TestSession.postFormWithCsrf("/compare/add", ("product_id", "2") :: Nil, app, shopper))
            });

            Behavior.action("Shopper opens /compare to inspect both products and their EAV specifications", () -> {
                let cmp = TestSession.get("/compare", app, shopper);
                TestAssert.ok(cmp);
                TestAssert.bodyContains("Pulse USB-C DAC", cmp);
                TestAssert.bodyContains("Nova Studio", cmp);
                TestAssert.bodyContains("USB-C 3.2 Gen 2", cmp)
            });

            Behavior.action("Shopper removes Pulse USB-C DAC and confirms Nova Studio remains in the comparison", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/compare/remove", ("product_id", "1") :: Nil, app, shopper));
                let cmp2 = TestSession.get("/compare", app, shopper);
                TestAssert.ok(cmp2);
                TestAssert.bodyContains("Nova Studio", cmp2)
            })
        })

    /// Recently Viewed shelf remembers visited products across session.
    @Test
    pub def testRecentlyViewedShelfRemembersVisitedProductsInSession(): Unit \ {IO, Assert} =
        E2EHarness.behavior("04 Discovery & Browsing", "Shopper", "04.07 Remember visited products on the session-backed Recently Viewed shelf (builds on 02.03)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);

            Behavior.action("Shopper visits the Pulse USB-C DAC product detail page", () -> {
                TestAssert.ok(TestSession.get("/products/pulse-usbc-dac-amp", app, shopper))
            });

            Behavior.action("Shopper opens Nova Studio IEMs and sees Pulse USB-C DAC in Recently Viewed", () -> {
                let p2 = TestSession.get("/products/nova-studio-in-ear-monitors", app, shopper);
                TestAssert.ok(p2);
                TestAssert.bodyContains("Recently Viewed", p2);
                TestAssert.bodyContains("Pulse USB-C DAC", p2)
            })
        })

    /// Verified customer submits a product review via HTMX and admin moderates it.
    @Test
    pub def testShopperSubmitsProductReviewAndAdminModeratesIt(): Unit \ {IO, Assert} =
        E2EHarness.behavior("04 Discovery & Browsing", "Customer", "04.09 Submit a verified-buyer product review and inspect it in admin moderation (builds on 02.03)", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let admin = TestSession.make(rc);

            Behavior.action("Verified customer signs in and opens the Pulse USB-C DAC product page", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
                let pdp = TestSession.get("/products/pulse-usbc-dac-amp", app, cust);
                TestAssert.ok(pdp)
            });

            Behavior.action("Customer submits a 5-star review via HTMX and sees the Verified Buyer badge", () -> {
                let revRes = TestSession.hxPostFormWithCsrf("/products/pulse-usbc-dac-amp/reviews",
                    ("author_name", "Ada Lovelace") :: ("rating", "5") ::
                    ("title", "Ultra-clean noise floor") :: ("body", "Drives studio planar headphones effortlessly.") :: Nil,
                    app, cust);
                TestAssert.ok(revRes);
                TestAssert.bodyContains("Ultra-clean noise floor", revRes);
                TestAssert.bodyContains("Verified Buyer", revRes)
            });

            Behavior.action("Admin signs in and inspects the submitted review in the moderation queue", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let revAdmin = TestSession.get("/admin/reviews", app, admin);
                TestAssert.ok(revAdmin);
                TestAssert.bodyContains("Ultra-clean noise floor", revAdmin)
            })
        })

    /// Shopper subscribes to back-in-stock and price-drop alerts; admin dispatches notifications.
    @Test
    pub def testShopperSubscribesToBackInStockAlertAndAdminNotifies(): Unit \ {IO, Assert} =
        E2EHarness.behavior("04 Discovery & Browsing", "Shopper", "04.10 Subscribe to back-in-stock and price-drop alerts and dispatch notifications (builds on 02.03, 02.09)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let admin = TestSession.make(rc);

            Behavior.action("Shopper subscribes to back-in-stock and price-drop alerts on Pulse USB-C DAC", () -> {
                let _ = TestSession.get("/products/pulse-usbc-dac-amp", app, shopper);
                TestAssert.status(303, TestSession.postFormWithCsrf("/products/1/alerts",
                    ("email", "alert-buyer@example.com") :: ("alert_type", "stock") :: Nil, app, shopper));
                TestAssert.status(303, TestSession.postFormWithCsrf("/products/1/alerts",
                    ("email", "price-watcher@example.com") :: ("alert_type", "price") :: Nil, app, shopper))
            });

            Behavior.action("Admin signs in and verifies both subscribers appear in the alert queue", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let sysPg = TestSession.get("/admin/system", app, admin);
                TestAssert.ok(sysPg);
                TestAssert.bodyContains("alert-buyer@example.com", sysPg);
                TestAssert.bodyContains("price-watcher@example.com", sysPg)
            });

            Behavior.action("Admin dispatches stock and price alert notifications", () -> {
                let notifyRes = TestSession.postFormWithCsrf("/admin/system/alerts/1/notify", Nil, app, admin);
                TestAssert.status(303, notifyRes);
                let sysAfter = TestSession.get("/admin/system", app, admin);
                TestAssert.ok(sysAfter);
                TestAssert.bodyContains("Dispatched stock/price alert notifications", sysAfter)
            })
        })
}
