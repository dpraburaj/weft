mod E2E.TestE2ECompleteCommerceParity {
    use Assert.{assertEq, assertTrue}
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.App
    use weft::Weft.Json
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    def submitCheckoutFull(
        fields: List[(String, String)],
        app: App[ef],
        browser: TestSession[r]
    ): String \ ef + r + Assert = {
        let _ = TestSession.get("/checkout", app, browser);
        let r = TestSession.postFormWithCsrf("/checkout", fields, app, browser);
        TestAssert.status(303, r);
        match Response.header("Location", r) {
            case Some(loc) => loc
            case None      => { Assert.fail("Expected 303 redirect from /checkout"); "" }
        }
    }

    // 1. Per-product tax_class (exempt = 0%, reduced = 50%, taxable = 100%) enforced in checkout & order total
    @Test
    pub def testExemptDigitalProductPaysZeroTaxInCaliforniaWhileTaxableItemPaysFullTax(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Enterprise Commerce Parity", "Customer", "Exempt digital product pays zero tax in california while taxable item pays full tax", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);
            let _ = TestSession.get("/products/master-dial-in-handbook", app, s);
            // Add Product #11 (downloadable, tax_class = "exempt", $14.00) + Product #1 (taxable, $22.00)
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "11") :: ("quantity", "1") :: Nil, app, s));
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "1") :: Nil, app, s));

            // Ship to California (8.25% = 825 bps):
            // Only the $22.00 taxable line is taxed: 2200 * 825 / 10000 = 181 cents ($1.81)
            // (If the $14.00 exempt line had been taxed, tax would have been 3600 * 825 / 10000 = $2.97!)
            // Subtotal = $36.00, Shipping (pickup) = FREE, Tax = $1.81, Total = $37.81
            let loc = submitCheckoutFull(
                ("customer_email", "tax@example.com") :: ("shipping_name", "Tax Buyer") ::
                ("address", "100 Main") :: ("city", "Los Angeles") :: ("region", "CA") ::
                ("postal_code", "90001") :: ("country", "United States") ::
                ("shipping_method", "pickup") :: ("payment_method", "card") ::
                ("payment_token", "tok_visa_ok") :: Nil,
                app, s
            );
            let receipt = TestSession.get(loc, app, s);
            TestAssert.ok(receipt);
            TestAssert.bodyContains("$36.00", receipt);
            TestAssert.bodyContains("$1.82", receipt);
            TestAssert.bodyContains("$37.82", receipt)
        })

    // 2. Real variant weight_grams determines Table-Rate Shipping bracket
    @Test
    pub def testTableRateShippingCalculatesCostFromActualVariantWeightGrams(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Enterprise Commerce Parity", "Shopper", "Table rate shipping calculates cost from actual variant weight grams", (_ctx, app) -> region rc {
            let light = TestSession.make(rc);
            let heavy = TestSession.make(rc);

            // Light item: 1x Ethiopia Coffee (#1, weight_grams = 250 <= 1000g -> $6.50 US table rate)
            let _ = TestSession.get("/", app, light);
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "1") :: Nil, app, light));
            let lightSum = TestSession.get("/checkout/summary?shipping_method=tablerate&country=United%20States&region=OR", app, light);
            TestAssert.ok(lightSum);
            TestAssert.bodyContains("$6.50", lightSum);

            // Heavy item: 2x Home Barista Starter Bundle (#12, weight_grams=700 each -> 1400g >= 1001g -> $12.00 US table rate)
            let _ = TestSession.get("/", app, heavy);
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "12") :: ("quantity", "2") :: ("modifier_options", "7") :: Nil, app, heavy));
            let heavySum = TestSession.get("/checkout/summary?shipping_method=tablerate&country=United%20States&region=OR", app, heavy);
            TestAssert.ok(heavySum);
            TestAssert.bodyContains("$12.00", heavySum)
        })

    // 3. Parent category rollup filtering includes products assigned to child sub-categories
    @Test
    pub def testFilteringByParentCategoryIncludesProductsFromChildSubCategories(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Enterprise Commerce Parity", "Shopper", "Filtering by parent category includes products from child sub categories", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/products/1/edit", app, admin);

            // Move Product #1 (Ethiopia Yirgacheffe) into child sub-category "single-origin-coffee" (parent_id = 1 / "coffee")
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/products/1",
                ("name", "Ethiopia Yirgacheffe") :: ("category", "single-origin-coffee") ::
                ("vendor", "Weft Roasters") :: ("status", "active") :: ("tags", "coffee,floral") ::
                ("description", "Washed floral Ethiopian single-origin.") ::
                ("meta_title", "Ethiopia Yirgacheffe") :: ("meta_description", "Single origin coffee") ::
                ("price_cents", "2200") :: ("compare_at_price_cents", "") :: Nil,
                app, admin));

            // Filtering by child category finds it
            let childPg = TestSession.get("/?category=single-origin-coffee", app, shopper);
            TestAssert.ok(childPg);
            TestAssert.bodyContains("Ethiopia Yirgacheffe", childPg);

            // Filtering by parent category ("coffee") ALSO includes it via rollup!
            let parentPg = TestSession.get("/?category=coffee", app, shopper);
            TestAssert.ok(parentPg);
            TestAssert.bodyContains("Ethiopia Yirgacheffe", parentPg)
        })

    // 4. Multi-currency Store View persists EUR currency code, converted total & exchange rate onto placed order
    @Test
    pub def testSwitchingToEuStoreViewPersistsEuroCurrencyAndExchangeRateOnOrder(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Enterprise Commerce Parity", "Shopper", "Switching to EU store view persists euro currency and exchange rate on order", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);
            let _ = TestSession.get("/", app, s);

            // Switch storefront to EU Store (EUR, 9200 bps = 0.92x)
            TestAssert.status(303, TestSession.postFormWithCsrf("/store/switch",
                ("store_view", "eu") :: ("return_to", "/") :: Nil, app, s));

            // Add Product #1 ($22.00 USD -> 2200 * 9200 / 10000 = 2024 cents = €20.24 EUR)
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "1") :: Nil, app, s));

            let loc = submitCheckoutFull(
                ("customer_email", "eu@example.com") :: ("shipping_name", "EU Buyer") ::
                ("address", "10 Strasse") :: ("city", "Portland") :: ("region", "OR") ::
                ("postal_code", "97209") :: ("country", "United States") ::
                ("shipping_method", "pickup") :: ("payment_method", "card") ::
                ("payment_token", "tok_visa_ok") :: Nil,
                app, s
            );
            let receipt = TestSession.get(loc, app, s);
            TestAssert.ok(receipt);
            TestAssert.bodyContains("EUR", receipt);
            TestAssert.bodyContains("€20.24", receipt);
            TestAssert.bodyContains("9200 bps", receipt)
        })

    // 5. Separate Billing vs Shipping Address persisted & displayed on Order Receipt
    @Test
    pub def testGuestChecksOutWithSeparateBillingAndShippingAddresses(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Enterprise Commerce Parity", "Guest", "Guest checks out with separate billing and shipping addresses", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);
            let _ = TestSession.get("/", app, s);
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "1") :: Nil, app, s));

            let loc = submitCheckoutFull(
                ("customer_email", "corp@example.com") :: ("shipping_name", "Warehouse Receiving") ::
                ("address", "412 NW 11th Ave") :: ("city", "Portland") :: ("region", "OR") ::
                ("postal_code", "97209") :: ("country", "United States") ::
                ("billing_same_as_shipping", "0") ::
                ("billing_name", "Acme Finance Dept") :: ("billing_address", "500 Market St Suite 900") ::
                ("billing_city", "San Francisco") :: ("billing_region", "CA") ::
                ("billing_postal_code", "94105") :: ("billing_country", "United States") ::
                ("shipping_method", "pickup") :: ("payment_method", "card") ::
                ("payment_token", "tok_visa_ok") :: Nil,
                app, s
            );
            let receipt = TestSession.get(loc, app, s);
            TestAssert.ok(receipt);
            TestAssert.bodyContains("412 NW 11th Ave", receipt);
            TestAssert.bodyContains("Bill To:", receipt);
            TestAssert.bodyContains("Acme Finance Dept", receipt);
            TestAssert.bodyContains("500 Market St Suite 900", receipt)
        })

    // 6. Layered Navigation by EAV Attributes (Origin / Process facets)
    @Test
    pub def testShopperFiltersCatalogByEavOriginAndProcessAttributeFacets(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Enterprise Commerce Parity", "Shopper", "Shopper filters catalog by EAV origin and process attribute facets", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);
            let home = TestSession.get("/", app, s);
            TestAssert.ok(home);
            TestAssert.bodyContains("Filter by Spec:", home);
            TestAssert.bodyContains("Washed", home);

            let filtered = TestSession.get("/?attr_code=process&attr_value=Washed", app, s);
            TestAssert.ok(filtered);
            TestAssert.bodyContains("Ethiopia Yirgacheffe", filtered);
            TestAssert.bodyNotContains("Precision 64mm Burr Grinder", filtered)
        })

    // 7. Wishlist Move-to-Cart and Add-All-to-Cart actions
    @Test
    pub def testCustomerMovesSingleAndAllWishlistItemsDirectlyIntoCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Enterprise Commerce Parity", "Customer", "Customer moves single and all wishlist items directly into cart", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "coffee123", app, cust);
            let _ = TestSession.get("/wishlist", app, cust);

            // Save Product #1 & Product #2 to wishlist
            TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/toggle",
                ("product_id", "1") :: ("return_to", "/wishlist") :: Nil, app, cust));
            TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/toggle",
                ("product_id", "2") :: ("return_to", "/wishlist") :: Nil, app, cust));

            // Move single item (#1) directly to cart -> removes #1 from wishlist & puts in cart
            TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/1/move-to-cart", Nil, app, cust));
            let cart1 = TestSession.get("/cart", app, cust);
            TestAssert.ok(cart1);
            TestAssert.bodyContains("Ethiopia Yirgacheffe", cart1);

            // Add all remaining wishlist items (#2) to cart
            TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/add-all-to-cart", Nil, app, cust));
            let cart2 = TestSession.get("/cart", app, cust);
            TestAssert.ok(cart2);
            TestAssert.bodyContains("Colombia Huila Pink Bourbon", cart2);

            let emptyWl = TestSession.get("/wishlist", app, cust);
            TestAssert.bodyContains("Your wishlist is empty", emptyWl)
        })

    // 8. Authenticated Change Password in /account + login verification
    @Test
    pub def testCustomerChangesPasswordFromAccountPageAndLogsInWithNewPassword(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Enterprise Commerce Parity", "Customer", "Customer changes password from account page and logs in with new password", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "coffee123", app, cust);
            let _ = TestSession.get("/account", app, cust);

            // Wrong current password rejected cleanly
            TestAssert.status(303, TestSession.postFormWithCsrf("/account/password",
                ("current_password", "wrongpass") :: ("new_password", "NewStrongPass99") :: ("confirm_password", "NewStrongPass99") :: Nil,
                app, cust));
            let accErr = TestSession.get("/account", app, cust);
            TestAssert.bodyContains("Current password is incorrect", accErr);

            // Valid change succeeds
            TestAssert.status(303, TestSession.postFormWithCsrf("/account/password",
                ("current_password", "coffee123") :: ("new_password", "NewStrongPass99") :: ("confirm_password", "NewStrongPass99") :: Nil,
                app, cust));
            let accOk = TestSession.get("/account", app, cust);
            TestAssert.bodyContains("Your password has been updated", accOk);

            // Logout: old password fails (422), new password succeeds (303 /)
            TestAssert.status(303, TestSession.postFormWithCsrf("/logout", Nil, app, cust));
            let badLogin = E2EHarness.login("ada@example.com", "coffee123", app, cust);
            TestAssert.status(422, badLogin);
            let goodLogin = E2EHarness.login("ada@example.com", "NewStrongPass99", app, cust);
            TestAssert.status(303, goodLogin)
        })

    // 9. Order Hold / Unhold & Customer-Visible Order Comments
    @Test
    pub def testAdminPlacesOrderOnHoldReleasesHoldAndPostsCustomerVisibleComment(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Enterprise Commerce Parity", "Admin", "Admin places order on hold releases hold and posts customer visible comment", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "coffee123", app, cust);
            let _ = TestSession.get("/", app, cust);
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "1") :: Nil, app, cust));
            let orderUrl = submitCheckoutFull(
                ("customer_email", "ada@example.com") :: ("shipping_name", "Ada Lovelace") ::
                ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
                ("postal_code", "97209") :: ("country", "United States") ::
                ("shipping_method", "pickup") :: ("payment_method", "card") ::
                ("payment_token", "tok_visa_ok") :: Nil,
                app, cust
            );

            let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/orders/1", app, admin);

            // Put order on hold
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/1/hold", Nil, app, admin));
            let heldPg = TestSession.get("/admin/orders/1", app, admin);
            TestAssert.bodyContains("on_hold", heldPg);

            // Release hold
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/1/unhold", Nil, app, admin));
            let unheldPg = TestSession.get("/admin/orders/1", app, admin);
            TestAssert.bodyContains("released from hold", unheldPg);

            // Post customer-visible comment -> appears on customer's order receipt page!
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/orders/1/note",
                ("note", "Your micro-lot is roasting today and ships tomorrow morning!") ::
                ("visible_to_customer", "1") :: Nil,
                app, admin));
            let custView = TestSession.get(orderUrl, app, cust);
            TestAssert.ok(custView);
            TestAssert.bodyContains("Order Updates from Merchant:", custView);
            TestAssert.bodyContains("Your micro-lot is roasting today", custView)
        })

    // 10. Min/Max Sale Qty Enforcement (422) & Backorders Allowed Override
    @Test
    pub def testProductEnforcesMinMaxOrderQuantityAndAllowsBackordersWhenEnabled(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Enterprise Commerce Parity", "Shopper", "Product enforces min max order quantity and allows backorders when enabled", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/products/1/extras", app, admin);

            // Configure Product #1: allow_backorders=1, min_sale_qty=2, max_sale_qty=500
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/products/1/inventory-policy",
                ("allow_backorders", "1") :: ("min_sale_qty", "2") :: ("max_sale_qty", "500") :: Nil,
                app, admin));

            let _ = TestSession.get("/products/ethiopia-yirgacheffe", app, shopper);
            // Qty 1 violates min_sale_qty=2 -> 422
            TestAssert.status(422, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper));
            // Qty 501 violates max_sale_qty=500 -> 422
            TestAssert.status(422, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "501") :: Nil, app, shopper));

            // Qty 150 exceeds current stock (~42) -> ALLOWED because allow_backorders=1!
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "150") :: Nil, app, shopper));
            let loc = submitCheckoutFull(
                ("customer_email", "bo@example.com") :: ("shipping_name", "Backorder Cafe") ::
                ("address", "10 Cafe St") :: ("city", "Portland") :: ("region", "OR") ::
                ("postal_code", "97209") :: ("country", "United States") ::
                ("shipping_method", "pickup") :: ("payment_method", "card") ::
                ("payment_token", "tok_visa_ok") :: Nil,
                app, shopper
            );
            let receipt = TestSession.get(loc, app, shopper);
            TestAssert.ok(receipt);
            TestAssert.bodyContains("Ethiopia Yirgacheffe", receipt)
        })

    // 11. Full Headless GraphQL Checkout (updateCartItems, removeItemFromCart, placeOrder, generateCustomerToken, customer)
    @Test
    pub def testHeadlessGraphQlUpdatesCartRemovesItemPlacesOrderAndAuthenticatesCustomer(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Enterprise Commerce Parity", "API Client", "Headless GraphQL updates cart removes item places order and authenticates customer", (_ctx, app) -> region rc {
        let s = TestSession.make(rc);

        // 1. Create empty cart
        let createR = E2EHarness.postGraphQl("mutation { createEmptyCart }", app, s);
        let cartId = match Json.parse(Response.body(createR)) {
            case Ok(j) =>
                match Json.getField("data", j) |> Option.flatMap(d -> Json.getField("createEmptyCart", d)) {
                    case Some(Json.JString(cid)) => cid
                    case _ => { Assert.fail("Expected data.createEmptyCart"); "" }
                }
            case Err(e) => { Assert.fail("Invalid JSON: ${e}"); "" }
        };

        // 2. Add two products (#1 Ethiopia $22 and #2 Colombia $24)
        let add1 = E2EHarness.postGraphQl(
            "mutation { addSimpleProductsToCart(cartId: \"${cartId}\", sku: \"COF-ETH-01\", quantity: 1) { cartId itemCount subtotalCents items } }",
            app, s);
        TestAssert.ok(add1);
        let line1Id = extractFirstLineId(Response.body(add1));

        let add2 = E2EHarness.postGraphQl(
            "mutation { addSimpleProductsToCart(cartId: \"${cartId}\", sku: \"COF-COL-02\", quantity: 1) { cartId itemCount subtotalCents items } }",
            app, s);
        TestAssert.ok(add2);
        TestAssert.bodyContains("4600", add2);

        // 3. updateCartItems -> bump line1 qty to 2 ($44 + $24 = $68 = 6800 cents)
        let updR = E2EHarness.postGraphQl(
            "mutation { updateCartItems(cartId: \"${cartId}\", lineId: ${line1Id}, quantity: 2) { cartId itemCount subtotalCents } }",
            app, s);
        TestAssert.ok(updR);
        TestAssert.bodyContains("6800", updR);

        // 4. removeItemFromCart -> remove line1, leaving only Colombia ($24 = 2400 cents)
        let remR = E2EHarness.postGraphQl(
            "mutation { removeItemFromCart(cartId: \"${cartId}\", lineId: ${line1Id}) { cartId itemCount subtotalCents } }",
            app, s);
        TestAssert.ok(remR);
        TestAssert.bodyContains("2400", remR);

        // 5. placeOrder via GraphQL for ada@example.com
        let placeR = E2EHarness.postGraphQl(
            "mutation { placeOrder(cartId: \"${cartId}\", email: \"ada@example.com\", name: \"Ada Lovelace\", address: \"12 Engine Way\", city: \"Portland\", region: \"OR\", postalCode: \"97209\", country: \"United States\", paymentToken: \"tok_visa_ok\") { orderId orderNumber status totalCents accessToken } }",
            app, s);
        TestAssert.ok(placeR);
        TestAssert.bodyContains("2400", placeR);
        TestAssert.bodyContains("paid", placeR);

        // 6. generateCustomerToken + authenticated customer query shows the placed order!
        let tokR = E2EHarness.postGraphQl(
            "mutation { generateCustomerToken(email: \"ada@example.com\", password: \"coffee123\") { token userId email name } }",
            app, s);
        TestAssert.ok(tokR);
        let custTok = match Json.parse(Response.body(tokR)) {
            case Ok(j) =>
                match Json.getField("data", j)
                    |> Option.flatMap(d -> Json.getField("generateCustomerToken", d))
                    |> Option.flatMap(m -> Json.getField("token", m)) {
                    case Some(Json.JString(t)) => t
                    case _ => { Assert.fail("Expected customer JWT token in: ${Response.body(tokR)}"); "" }
                }
            case Err(e) => { Assert.fail("Invalid JSON: ${e}"); "" }
        };
        assertTrue(String.length(custTok) > 20);

        let custQ = E2EHarness.postGraphQl(
            "{ customer(token: \"${custTok}\") { id email name orders } }",
            app, s);
        TestAssert.ok(custQ);
        TestAssert.bodyContains("ada@example.com", custQ);
        TestAssert.bodyContains("2400", custQ)
    })

    def extractFirstLineId(jsonBody: String): Int64 \ Assert =
        match Json.parse(jsonBody) {
            case Ok(j) =>
                match Json.getField("data", j)
                    |> Option.flatMap(d -> Json.getField("addSimpleProductsToCart", d))
                    |> Option.flatMap(c -> Json.getField("items", c)) {
                    case Some(Json.JArray(first :: _)) =>
                        match Json.getField("lineId", first) {
                            case Some(Json.JInt(n)) => n
                            case _ => 1i64
                        }
                    case _ => 1i64
                }
            case Err(_) => 1i64
        }
}
