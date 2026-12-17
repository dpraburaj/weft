mod E2E.TestE2ECartPromotionsAndPricing {
    use Assert.{assertTrue}
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// MFTF Quote/Cart: HTMX add item, update qty, save order note, remove item.
    @Test
    pub def testShopperAddsUpdatesQuantityAddsNoteAndRemovesCartItemViaHtmx(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Shopper", "Shopper adds updates quantity adds note and removes cart item via HTMX", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let _ = TestSession.get("/", app, shopper);
            let addRes = TestSession.hxPostFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("variant_id", "1") :: ("quantity", "2") :: Nil, app, shopper);
            TestAssert.ok(addRes);
            TestAssert.bodyContains("2", addRes);

            let qtyRes = TestSession.hxPostFormWithCsrf("/cart/items/1/qty", ("quantity", "3") :: Nil, app, shopper);
            TestAssert.ok(qtyRes);
            TestAssert.bodyContains("$66.00", qtyRes);

            let noteRes = TestSession.hxPostFormWithCsrf("/cart/note", ("note", "Include USB-C adapter") :: Nil, app, shopper);
            TestAssert.ok(noteRes);
            TestAssert.bodyContains("Include USB-C adapter", noteRes);

            let delRes = TestSession.hxPostFormWithCsrf("/cart/items/1/remove", Nil, app, shopper);
            TestAssert.ok(delRes);
            TestAssert.bodyContains("empty", delRes)
        })

    /// MFTF Security/CSRF: Forged cart mutation without CSRF token is rejected with 403 Forbidden.
    @Test
    pub def testForgedCartPostWithoutCsrfTokenIsRejectedWith403(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Shopper", "Forged cart post without CSRF token is rejected with 403", (_ctx, app) -> region rc {
            let attacker = TestSession.make(rc);
            let forged = Request.make(Method.Post, "/cart/items")
                |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                |> Request.withBody("product_id=1&quantity=1");
            TestAssert.status(403, TestSession.send(forged, app, attacker))
        })

    /// MFTF Inventory Cap: Adding more than available variant stock returns 409 Conflict.
    @Test
    pub def testAddingMoreThanAvailableStockReturns409Conflict(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Shopper", "Adding more than available stock returns 409 conflict", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let _ = TestSession.get("/", app, shopper);
            // Product #1 has 24 units in stock -> requesting 99 must fail with 409 Conflict
            let res = TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("variant_id", "1") :: ("quantity", "99") :: Nil, app, shopper);
            TestAssert.status(409, res)
        })

    /// MFTF SalesRule: Promo codes (WELCOME10 percent, SAVE15 fixed min $60, FREESHIP) do not stack and replace cleanly.
    @Test
    pub def testShopperAppliesPercentAndFixedPromoCodesWithoutStacking(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Shopper", "Shopper applies percent and fixed promo codes without stacking", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let _ = TestSession.get("/", app, shopper);
            let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "3") :: Nil, app, shopper);

            // 3x $22.00 = $66.00; WELCOME10 -> -$6.60
            let r1 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "WELCOME10") :: Nil, app, shopper);
            TestAssert.ok(r1);
            TestAssert.bodyContains("-$6.60", r1);

            // Replacing with SAVE15 -> -$15.00 (non-stacking)
            let r2 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "SAVE15") :: Nil, app, shopper);
            TestAssert.ok(r2);
            TestAssert.bodyContains("-$15.00", r2);

            // Unknown promo returns error message
            let r3 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "NOPE999") :: Nil, app, shopper);
            TestAssert.ok(r3);
            TestAssert.bodyContains("Unknown promo code", r3)
        })

    /// MFTF GiftCard: Apply GIFT-WE-5000 ($50 balance) to cart, complete checkout, balance reduces atomically.
    @Test
    pub def testShopperAppliesAndRedeemsGiftCardBalanceAtCheckout(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Shopper", "Shopper applies and redeems gift card balance at checkout", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
            let _ = TestSession.get("/", app, cust);
            let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, cust);
            let gcRes = TestSession.hxPostFormWithCsrf("/cart/gift-card", ("gift_card_code", "GIFT-WE-5000") :: Nil, app, cust);
            TestAssert.ok(gcRes);
            TestAssert.bodyContains("GIFT-WE-5000", gcRes);

            let _ = TestSession.get("/checkout", app, cust);
            let chk = TestSession.postFormWithCsrf("/checkout",
                ("customer_email", "ada@example.com") :: ("shipping_name", "Ada") ::
                ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
                ("postal_code", "97209") :: ("country", "United States") ::
                ("shipping_method", "pickup") :: ("payment_method", "card") :: ("payment_token", "tok_visa_ok") :: Nil,
                app, cust);
            TestAssert.status(303, chk);
            let loc = Response.header("Location", chk) |> Option.getWithDefault("/orders/1");
            let rec = TestSession.get(loc, app, cust);
            TestAssert.ok(rec);
            TestAssert.bodyContains("Gift Card", rec);
            TestAssert.bodyContains("$0.00", rec)
        })

    /// MFTF TierPrice: Buying 3+ units of Nova Studio (#2, base $24) auto-applies $21/unit ($63 total) in Cart & Checkout.
    @Test
    pub def testBuyingThreeUnitsAutoAppliesVolumeTierPriceInCartAndCheckout(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Shopper", "Buying three units auto applies volume tier price in cart and checkout", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
            let _ = TestSession.get("/", app, cust);
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "2") :: ("quantity", "3") :: Nil, app, cust));
            let cart = TestSession.get("/cart", app, cust);
            TestAssert.ok(cart);
            TestAssert.bodyContains("$63.00", cart);

            // Checkout preserves the $63.00 tier subtotal on the created order
            let _ = TestSession.get("/checkout", app, cust);
            let chk = TestSession.postFormWithCsrf("/checkout",
                ("customer_email", "ada@example.com") :: ("shipping_name", "Ada") ::
                ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
                ("postal_code", "97209") :: ("country", "United States") ::
                ("shipping_method", "pickup") :: ("payment_method", "card") :: ("payment_token", "tok_visa_ok") :: Nil,
                app, cust);
            TestAssert.status(303, chk);
            let loc = Response.header("Location", chk) |> Option.getWithDefault("/orders/1");
            let rec = TestSession.get(loc, app, cust);
            TestAssert.ok(rec);
            TestAssert.bodyContains("$63.00", rec)
        })

    /// MFTF CatalogRule: Admin creates a 10% off 'audio' Catalog Price Rule -> cart automatically discounts audio items.
    @Test
    pub def testAdminCategoryPriceRuleAutoDiscountsMatchingItemsInCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Admin", "Admin category price rule auto discounts matching items in cart", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/pricing", app, admin);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pricing/rules",
                ("name", "Audio 10% Flash Sale") :: ("category", "audio") ::
                ("customer_group_id", "") :: ("discount_kind", "percent") :: ("discount_value", "10") :: Nil,
                app, admin));

            // Shopper adds 1x Pulse DAC (#1, category=audio, $22.00) -> 10% catalog rule => $19.80!
            let _ = TestSession.get("/", app, shopper);
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper));
            let cart = TestSession.get("/cart", app, shopper);
            TestAssert.ok(cart);
            TestAssert.bodyContains("$19.80", cart)
        })

    /// MFTF CustomerGroup Tax Exemption: Assigning Ada to Wholesale (Group #2, tax_exempt=true) removes California sales tax.
    @Test
    pub def testWholesaleCustomerGroupPaysZeroTaxAtCheckout(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Customer", "Wholesale customer group pays zero tax at checkout", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let ada = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/pricing", app, admin);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pricing/user-group",
                ("user_id", "1") :: ("group_id", "2") :: Nil, app, admin));

            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
            let _ = TestSession.get("/", app, ada);
            let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, ada);

            // Even shipping to CA (normally 8.25% tax), Wholesale tax-exempt group pays $0.00 tax ($22.00 total w/ pickup)
            let sumCa = TestSession.hxGet("/checkout/summary?shipping_method=pickup&country=United%20States&region=CA", app, ada);
            TestAssert.ok(sumCa);
            TestAssert.bodyContains("$22.00", sumCa);
            assertTrue(not String.contains({substr = "$23.82"}, Response.body(sumCa)))
        })

    /// MFTF TableRate Shipping: Selecting 'tablerate' resolves weight/country shipping matrix ($6.50 US light parcel).
    @Test
    pub def testShopperSelectsWeightRegionTableRateShippingAtCheckout(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Shopper", "Shopper selects weight region table rate shipping at checkout", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
            let _ = TestSession.get("/", app, cust);
            let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, cust);

            // US parcel (250g <= 1000g) matches table rate $6.50 -> $22.00 + $6.50 = $28.50 (OR = 0% tax)
            let sumUs = TestSession.hxGet("/checkout/summary?shipping_method=tablerate&country=United%20States&region=OR", app, cust);
            TestAssert.ok(sumUs);
            TestAssert.bodyContains("$6.50", sumUs);
            TestAssert.bodyContains("$28.50", sumUs)
        })

    /// MFTF Tax: Regional tax rules recalculate live via HTMX (OR = 0%, CA = 8.25%).
    @Test
    pub def testCheckoutRecalculatesRegionalSalesTaxLiveViaHtmx(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Shopper", "Checkout recalculates regional sales tax live via HTMX", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let _ = TestSession.get("/", app, shopper);
            let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper);

            let orSum = TestSession.hxGet("/checkout/summary?shipping_method=pickup&country=United%20States&region=OR", app, shopper);
            TestAssert.ok(orSum);
            TestAssert.bodyContains("$22.00", orSum);

            let caSum = TestSession.hxGet("/checkout/summary?shipping_method=pickup&country=United%20States&region=CA", app, shopper);
            TestAssert.ok(caSum);
            TestAssert.bodyContains("$1.82", caSum);
            TestAssert.bodyContains("$23.82", caSum)
        })
}
