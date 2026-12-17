mod E2E.TestE2EModifiersBundlesAclAndMutations {
    use Assert.{assertEq, assertTrue}
    use Shared.Totp
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.App
    use weft::Weft.Json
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

    /// MFTF Customizable Options / Modifier Groups: Single & multi-select modifiers with price deltas produce distinct cart lines and persist to order receipt.
    def scModifiersDistinctLinesAndCheckout(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let s = TestSession.make(rc);
        let pdp = TestSession.get("/products/ethiopia-yirgacheffe", app, s);
        TestAssert.ok(pdp);
        TestAssert.bodyContains("Grind Preference", pdp);
        TestAssert.bodyContains("Gift &amp; Brewing Add-Ons", pdp);
        TestAssert.bodyContains("Fine Espresso", pdp);
        TestAssert.bodyContains("Gift Box", pdp);

        // Line A: Product #1 ($22.00) with Whole Bean (option 1, +$0.00)
        TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
            ("product_id", "1") :: ("quantity", "1") :: ("modifier_options", "1") :: Nil, app, s));

        // Line B: Product #1 ($22.00) with Fine Espresso (option 3, +$1.00) + Gift Box (option 4, +$4.00) = $27.00
        TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
            ("product_id", "1") :: ("quantity", "1") :: ("modifier_options", "3,4") :: Nil, app, s));

        let cartPg = TestSession.get("/cart", app, s);
        TestAssert.ok(cartPg);
        TestAssert.bodyContains("Whole Bean", cartPg);
        TestAssert.bodyContains("Fine Espresso", cartPg);
        TestAssert.bodyContains("Gift Box", cartPg);
        TestAssert.bodyContains("$22.00", cartPg);
        TestAssert.bodyContains("$27.00", cartPg);
        TestAssert.bodyContains("$49.00", cartPg);

        // Checkout persists modifier selections onto order receipt
        let receiptUrl = submitCheckout(
            "mod@example.com", "Mod Shopper", "412 NW 11th", "Portland", "OR", "97209", "United States", "pickup",
            app, s
        );
        let receipt = TestSession.get(receiptUrl, app, s);
        TestAssert.ok(receipt);
        TestAssert.bodyContains("Fine Espresso", receipt);
        TestAssert.bodyContains("Gift Box", receipt);
        TestAssert.bodyContains("$49.00", receipt)
    }

    @Test
    pub def testE2E_Modifiers_OptionalSingleAndMultiWithPriceDeltasAndDistinctCartLines(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scModifiersDistinctLinesAndCheckout) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scModifiersDistinctLinesAndCheckout) else ()
    }

    /// MFTF Modifier Validation: Missing required group or exceeding max_select returns 422 Unprocessable Entity.
    def scModifierValidationRejects422(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let s = TestSession.make(rc);
        let _ = TestSession.get("/products/home-barista-starter-bundle", app, s);

        // Bundle #12 requires "Select Bundle Coffee Lot" (group 3, required=true, minSelect=1)
        let rMissing = TestSession.postFormWithCsrf("/cart/items",
            ("product_id", "12") :: ("quantity", "1") :: Nil, app, s);
        TestAssert.status(422, rMissing);
        TestAssert.bodyContains("Select Bundle Coffee Lot", rMissing);

        // Product #1 "Gift & Brewing Add-Ons" has maxSelect=2; selecting 3 options (4,5,6) fails 422
        let rTooMany = TestSession.postFormWithCsrf("/cart/items",
            ("product_id", "1") :: ("quantity", "1") :: ("modifier_options", "4,5,6") :: Nil, app, s);
        TestAssert.status(422, rTooMany);
        TestAssert.bodyContains("at most 2", rTooMany)
    }

    @Test
    pub def testE2E_Modifiers_RequiredValidationAndMaxSelectReject422(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scModifierValidationRejects422) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scModifierValidationRejects422) else ()
    }

    /// MFTF Admin Modifier CRUD: Merchant creates a required modifier group and options -> storefront enforces and prices them.
    def scAdminModifierCrud(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let shopper = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/products/2/extras", app, admin);

        // Create required group on Product #2 (Colombia Huila Pink Bourbon)
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/products/2/modifiers/groups",
            ("name", "Roast Profile") :: ("selection_type", "single") ::
            ("required", "1") :: ("min_select", "1") :: ("max_select", "1") :: Nil,
            app, admin));

        // Seeded groups are 1..4 so newly created group id is 5
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/products/2/modifiers/groups/5/options",
            ("name", "Competition Reserve") :: ("sku_suffix", "COMP") :: ("price_delta_cents", "350") :: Nil,
            app, admin));

        let pdp = TestSession.get("/products/colombia-huila-pink-bourbon", app, shopper);
        TestAssert.ok(pdp);
        TestAssert.bodyContains("Roast Profile", pdp);
        TestAssert.bodyContains("Competition Reserve", pdp);

        // Missing required option -> 422
        let r422 = TestSession.postFormWithCsrf("/cart/items",
            ("product_id", "2") :: ("quantity", "1") :: Nil, app, shopper);
        TestAssert.status(422, r422);

        // Seeded options are 1..10 so newly created option id is 11 -> $24.00 + $3.50 = $27.50
        TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
            ("product_id", "2") :: ("quantity", "1") :: ("modifier_options", "11") :: Nil, app, shopper));
        let cartPg = TestSession.get("/cart", app, shopper);
        TestAssert.ok(cartPg);
        TestAssert.bodyContains("Competition Reserve", cartPg);
        TestAssert.bodyContains("$27.50", cartPg)
    }

    @Test
    pub def testE2E_Modifiers_AdminCrudCreateGroupAndOptions(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scAdminModifierCrud) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scAdminModifierCrud) else ()
    }

    /// MFTF Bundle Product: Configure required coffee lot + optional bundle accessory -> checkout receipt reflects bundle total.
    def scBundleProductConfigureAndCheckout(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let s = TestSession.make(rc);
        let pdp = TestSession.get("/products/home-barista-starter-bundle", app, s);
        TestAssert.ok(pdp);
        TestAssert.bodyContains("Home Barista Starter Bundle", pdp);
        TestAssert.bodyContains("Select Bundle Coffee Lot", pdp);
        TestAssert.bodyContains("Bundle Accessories", pdp);

        // Base $49.00 + Colombia Pink Bourbon (#8, +$2.00) + Add 100 V60 Filters (#10, +$7.00) = $58.00
        TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
            ("product_id", "12") :: ("quantity", "1") :: ("modifier_options", "8,10") :: Nil, app, s));
        let cartPg = TestSession.get("/cart", app, s);
        TestAssert.ok(cartPg);
        TestAssert.bodyContains("Colombia Pink Bourbon 250g", cartPg);
        TestAssert.bodyContains("Add 100 V60 Filters", cartPg);
        TestAssert.bodyContains("$58.00", cartPg);

        let receiptUrl = submitCheckout(
            "bundle@example.com", "Bundle Buyer", "50 Oak Ave", "Portland", "OR", "97209", "United States", "pickup",
            app, s
        );
        let receipt = TestSession.get(receiptUrl, app, s);
        TestAssert.ok(receipt);
        TestAssert.bodyContains("Home Barista Starter Bundle", receipt);
        TestAssert.bodyContains("$58.00", receipt)
    }

    @Test
    pub def testE2E_BundleProduct_ConfigureRequiredAndOptionalComponentsCheckout(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scBundleProductConfigureAndCheckout) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scBundleProductConfigureAndCheckout) else ()
    }

    /// MFTF Grouped Product: Visit grouped PDP -> submit multiple child quantities in one POST /cart/grouped call.
    def scGroupedProductMultiQtyAdd(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let s = TestSession.make(rc);
        let pdp = TestSession.get("/products/tasting-flight-grouped", app, s);
        TestAssert.ok(pdp);
        TestAssert.bodyContains("Tasting Flight", pdp);
        TestAssert.bodyContains("Ethiopia Yirgacheffe", pdp);
        TestAssert.bodyContains("Colombia Huila Pink Bourbon", pdp);

        TestAssert.status(303, TestSession.postFormWithCsrf("/cart/grouped",
            ("qty_1", "2") :: ("qty_2", "1") :: ("qty_3", "0") :: Nil, app, s));

        let cartPg = TestSession.get("/cart", app, s);
        TestAssert.ok(cartPg);
        TestAssert.bodyContains("Ethiopia Yirgacheffe", cartPg);
        TestAssert.bodyContains("Colombia Huila Pink Bourbon", cartPg);
        // 2x $22.00 ($44.00) + 1x $24.00 ($24.00) = $68.00
        TestAssert.bodyContains("$68.00", cartPg)
    }

    @Test
    pub def testE2E_GroupedProduct_MultiQtyAddToBagFromPdp(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scGroupedProductMultiQtyAdd) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scGroupedProductMultiQtyAdd) else ()
    }

    /// MFTF Virtual/Downloadable Checkout: Digital-only cart auto-waives shipping fee ($0.00) and shipping address fields.
    def scVirtualDigitalWaivesShippingAndAddress(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let s = TestSession.make(rc);
        let _ = TestSession.get("/products/master-dial-in-handbook", app, s);
        TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
            ("product_id", "11") :: ("quantity", "1") :: Nil, app, s));

        let coPg = TestSession.get("/checkout", app, s);
        TestAssert.ok(coPg);
        TestAssert.bodyContains("$14.00", coPg);

        // Submit checkout with completely blank physical address and standard shipping selected -> auto-waived!
        let loc = submitCheckout(
            "digital@example.com", "Digital Reader", "", "", "", "", "", "standard",
            app, s
        );
        let receipt = TestSession.get(loc, app, s);
        TestAssert.ok(receipt);
        TestAssert.bodyContains("Master Dial-In Brewing Handbook", receipt);
        TestAssert.bodyContains("$14.00", receipt);
        TestAssert.bodyContains("FREE", receipt)
    }

    @Test
    pub def testE2E_VirtualAndDownloadable_AutoWaivesShippingFeeAndAddressAtCheckout(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scVirtualDigitalWaivesShippingAndAddress) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scVirtualDigitalWaivesShippingAndAddress) else ()
    }

    /// MFTF Cart Price Rules (BOGO / Buy-X-Get-Y): 3x Barista Scale (#9, accessories) auto-gets 1 free (-$64.00) + Admin CRUD.
    def scBogoCartRuleAndAdminCrud(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let shopper = TestSession.make(rc);
        let admin = TestSession.make(rc);
        let _ = TestSession.get("/products/barista-flow-scale", app, shopper);
        TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
            ("product_id", "9") :: ("quantity", "3") :: Nil, app, shopper));

        // 3 x $64.00 = $192.00; Buy 2 Get 1 Free -> -$64.00 -> $128.00
        let cartPg = TestSession.get("/cart", app, shopper);
        TestAssert.ok(cartPg);
        TestAssert.bodyContains("Buy 2 Get 1 Free Accessories", cartPg);
        TestAssert.bodyContains("$192.00", cartPg);
        TestAssert.bodyContains("-$64.00", cartPg);
        TestAssert.bodyContains("$128.00", cartPg);

        let receiptUrl = submitCheckout(
            "bogo@example.com", "Bogo Buyer", "10 Main St", "Portland", "OR", "97209", "United States", "pickup",
            app, shopper
        );
        let receipt = TestSession.get(receiptUrl, app, shopper);
        TestAssert.ok(receipt);
        TestAssert.bodyContains("-$64.00", receipt);
        TestAssert.bodyContains("$128.00", receipt);

        // Admin creates and toggles a custom Cart Price Rule on /admin/pricing
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/pricing", app, admin);
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pricing/cart-rules",
            ("name", "Brewers 15% Auto Promo") :: ("rule_kind", "category_pct") ::
            ("target_category", "brewers") :: ("target_sku", "") ::
            ("buy_qty", "1") :: ("get_qty", "1") :: ("discount_pct", "15") :: ("discount_cents", "0") :: Nil,
            app, admin));
        let pricingAfter = TestSession.get("/admin/pricing", app, admin);
        TestAssert.ok(pricingAfter);
        TestAssert.bodyContains("Brewers 15% Auto Promo", pricingAfter);
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pricing/cart-rules/2/toggle", Nil, app, admin))
    }

    @Test
    pub def testE2E_CartPriceRules_BogoBuy2Get1FreeAccessoriesAndAdminCrud(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scBogoCartRuleAndAdminCrud) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scBogoCartRuleAndAdminCrud) else ()
    }

    /// MFTF Category Hierarchy Tree: Admin creates child sub-category -> storefront renders indented tree & GraphQL exposes parentId.
    def scCategoryHierarchyTree(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let shopper = TestSession.make(rc);

        // Seeded sub-category renders on storefront
        let home0 = TestSession.get("/", app, shopper);
        TestAssert.ok(home0);
        TestAssert.bodyContains("Single-Origin Micro-Lots", home0);

        // Admin creates child category under Grinders (#2)
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/categories", app, admin);
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/categories",
            ("slug", "hand-grinders") :: ("name", "Hand Grinders") ::
            ("description", "Portable manual burr grinders.") :: ("parent_id", "2") :: Nil,
            app, admin));

        let home1 = TestSession.get("/", app, shopper);
        TestAssert.ok(home1);
        TestAssert.bodyContains("Hand Grinders", home1);

        let gql = E2EHarness.postGraphQl("{ categories { slug name parentId } }", app, shopper);
        TestAssert.ok(gql);
        TestAssert.bodyContains("hand-grinders", gql);
        TestAssert.bodyContains("parentId", gql)
    }

    @Test
    pub def testE2E_Categories_HierarchicalSubCategoryAdminCreateAndStorefrontTree(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scCategoryHierarchyTree) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scCategoryHierarchyTree) else ()
    }

    /// MFTF Runtime Admin ACL Enforcement: catalog_manager can access /admin/products & /admin/cms-blocks, but gets 403 on /admin/orders & /admin/security.
    def scRuntimeAdminAclEnforcement(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/security", app, admin);

        // Downgrade admin user #2 to catalog_manager (permissions: "catalog,content,marketing")
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/security/assign-role",
            ("user_id", "2") :: ("role_code", "catalog_manager") :: Nil, app, admin));

        // Permitted modules -> 200 OK
        TestAssert.ok(TestSession.get("/admin/products", app, admin));
        TestAssert.ok(TestSession.get("/admin/cms-blocks", app, admin));
        TestAssert.ok(TestSession.get("/admin/pricing", app, admin));

        // Restricted modules -> 403 Forbidden
        TestAssert.status(403, TestSession.get("/admin/orders", app, admin));
        TestAssert.status(403, TestSession.get("/admin/invoices", app, admin));
        TestAssert.status(403, TestSession.get("/admin/security", app, admin));
        TestAssert.status(403, TestSession.get("/admin/system", app, admin))
    }

    @Test
    pub def testE2E_AdminAcl_RuntimePerModulePermissionEnforcement403(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scRuntimeAdminAclEnforcement) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scRuntimeAdminAclEnforcement) else ()
    }

    /// MFTF Admin Login 2FA Challenge Gate: Admin with enabled TOTP is gated at /login/2fa before gaining /admin access.
    def scAdminLogin2faChallengeGate(ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/security", app, admin);

        // Setup & enable TOTP 2FA on admin account
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/setup", Nil, app, admin));
        let setupPg = TestSession.get("/admin/security", app, admin);
        match E2EHarness.extractTotpSecret(Response.body(setupPg)) {
            case None => Assert.fail("Expected TOTP secret on /admin/security")
            case Some(secret) =>
                match Totp.generateCode(secret, ctx#nowMs) {
                    case Err(e) => Assert.fail("Totp.generateCode failed: ${e}")
                    case Ok(validCode) =>
                        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/enable",
                            ("totp_code", validCode) :: Nil, app, admin));

                        // Logout and log back in -> must redirect 303 to /login/2fa instead of /
                        TestAssert.status(303, TestSession.postFormWithCsrf("/logout", Nil, app, admin));
                        let _ = TestSession.get("/login", app, admin);
                        let loginResp = TestSession.postFormWithCsrf("/login",
                            ("email", "admin@weftroasters.com") :: ("password", "admin123") :: Nil, app, admin);
                        TestAssert.status(303, loginResp);
                        assertEq(expected = Some("/login/2fa"), Response.header("Location", loginResp));

                        // While pending 2FA, /admin is STILL blocked (303 /login)
                        let blocked = TestSession.get("/admin", app, admin);
                        TestAssert.status(303, blocked);
                        assertEq(expected = Some("/login"), Response.header("Location", blocked));

                        // Challenge page loads 200 OK; wrong code returns 422
                        let chalPg = TestSession.get("/login/2fa", app, admin);
                        TestAssert.ok(chalPg);
                        TestAssert.bodyContains("Two-Factor", chalPg);
                        let badPost = TestSession.postFormWithCsrf("/login/2fa", ("totp_code", "000000") :: Nil, app, admin);
                        TestAssert.status(422, badPost);

                        // Valid RFC 6238 code completes login -> 303 /admin -> 200 OK
                        let okPost = TestSession.postFormWithCsrf("/login/2fa", ("totp_code", validCode) :: Nil, app, admin);
                        TestAssert.status(303, okPost);
                        assertEq(expected = Some("/admin"), Response.header("Location", okPost));
                        TestAssert.ok(TestSession.get("/admin", app, admin))
                }
        }
    }

    @Test
    pub def testE2E_TwoFactorAuth_AdminLoginRequiresTotpChallengeGate(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scAdminLogin2faChallengeGate) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scAdminLogin2faChallengeGate) else ()
    }

    /// MFTF Headless GraphQL Mutations & Modifiers: createEmptyCart -> addSimpleProductsToCart(optionIds) -> cart query -> applyCouponToCart -> subscribeEmailToNewsletter.
    def scGraphQlMutationsAndModifiers(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let s = TestSession.make(rc);

        // 1. Product query exposes modifierGroups
        let prodQ = E2EHarness.postGraphQl("{ product(slug: \"ethiopia-yirgacheffe\") { name modifierGroups } }", app, s);
        TestAssert.ok(prodQ);
        TestAssert.bodyContains("Grind Preference", prodQ);
        TestAssert.bodyContains("Fine Espresso", prodQ);

        // 2. mutation { createEmptyCart }
        let createR = E2EHarness.postGraphQl("mutation { createEmptyCart }", app, s);
        TestAssert.ok(createR);
        let cartId = match Json.parse(Response.body(createR)) {
            case Ok(j) =>
                match Json.getField("data", j) |> Option.flatMap(d -> Json.getField("createEmptyCart", d)) {
                    case Some(Json.JString(cid)) => cid
                    case _ => { Assert.fail("Expected string data.createEmptyCart in: ${Response.body(createR)}"); "" }
                }
            case Err(e) => { Assert.fail("Invalid JSON: ${e}"); "" }
        };
        assertTrue(String.startsWith({prefix = "gql-"}, cartId));

        // 3. mutation { addSimpleProductsToCart(cartId, sku, quantity, optionIds: "3,4") } -> $22 + $1 + $4 = 2700 cents
        let addQ = "mutation { addSimpleProductsToCart(cartId: \"${cartId}\", sku: \"COF-ETH-01\", quantity: 1, optionIds: \"3,4\") { cartId itemCount subtotalCents items } }";
        let addR = E2EHarness.postGraphQl(addQ, app, s);
        TestAssert.ok(addR);
        TestAssert.bodyContains("2700", addR);
        TestAssert.bodyContains("Fine Espresso", addR);
        TestAssert.bodyContains("Gift Box", addR);

        // 4. query { cart(cartId) }
        let cartQ = E2EHarness.postGraphQl("{ cart(cartId: \"${cartId}\") { cartId itemCount subtotalCents } }", app, s);
        TestAssert.ok(cartQ);
        TestAssert.bodyContains("2700", cartQ);

        // 5. mutation { applyCouponToCart(cartId, couponCode: "WELCOME10") } -> 10% of 2700 = 270 discount
        let coupQ = "mutation { applyCouponToCart(cartId: \"${cartId}\", couponCode: \"WELCOME10\") { couponCode discountCents totalCents } }";
        let coupR = E2EHarness.postGraphQl(coupQ, app, s);
        TestAssert.ok(coupR);
        TestAssert.bodyContains("WELCOME10", coupR);
        TestAssert.bodyContains("270", coupR);

        // 6. mutation { subscribeEmailToNewsletter }
        let nlR = E2EHarness.postGraphQl("mutation { subscribeEmailToNewsletter(email: \"headless@example.com\") { email status } }", app, s);
        TestAssert.ok(nlR);
        TestAssert.bodyContains("headless@example.com", nlR);
        TestAssert.bodyContains("subscribed", nlR)
    }

    @Test
    pub def testE2E_GraphQl_MutationsCreateCartAddWithModifiersApplyCouponAndNewsletter(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scGraphQlMutationsAndModifiers) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scGraphQlMutationsAndModifiers) else ()
    }
}
