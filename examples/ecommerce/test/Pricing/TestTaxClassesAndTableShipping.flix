mod Tests.Pricing.TaxClassesAndTableShipping {
    use Support.E2EHarness
    use weft::Weft.App
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    def submitCheckoutFull(
        fields: List[(String, String)],
        app: App[ef],
        browser: TestSession[r]
    ): String \ ef + {Read[r], Write[r], Assert} = {
        let _ = TestSession.get("/checkout", app, browser);
        let r = TestSession.postFormWithCsrf("/checkout", fields, app, browser);
        TestAssert.status(303, r);
        TestAssert.redirectLocation(r)
    }

    /// Per-product tax_class (exempt = 0%, taxable = 100%) enforced in checkout & order total.
    @Test
    pub def testExemptDigitalProductPaysZeroTaxInCaliforniaWhileTaxableItemPaysFullTax(): Unit \ {IO, Assert} =
        E2EHarness.behavior("08 Shipping & Tax", "Customer", "08.02 Exempt tax-free digital items while taxing physical goods in the same cart (builds on 02.05, 08.01)", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);

            Behavior.action("Shopper adds a tax-exempt digital manual and a taxable audio DAC to cart", () -> {
                let _ = TestSession.get("/products/qmk-firmware-dsp-manual", app, s);
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "11") :: ("quantity", "1") :: Nil, app, s));
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "1") :: Nil, app, s))
            });

            let loc = Behavior.action("Shopper completes checkout shipping to California", () ->
                submitCheckoutFull(
                    ("customer_email", "tax@example.com") :: ("shipping_name", "Tax Buyer") ::
                    ("address", "100 Main") :: ("city", "Los Angeles") :: ("region", "CA") ::
                    ("postal_code", "90001") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") ::
                    ("payment_token", "tok_visa_ok") :: Nil,
                    app, s
                )
            );

            Behavior.action("Order receipt shows $36.00 subtotal with $1.82 tax charged only on the taxable item", () -> {
                let receipt = TestSession.get(loc, app, s);
                TestAssert.ok(receipt);
                TestAssert.bodyContains("$36.00", receipt);
                TestAssert.bodyContains("$1.82", receipt);
                TestAssert.bodyContains("$37.82", receipt)
            })
        })

    /// Regional tax rules recalculate live via HTMX (OR = 0%, CA = 8.25%).
    @Test
    pub def testCheckoutRecalculatesRegionalSalesTaxLiveViaHtmx(): Unit \ {IO, Assert} =
        E2EHarness.behavior("08 Shipping & Tax", "Shopper", "08.01 Recalculate regional sales tax live via HTMX as destination changes (builds on 05.01)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);

            Behavior.action("Shopper adds a taxable item to cart", () -> {
                let _ = TestSession.get("/", app, shopper);
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper))
            });

            Behavior.action("HTMX checkout summary charges 0% tax for Oregon ($22.00 total)", () -> {
                let orSum = TestSession.hxGet("/checkout/summary?shipping_method=pickup&country=United%20States&region=OR", app, shopper);
                TestAssert.ok(orSum);
                TestAssert.bodyContains("$22.00", orSum)
            });

            Behavior.action("HTMX checkout summary recalculates 8.25% sales tax for California ($23.82 total)", () -> {
                let caSum = TestSession.hxGet("/checkout/summary?shipping_method=pickup&country=United%20States&region=CA", app, shopper);
                TestAssert.ok(caSum);
                TestAssert.bodyContains("$1.82", caSum);
                TestAssert.bodyContains("$23.82", caSum)
            })
        })

    /// Selecting 'tablerate' resolves weight/country shipping matrix ($6.50 US light parcel).
    @Test
    pub def testShopperSelectsWeightRegionTableRateShippingAtCheckout(): Unit \ {IO, Assert} =
        E2EHarness.behavior("08 Shipping & Tax", "Shopper", "08.04 Resolve weight-and-region table-rate shipping options at checkout (builds on 05.01)", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);

            Behavior.action("Customer signs in and adds a light item to cart", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
                let _ = TestSession.get("/", app, cust);
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "1") :: Nil, app, cust))
            });

            Behavior.action("Checkout summary resolves the $6.50 US light-parcel table rate ($28.50 total)", () -> {
                let sumUs = TestSession.hxGet("/checkout/summary?shipping_method=tablerate&country=United%20States&region=OR", app, cust);
                TestAssert.ok(sumUs);
                TestAssert.bodyContains("$6.50", sumUs);
                TestAssert.bodyContains("$28.50", sumUs)
            })
        })

    /// Real variant weight_grams determines Table-Rate Shipping bracket (light vs heavy).
    @Test
    pub def testTableRateShippingCalculatesCostFromActualVariantWeightGrams(): Unit \ {IO, Assert} =
        E2EHarness.behavior("08 Shipping & Tax", "Shopper", "08.05 Calculate table-rate shipping bracket from actual variant weights in grams (extends 08.04)", (_ctx, app) -> region rc {
            let light = TestSession.make(rc);
            let heavy = TestSession.make(rc);

            Behavior.action("Light single-item cart resolves to the $6.50 table-rate shipping bracket", () -> {
                let _ = TestSession.get("/", app, light);
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "1") :: Nil, app, light));
                let lightSum = TestSession.get("/checkout/summary?shipping_method=tablerate&country=United%20States&region=OR", app, light);
                TestAssert.ok(lightSum);
                TestAssert.bodyContains("$6.50", lightSum)
            });

            Behavior.action("Heavy multi-item cart with modifiers resolves to the $12.00 table-rate shipping bracket", () -> {
                let _ = TestSession.get("/", app, heavy);
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "12") :: ("quantity", "2") :: ("modifier_options", "7") :: Nil, app, heavy));
                let heavySum = TestSession.get("/checkout/summary?shipping_method=tablerate&country=United%20States&region=OR", app, heavy);
                TestAssert.ok(heavySum);
                TestAssert.bodyContains("$12.00", heavySum)
            })
        })

    /// Admin creates a custom shipping rate and regional tax rule applied live in checkout summary.
    @Test
    pub def testAdminConfiguresCustomShippingRateAndTaxRuleAppliedAtCheckout(): Unit \ {IO, Assert} =
        E2EHarness.behavior("08 Shipping & Tax", "Admin", "08.06 Configure custom shipping rates and regional tax rules applied at checkout (extends 08.01, 08.04)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin creates an Overnight Courier shipping rate and a 6.25% Texas sales tax rule", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/shipping", app, admin);

                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/shipping/rates",
                    ("code", "overnight") :: ("name", "Overnight Courier") :: ("description", "Next business morning") ::
                    ("price_cents", "2500") :: ("free_over_cents", "") :: Nil,
                    app, admin));
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/shipping/taxes",
                    ("country", "United States") :: ("region", "TX") :: ("name", "Texas Sales Tax") :: ("rate_bps", "625") :: Nil,
                    app, admin))
            });

            Behavior.action("Admin shipping console lists both Overnight Courier and Texas Sales Tax", () -> {
                let shipPg = TestSession.get("/admin/shipping", app, admin);
                TestAssert.ok(shipPg);
                TestAssert.bodyContains("Overnight Courier", shipPg);
                TestAssert.bodyContains("Texas Sales Tax", shipPg)
            });

            Behavior.action("Shopper checkout summary to Texas applies $25.00 Overnight shipping and $1.38 tax ($48.38 total)", () -> {
                let _ = TestSession.get("/", app, shopper);
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper));
                let sumTx = TestSession.hxGet("/checkout/summary?shipping_method=overnight&country=United%20States&region=TX", app, shopper);
                TestAssert.ok(sumTx);
                TestAssert.bodyContains("$25.00", sumTx);
                TestAssert.bodyContains("$1.38", sumTx);
                TestAssert.bodyContains("$48.38", sumTx)
            })
        })
}
