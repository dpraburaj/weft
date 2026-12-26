mod Tests.Pricing.TierPricingAndCatalogRules {
    use Assert.assertEq
    use Shared.Domain
    use Shared.Domain.{CartLine, GiftCard, PromoCode, ShippingRate, TaxRule}
    use Shared.PricingEngine
    use Shared.PricingEngine.{CatalogPriceRule, TableRateRule, TierPrice}
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Buying 3+ units of Nova Studio (#2, base $24) auto-applies $21/unit ($63 total) in Cart & Checkout.
    @Test
    pub def testBuyingThreeUnitsAutoAppliesVolumeTierPriceInCartAndCheckout(): Unit \ {IO, Assert} =
        E2EHarness.behavior("07 Pricing & Promotions", "Shopper", "07.01 Auto-apply volume tier pricing in cart and checkout for bulk quantities (builds on 05.01)", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);

            Behavior.action("Shopper signs in and adds 3 units of Nova Studio to cart", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
                let _ = TestSession.get("/", app, cust);
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "2") :: ("quantity", "3") :: Nil, app, cust))
            });

            Behavior.action("Cart automatically applies the $21/unit volume tier price ($63.00 total)", () -> {
                let cart = TestSession.get("/cart", app, cust);
                TestAssert.ok(cart);
                TestAssert.bodyContains("$63.00", cart)
            });

            Behavior.action("Shopper completes checkout and receipt preserves the $63.00 tier total", () -> {
                let _ = TestSession.get("/checkout", app, cust);
                let chk = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "ada@example.com") :: ("shipping_name", "Ada") ::
                    ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") :: ("payment_token", "tok_visa_ok") :: Nil,
                    app, cust);
                TestAssert.status(303, chk);
                let loc = TestAssert.redirectLocation(chk);
                let rec = TestSession.get(loc, app, cust);
                TestAssert.ok(rec);
                TestAssert.bodyContains("$63.00", rec)
            })
        })

    /// Admin creates a 10% off 'audio' Catalog Price Rule -> cart automatically discounts audio items.
    @Test
    pub def testAdminCategoryPriceRuleAutoDiscountsMatchingItemsInCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("07 Pricing & Promotions", "Admin", "07.02 Auto-discount matching category items via a catalog price rule (builds on 02.01, 05.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin creates a 10% off Catalog Price Rule for the audio category", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/pricing", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pricing/rules",
                    ("name", "Audio 10% Flash Sale") :: ("category", "audio") ::
                    ("customer_group_id", "") :: ("discount_kind", "percent") :: ("discount_value", "10") :: Nil,
                    app, admin))
            });

            Behavior.action("Shopper adds an audio item to cart and sees automatic 10% discount ($19.80)", () -> {
                let _ = TestSession.get("/", app, shopper);
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper));
                let cart = TestSession.get("/cart", app, shopper);
                TestAssert.ok(cart);
                TestAssert.bodyContains("$19.80", cart)
            })
        })

    /// Assigning Ada to Wholesale (Group #2, tax_exempt=true) removes California sales tax.
    @Test
    pub def testWholesaleCustomerGroupPaysZeroTaxAtCheckout(): Unit \ {IO, Assert} =
        E2EHarness.behavior("08 Shipping & Tax", "Customer", "08.03 Exempt wholesale customer group members from regional sales tax (builds on 06.01, 08.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let ada = TestSession.make(rc);

            Behavior.action("Admin assigns Ada to the tax-exempt Wholesale customer group", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/pricing", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pricing/user-group",
                    ("user_id", "1") :: ("group_id", "2") :: Nil, app, admin))
            });

            Behavior.action("Wholesale customer signs in and adds a taxable item to cart", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let _ = TestSession.get("/", app, ada);
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "1") :: Nil, app, ada))
            });

            Behavior.action("California checkout summary charges $22.00 with zero sales tax", () -> {
                let sumCa = TestSession.hxGet("/checkout/summary?shipping_method=pickup&country=United%20States&region=CA", app, ada);
                TestAssert.ok(sumCa);
                TestAssert.bodyContains("$22.00", sumCa);
                Behavior.verify(
                    "California sales tax ($23.82 taxed total) is excluded for wholesale customer",
                    not String.contains({substr = "$23.82"}, Response.body(sumCa))
                )
            })
        })

    /// Pure pricing math: fixed discounts, dynamic shipping, regional tax, and gift cards.
    @Test
    pub def testPurePricingDiscountsDynamicShippingTaxAndGiftCard(): Unit \ Assert = {
        let lines: List[CartLine] =
            {
                lineId = 1i64, variantId = 1i64, variantTitle = "USB-C / Matte Black", productId = 1i64,
                sku = "AUD-DAC-01", slug = "pulse-usbc-dac-amp", name = "Pulse USB-C DAC",
                unitCents = 3000i64, quantity = 2, stock = 24,
                modifiersSummary = "", modifierDeltaCents = 0i64, lineTotalCents = 6000i64
            } :: Nil;
        let save15: PromoCode = {
            code = "SAVE15", kind = "fixed_amount", valueCents = 1500i64, percentOff = 0,
            freeShip = false, minSubtotalCents = 6000i64, usageLimit = Some(10), usageCount = 0,
            expiresAt = None, automatic = false, active = true, description = "$15 off $60+"
        };
        let gc: GiftCard = {
            id = 1i64, code = "GIFT-WE-5000", initialCents = 5000i64, balanceCents = 2000i64,
            recipientEmail = "ada@example.com", note = "", active = true, createdAt = "2026-01-01"
        };
        let customRates: List[ShippingRate] =
            { id = 1i64, code = "overnight", name = "Overnight", description = "Next day", priceCents = 2500i64, freeOverCents = None, active = true, position = 1 } :: Nil;
        let customTaxes: List[TaxRule] =
            { id = 1i64, country = "United States", stateRegion = "FL", name = "Florida Tax", rateBps = 700i64, active = true } :: Nil;

        let sum = Domain.summarizeCheckoutWithRates(
            lines, Some(save15), Nil, "overnight", "United States", "FL",
            Some(gc), 7500i64, customRates, customTaxes, "Leave at porch"
        );
        assertEq(expected = 6000i64, sum#subtotalCents);
        assertEq(expected = 1500i64, sum#discountCents);
        assertEq(expected = 2500i64, sum#shippingCents);
        assertEq(expected = 315i64,  sum#taxCents);
        assertEq(expected = 2000i64, sum#giftCardCents);
        assertEq(expected = 5315i64, sum#totalCents)
    }

    /// Pure PricingEngine math: basis-point FX, catalog rules, tier pricing, table-rate matrix, and tax classes.
    @Test
    pub def testPricingEngineTierRulesTableRatesAndTaxPure(): Unit \ Assert = {
        assertEq(expected = 1840i64, PricingEngine.convertCurrencyCents(2000i64, 9200i64));
        assertEq(expected = 2000i64, PricingEngine.convertCurrencyCents(2000i64, 10000i64));

        let rules: List[CatalogPriceRule] =
            { id = 1i64, name = "Audio 10% Off", category = Some("audio"), customerGroupId = None, discountKind = "percent", discountValue = 10i64, priority = 1, active = true } ::
            { id = 2i64, name = "VIP Extra $2 Off", category = None, customerGroupId = Some(3i64), discountKind = "fixed", discountValue = 200i64, priority = 2, active = true } ::
            Nil;
        assertEq(expected = 1980i64, PricingEngine.applyCatalogPriceRules(2200i64, "audio", Some(1i64), rules));
        assertEq(expected = 1780i64, PricingEngine.applyCatalogPriceRules(2200i64, "audio", Some(3i64), rules));

        let tiers: List[TierPrice] =
            { id = 1i64, productId = 1i64, customerGroupId = None, minQty = 3, unitPriceCents = 1950i64 } ::
            { id = 2i64, productId = 1i64, customerGroupId = None, minQty = 6, unitPriceCents = 1750i64 } ::
            { id = 3i64, productId = 1i64, customerGroupId = Some(2i64), minQty = 5, unitPriceCents = 1500i64 } ::
            Nil;
        assertEq(expected = 2200i64, PricingEngine.resolveTierUnitPrice(2200i64, 2, Some(1i64), tiers));
        assertEq(expected = 1950i64, PricingEngine.resolveTierUnitPrice(2200i64, 3, Some(1i64), tiers));
        assertEq(expected = 1750i64, PricingEngine.resolveTierUnitPrice(2200i64, 6, Some(1i64), tiers));
        assertEq(expected = 1500i64, PricingEngine.resolveTierUnitPrice(2200i64, 5, Some(2i64), tiers));

        let trs: List[TableRateRule] =
            { id = 1i64, country = "United States", stateRegion = "AK", conditionType = "weight", minCondition = 0i64, maxCondition = None, priceCents = 2400i64, active = true } ::
            { id = 2i64, country = "United States", stateRegion = "*", conditionType = "weight", minCondition = 0i64, maxCondition = Some(1000i64), priceCents = 650i64, active = true } ::
            { id = 3i64, country = "*", stateRegion = "*", conditionType = "weight", minCondition = 0i64, maxCondition = None, priceCents = 1900i64, active = true } ::
            Nil;
        assertEq(expected = Some(2400i64), PricingEngine.resolveTableRateShipping(5000i64, 500i64, "United States", "AK", trs));
        assertEq(expected = Some(650i64),  PricingEngine.resolveTableRateShipping(5000i64, 500i64, "United States", "OR", trs));
        assertEq(expected = Some(1900i64), PricingEngine.resolveTableRateShipping(5000i64, 500i64, "Japan", "", trs));

        assertEq(expected = 800i64, PricingEngine.adjustTaxBpsForClassAndGroup(800i64, "taxable", false));
        assertEq(expected = 400i64, PricingEngine.adjustTaxBpsForClassAndGroup(800i64, "reduced", false));
        assertEq(expected = 0i64,   PricingEngine.adjustTaxBpsForClassAndGroup(800i64, "exempt", false));
        assertEq(expected = 0i64,   PricingEngine.adjustTaxBpsForClassAndGroup(800i64, "taxable", true))
    }
}
