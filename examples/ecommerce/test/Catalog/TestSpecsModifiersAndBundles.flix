mod Tests.Catalog.SpecsModifiersAndBundles {
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.App
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    def submitCheckout(
        email: String,
        name: String,
        address: String,
        city: String,
        regionStr: String,
        postal: String,
        country: String,
        shipMethod: String,
        app: App[ef],
        browser: TestSession[r]
    ): String \ ef + r + Assert = {
        let _ = TestSession.get("/checkout", app, browser);
        let r = TestSession.postFormWithCsrf("/checkout",
            ("customer_email", email) :: ("shipping_name", name) ::
            ("address", address) :: ("city", city) :: ("region", regionStr) ::
            ("postal_code", postal) :: ("country", country) ::
            ("shipping_method", shipMethod) :: ("payment_method", "card") ::
            ("payment_token", "tok_visa") :: Nil,
            app, browser);
        TestAssert.status(303, r);
        match Response.header("Location", r) {
            case Some(loc) => loc
            case None      => { Assert.fail("Expected 303 redirect from /checkout"); "" }
        }
    }

    /// Admin sets custom EAV specification attributes, product type, and tax class verified on PDP.
    @Test
    pub def testAdminEditsProductEavSpecsTypeAndTaxClass(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Admin", "Admin edits product EAV specs type and tax class", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);

            let _ = TestSession.get("/admin/products/1/extras", app, admin);
            let metaRes = TestSession.postFormWithCsrf("/admin/products/1/meta",
                ("product_type", "configurable") :: ("tax_class", "reduced") :: Nil, app, admin);
            TestAssert.status(303, metaRes);

            let attrRes = TestSession.postFormWithCsrf("/admin/products/1/attributes",
                ("attr_code", "polling_rate") :: ("attr_label", "Polling Rate") :: ("attr_value", "1000Hz") :: Nil,
                app, admin);
            TestAssert.status(303, attrRes);

            let pdp = TestSession.get("/products/pulse-usbc-dac-amp", app, shopper);
            TestAssert.ok(pdp);
            TestAssert.bodyContains("Type: configurable", pdp);
            TestAssert.bodyContains("Tax: reduced", pdp);
            TestAssert.bodyContains("Polling Rate", pdp);
            TestAssert.bodyContains("1000Hz", pdp)
        })

    /// Layered navigation filters catalog by EAV spec attribute facets.
    @Test
    pub def testShopperFiltersCatalogByEavSpecAttributeFacets(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Shopper", "Shopper filters catalog by EAV spec attribute facets", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);
            let home = TestSession.get("/", app, s);
            TestAssert.ok(home);
            TestAssert.bodyContains("Filter by Spec:", home);
            TestAssert.bodyContains("Anodized", home);

            let filtered = TestSession.get("/?attr_code=finish&attr_value=Anodized", app, s);
            TestAssert.ok(filtered);
            TestAssert.bodyContains("Pulse USB-C DAC", filtered);
            TestAssert.bodyNotContains("Apex 75% CNC Mechanical Keyboard", filtered)
        })

    /// Single and multi-select modifiers with price deltas produce distinct cart lines and persist to order receipt.
    @Test
    pub def testSameProductWithDifferentModifiersCreatesSeparateCartLinesAndPersistsToOrder(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Shopper", "Same product with different modifiers creates separate cart lines and persists to order", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);
            let pdp = TestSession.get("/products/pulse-usbc-dac-amp", app, s);
            TestAssert.ok(pdp);
            TestAssert.bodyContains("Connector &amp; Cable Option", pdp);
            TestAssert.bodyContains("Protection &amp; Desk Add-Ons", pdp);
            TestAssert.bodyContains("Balanced 4.4mm Pentaconn", pdp);
            TestAssert.bodyContains("Hardshell Travel Case", pdp);

            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "1") :: ("modifier_options", "1") :: Nil, app, s));
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "1") :: ("modifier_options", "3,4") :: Nil, app, s));

            let cartPg = TestSession.get("/cart", app, s);
            TestAssert.ok(cartPg);
            TestAssert.bodyContains("Standard USB-C", cartPg);
            TestAssert.bodyContains("Balanced 4.4mm Pentaconn", cartPg);
            TestAssert.bodyContains("Hardshell Travel Case", cartPg);
            TestAssert.bodyContains("$22.00", cartPg);
            TestAssert.bodyContains("$27.00", cartPg);
            TestAssert.bodyContains("$49.00", cartPg);

            let receiptUrl = submitCheckout(
                "mod@example.com", "Mod Shopper", "412 NW 11th", "Portland", "OR", "97209", "United States", "pickup",
                app, s
            );
            let receipt = TestSession.get(receiptUrl, app, s);
            TestAssert.ok(receipt);
            TestAssert.bodyContains("Balanced 4.4mm Pentaconn", receipt);
            TestAssert.bodyContains("Hardshell Travel Case", receipt);
            TestAssert.bodyContains("$49.00", receipt)
        })

    /// Missing required modifier group or exceeding max_select returns 422 Unprocessable Entity.
    @Test
    pub def testMissingRequiredModifierOrExceedingMaxSelectionsReturns422(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Shopper", "Missing required modifier or exceeding max selections returns 422", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);
            let _ = TestSession.get("/products/creator-desk-starter-bundle", app, s);

            let rMissing = TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "12") :: ("quantity", "1") :: Nil, app, s);
            TestAssert.status(422, rMissing);
            TestAssert.bodyContains("Select Primary Audio Module", rMissing);

            let rTooMany = TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "1") :: ("modifier_options", "4,5,6") :: Nil, app, s);
            TestAssert.status(422, rTooMany);
            TestAssert.bodyContains("at most 2", rTooMany)
        })

    /// Admin creates a required modifier group and options enforced and priced on storefront.
    @Test
    pub def testAdminCreatesRequiredModifierGroupAndOptionsEnforcedOnStorefront(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Admin", "Admin creates required modifier group and options enforced on storefront", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/products/2/extras", app, admin);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/products/2/modifiers/groups",
                ("name", "Ear Tip Kit") :: ("selection_type", "single") ::
                ("required", "1") :: ("min_select", "1") :: ("max_select", "1") :: Nil,
                app, admin));
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/products/2/modifiers/groups/5/options",
                ("name", "Memory Foam Pro Set") :: ("sku_suffix", "FOAM") :: ("price_delta_cents", "350") :: Nil,
                app, admin));

            let pdp = TestSession.get("/products/nova-studio-in-ear-monitors", app, shopper);
            TestAssert.ok(pdp);
            TestAssert.bodyContains("Ear Tip Kit", pdp);
            TestAssert.bodyContains("Memory Foam Pro Set", pdp);

            let r422 = TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "2") :: ("quantity", "1") :: Nil, app, shopper);
            TestAssert.status(422, r422);

            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "2") :: ("quantity", "1") :: ("modifier_options", "11") :: Nil, app, shopper));
            let cartPg = TestSession.get("/cart", app, shopper);
            TestAssert.ok(cartPg);
            TestAssert.bodyContains("Memory Foam Pro Set", cartPg);
            TestAssert.bodyContains("$27.50", cartPg)
        })

    /// Shopper configures required and optional bundle components through checkout.
    @Test
    pub def testShopperConfiguresBundleRequiredAndOptionalComponentsThroughCheckout(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Shopper", "Shopper configures bundle required and optional components through checkout", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);
            let pdp = TestSession.get("/products/creator-desk-starter-bundle", app, s);
            TestAssert.ok(pdp);
            TestAssert.bodyContains("Creator Desk Starter Bundle", pdp);
            TestAssert.bodyContains("Select Primary Audio Module", pdp);
            TestAssert.bodyContains("Bundle Add-On Modules", pdp);

            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "12") :: ("quantity", "1") :: ("modifier_options", "8,10") :: Nil, app, s));
            let cartPg = TestSession.get("/cart", app, s);
            TestAssert.ok(cartPg);
            TestAssert.bodyContains("Nova Studio In-Ear Monitors", cartPg);
            TestAssert.bodyContains("Add Braided USB4 Cable", cartPg);
            TestAssert.bodyContains("$58.00", cartPg);

            let receiptUrl = submitCheckout(
                "bundle@example.com", "Bundle Buyer", "50 Oak Ave", "Portland", "OR", "97209", "United States", "pickup",
                app, s
            );
            let receipt = TestSession.get(receiptUrl, app, s);
            TestAssert.ok(receipt);
            TestAssert.bodyContains("Creator Desk Starter Bundle", receipt);
            TestAssert.bodyContains("$58.00", receipt)
        })

    /// Shopper adds multiple grouped product child quantities to cart in one POST /cart/grouped submit.
    @Test
    pub def testShopperAddsMultipleGroupedProductQuantitiesToCartInOneSubmit(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Shopper", "Shopper adds multiple grouped product quantities to cart in one submit", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);
            let pdp = TestSession.get("/products/studio-audio-essentials-grouped", app, s);
            TestAssert.ok(pdp);
            TestAssert.bodyContains("Studio Audio Essentials", pdp);
            TestAssert.bodyContains("Pulse USB-C DAC", pdp);
            TestAssert.bodyContains("Nova Studio In-Ear Monitors", pdp);

            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/grouped",
                ("qty_1", "2") :: ("qty_2", "1") :: ("qty_3", "0") :: Nil, app, s));

            let cartPg = TestSession.get("/cart", app, s);
            TestAssert.ok(cartPg);
            TestAssert.bodyContains("Pulse USB-C DAC", cartPg);
            TestAssert.bodyContains("Nova Studio In-Ear Monitors", cartPg);
            TestAssert.bodyContains("$68.00", cartPg)
        })
}
