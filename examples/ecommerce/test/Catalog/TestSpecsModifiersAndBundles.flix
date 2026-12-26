mod Tests.Catalog.SpecsModifiersAndBundles {
    use Support.E2EHarness
    use weft::Weft.App
    use weft::Weft.Behavior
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
    ): String \ ef + {Read[r], Write[r], Assert} = {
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
        E2EHarness.behavior("02 Catalog & Inventory", "Admin", "02.05 Configure product type, tax class, and EAV specification attributes (extends 02.03)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin signs in and updates product type and tax class", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/products/1/extras", app, admin);
                let metaRes = TestSession.postFormWithCsrf("/admin/products/1/meta",
                    ("product_type", "configurable") :: ("tax_class", "reduced") :: Nil, app, admin);
                TestAssert.status(303, metaRes)
            });

            Behavior.action("Admin adds a custom Polling Rate specification attribute", () -> {
                let attrRes = TestSession.postFormWithCsrf("/admin/products/1/attributes",
                    ("attr_code", "polling_rate") :: ("attr_label", "Polling Rate") :: ("attr_value", "1000Hz") :: Nil,
                    app, admin);
                TestAssert.status(303, attrRes)
            });

            Behavior.action("Shopper opens the product detail page and sees updated metadata and specs", () -> {
                let pdp = TestSession.get("/products/pulse-usbc-dac-amp", app, shopper);
                TestAssert.ok(pdp);
                TestAssert.bodyContains("Type: configurable", pdp);
                TestAssert.bodyContains("Tax: reduced", pdp);
                TestAssert.bodyContains("Polling Rate", pdp);
                TestAssert.bodyContains("1000Hz", pdp)
            })
        })

    /// Layered navigation filters catalog by EAV spec attribute facets.
    @Test
    pub def testShopperFiltersCatalogByEavSpecAttributeFacets(): Unit \ {IO, Assert} =
        E2EHarness.behavior("04 Discovery & Browsing", "Shopper", "04.03 Narrow catalog results using EAV specification attribute facets (builds on 02.05, 04.01)", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);

            Behavior.action("Shopper opens the storefront and sees EAV specification filter facets", () -> {
                let home = TestSession.get("/", app, s);
                TestAssert.ok(home);
                TestAssert.bodyContains("Filter by Spec:", home);
                TestAssert.bodyContains("Anodized", home)
            });

            Behavior.action("Shopper filters by finish=Anodized and sees only matching products", () -> {
                let filtered = TestSession.get("/?attr_code=finish&attr_value=Anodized", app, s);
                TestAssert.ok(filtered);
                TestAssert.bodyContains("Pulse USB-C DAC", filtered);
                TestAssert.bodyNotContains("Apex 75% CNC Mechanical Keyboard", filtered)
            })
        })

    /// Single and multi-select modifiers with price deltas produce distinct cart lines and persist to order receipt.
    @Test
    pub def testSameProductWithDifferentModifiersCreatesSeparateCartLinesAndPersistsToOrder(): Unit \ {IO, Assert} =
        E2EHarness.behavior("05 Cart & Configuration", "Shopper", "05.02 Keep distinct product modifier choices as separate cart lines through checkout (builds on 02.06, 05.01)", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);

            Behavior.action("Shopper opens Pulse USB-C DAC and inspects available modifier groups", () -> {
                let pdp = TestSession.get("/products/pulse-usbc-dac-amp", app, s);
                TestAssert.ok(pdp);
                TestAssert.bodyContains("Connector &amp; Cable Option", pdp);
                TestAssert.bodyContains("Protection &amp; Desk Add-Ons", pdp);
                TestAssert.bodyContains("Balanced 4.4mm Pentaconn", pdp);
                TestAssert.bodyContains("Hardshell Travel Case", pdp)
            });

            Behavior.action("Shopper adds the same product twice with different modifier combinations", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "1") :: ("modifier_options", "1") :: Nil, app, s));
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "1") :: ("modifier_options", "3,4") :: Nil, app, s))
            });

            Behavior.action("Shopper views the cart and sees separate line items with modifier pricing", () -> {
                let cartPg = TestSession.get("/cart", app, s);
                TestAssert.ok(cartPg);
                TestAssert.bodyContains("Standard USB-C", cartPg);
                TestAssert.bodyContains("Balanced 4.4mm Pentaconn", cartPg);
                TestAssert.bodyContains("Hardshell Travel Case", cartPg);
                TestAssert.bodyContains("$22.00", cartPg);
                TestAssert.bodyContains("$27.00", cartPg);
                TestAssert.bodyContains("$49.00", cartPg)
            });

            Behavior.action("Shopper completes checkout and confirms modifier selections appear on the receipt", () -> {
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
        })

    /// Missing required modifier group or exceeding max_select returns 422 Unprocessable Entity.
    @Test
    pub def testMissingRequiredModifierOrExceedingMaxSelectionsReturns422(): Unit \ {IO, Assert} =
        E2EHarness.behavior("05 Cart & Configuration", "Shopper", "05.07 Reject missing required modifiers or excess selections with 422 (validates 02.06, 05.02)", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);

            Behavior.action("Shopper opens the bundle product page", () -> {
                let pdp = TestSession.get("/products/creator-desk-starter-bundle", app, s);
                TestAssert.ok(pdp)
            });

            Behavior.action("Cart rejects adding the bundle without its required audio module with 422", () -> {
                let rMissing = TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "12") :: ("quantity", "1") :: Nil, app, s);
                TestAssert.status(422, rMissing);
                TestAssert.bodyContains("Select Primary Audio Module", rMissing)
            });

            Behavior.action("Cart rejects selecting more than the maximum allowed add-ons with 422", () -> {
                let rTooMany = TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "1") :: ("modifier_options", "4,5,6") :: Nil, app, s);
                TestAssert.status(422, rTooMany);
                TestAssert.bodyContains("at most 2", rTooMany)
            })
        })

    /// Admin creates a required modifier group and options enforced and priced on storefront.
    @Test
    pub def testAdminCreatesRequiredModifierGroupAndOptionsEnforcedOnStorefront(): Unit \ {IO, Assert} =
        E2EHarness.behavior("02 Catalog & Inventory", "Admin", "02.06 Define required modifier groups and paid add-on options enforced on storefront (extends 02.03)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin signs in and adds a required Ear Tip Kit modifier group and option", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/products/2/extras", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/products/2/modifiers/groups",
                    ("name", "Ear Tip Kit") :: ("selection_type", "single") ::
                    ("required", "1") :: ("min_select", "1") :: ("max_select", "1") :: Nil,
                    app, admin));
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/products/2/modifiers/groups/5/options",
                    ("name", "Memory Foam Pro Set") :: ("sku_suffix", "FOAM") :: ("price_delta_cents", "350") :: Nil,
                    app, admin))
            });

            Behavior.action("Shopper opens the product page and sees the new modifier group", () -> {
                let pdp = TestSession.get("/products/nova-studio-in-ear-monitors", app, shopper);
                TestAssert.ok(pdp);
                TestAssert.bodyContains("Ear Tip Kit", pdp);
                TestAssert.bodyContains("Memory Foam Pro Set", pdp)
            });

            Behavior.action("Cart rejects adding the product without selecting a required Ear Tip Kit option", () -> {
                let r422 = TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "2") :: ("quantity", "1") :: Nil, app, shopper);
                TestAssert.status(422, r422)
            });

            Behavior.action("Shopper selects Memory Foam Pro Set, adds to cart, and sees updated pricing", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "2") :: ("quantity", "1") :: ("modifier_options", "11") :: Nil, app, shopper));
                let cartPg = TestSession.get("/cart", app, shopper);
                TestAssert.ok(cartPg);
                TestAssert.bodyContains("Memory Foam Pro Set", cartPg);
                TestAssert.bodyContains("$27.50", cartPg)
            })
        })

    /// Shopper configures required and optional bundle components through checkout.
    @Test
    pub def testShopperConfiguresBundleRequiredAndOptionalComponentsThroughCheckout(): Unit \ {IO, Assert} =
        E2EHarness.behavior("05 Cart & Configuration", "Shopper", "05.03 Configure required and optional bundle components from cart through checkout (builds on 02.05, 05.01)", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);

            Behavior.action("Shopper opens the Creator Desk Starter Bundle page and reviews component options", () -> {
                let pdp = TestSession.get("/products/creator-desk-starter-bundle", app, s);
                TestAssert.ok(pdp);
                TestAssert.bodyContains("Creator Desk Starter Bundle", pdp);
                TestAssert.bodyContains("Select Primary Audio Module", pdp);
                TestAssert.bodyContains("Bundle Add-On Modules", pdp)
            });

            Behavior.action("Shopper selects required and optional bundle modules and verifies cart pricing", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "12") :: ("quantity", "1") :: ("modifier_options", "8,10") :: Nil, app, s));
                let cartPg = TestSession.get("/cart", app, s);
                TestAssert.ok(cartPg);
                TestAssert.bodyContains("Nova Studio In-Ear Monitors", cartPg);
                TestAssert.bodyContains("Add Braided USB4 Cable", cartPg);
                TestAssert.bodyContains("$58.00", cartPg)
            });

            Behavior.action("Shopper completes checkout and confirms bundle configuration on the receipt", () -> {
                let receiptUrl = submitCheckout(
                    "bundle@example.com", "Bundle Buyer", "50 Oak Ave", "Portland", "OR", "97209", "United States", "pickup",
                    app, s
                );
                let receipt = TestSession.get(receiptUrl, app, s);
                TestAssert.ok(receipt);
                TestAssert.bodyContains("Creator Desk Starter Bundle", receipt);
                TestAssert.bodyContains("$58.00", receipt)
            })
        })

    /// Shopper adds multiple grouped product child quantities to cart in one POST /cart/grouped submit.
    @Test
    pub def testShopperAddsMultipleGroupedProductQuantitiesToCartInOneSubmit(): Unit \ {IO, Assert} =
        E2EHarness.behavior("05 Cart & Configuration", "Shopper", "05.04 Add multiple grouped child product quantities to cart in one submission (builds on 02.05, 05.01)", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);

            Behavior.action("Shopper opens the Studio Audio Essentials grouped product page", () -> {
                let pdp = TestSession.get("/products/studio-audio-essentials-grouped", app, s);
                TestAssert.ok(pdp);
                TestAssert.bodyContains("Studio Audio Essentials", pdp);
                TestAssert.bodyContains("Pulse USB-C DAC", pdp);
                TestAssert.bodyContains("Nova Studio In-Ear Monitors", pdp)
            });

            Behavior.action("Shopper submits quantities for multiple child products in a single form", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/grouped",
                    ("qty_1", "2") :: ("qty_2", "1") :: ("qty_3", "0") :: Nil, app, s))
            });

            Behavior.action("Shopper views the cart and verifies combined line items and subtotal", () -> {
                let cartPg = TestSession.get("/cart", app, s);
                TestAssert.ok(cartPg);
                TestAssert.bodyContains("Pulse USB-C DAC", cartPg);
                TestAssert.bodyContains("Nova Studio In-Ear Monitors", cartPg);
                TestAssert.bodyContains("$68.00", cartPg)
            })
        })
}
