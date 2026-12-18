mod Tests.Cart.PromosGiftCardsAndBogo {
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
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

    /// Percent and fixed promo codes do not stack and replace cleanly.
    @Test
    pub def testShopperAppliesPercentAndFixedPromoCodesWithoutStacking(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Shopper", "Shopper applies percent and fixed promo codes without stacking", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let _ = TestSession.get("/", app, shopper);
            let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "3") :: Nil, app, shopper);

            let r1 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "WELCOME10") :: Nil, app, shopper);
            TestAssert.ok(r1);
            TestAssert.bodyContains("-$6.60", r1);

            let r2 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "SAVE15") :: Nil, app, shopper);
            TestAssert.ok(r2);
            TestAssert.bodyContains("-$15.00", r2);

            let r3 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "NOPE999") :: Nil, app, shopper);
            TestAssert.ok(r3);
            TestAssert.bodyContains("Unknown promo code", r3)
        })

    /// Apply GIFT-WE-5000 ($50 balance) to cart and redeem atomically at checkout.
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

    /// Buy 2 Get 1 Free accessories auto-applies in cart & checkout, plus admin creates/toggles cart rules.
    @Test
    pub def testBuyingThreeAccessoriesAutoAppliesBuyTwoGetOneFreeAndAdminManagesRules(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Shopper", "Buying three accessories auto applies buy two get one free and admin manages rules", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let admin = TestSession.make(rc);
            Behavior.action("Shopper adds 3 OLED Power Meters and gets 1 free automatically (-$64.00)", () -> {
                let _ = TestSession.get("/products/oled-usbc-power-meter", app, shopper);
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "9") :: ("quantity", "3") :: Nil, app, shopper));

                let cartPg = TestSession.get("/cart", app, shopper);
                TestAssert.ok(cartPg);
                TestAssert.bodyContains("Buy 2 Get 1 Free Accessories", cartPg);
                TestAssert.bodyContains("$192.00", cartPg);
                TestAssert.bodyContains("-$64.00", cartPg);
                TestAssert.bodyContains("$128.00", cartPg)
            });

            Behavior.action("Shopper checks out and BOGO discount persists on order receipt", () -> {
                let receiptUrl = submitCheckout(
                    "bogo@example.com", "Bogo Buyer", "10 Main St", "Portland", "OR", "97209", "United States", "pickup",
                    app, shopper
                );
                let receipt = TestSession.get(receiptUrl, app, shopper);
                TestAssert.ok(receipt);
                TestAssert.bodyContains("-$64.00", receipt);
                TestAssert.bodyContains("$128.00", receipt)
            });

            Behavior.action("Admin creates and toggles a custom category cart price rule", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/pricing", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pricing/cart-rules",
                    ("name", "Displays 15% Auto Promo") :: ("rule_kind", "category_pct") ::
                    ("target_category", "displays") :: ("target_sku", "") ::
                    ("buy_qty", "1") :: ("get_qty", "1") :: ("discount_pct", "15") :: ("discount_cents", "0") :: Nil,
                    app, admin));
                let pricingAfter = TestSession.get("/admin/pricing", app, admin);
                TestAssert.ok(pricingAfter);
                TestAssert.bodyContains("Displays 15% Auto Promo", pricingAfter);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pricing/cart-rules/2/toggle", Nil, app, admin))
            })
        })

    /// Admin creates a custom promo code and issues a new gift card that shoppers immediately redeem in cart.
    @Test
    pub def testAdminCreatesPromoCodeAndGiftCardThatShopperAppliesInCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Admin", "Admin creates promo code and gift card that shopper applies in cart", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);

            let _ = TestSession.get("/admin/discounts", app, admin);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/discounts",
                ("code", "LAUNCH25") :: ("kind", "percentage") :: ("percent_off", "25") ::
                ("value_cents", "0") :: ("min_subtotal_cents", "1000") :: ("description", "25% launch offer") :: Nil,
                app, admin));
            let discPg = TestSession.get("/admin/discounts", app, admin);
            TestAssert.bodyContains("LAUNCH25", discPg);

            let _ = TestSession.get("/admin/gift-cards", app, admin);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/gift-cards",
                ("code", "GIFT-VIP-1000") :: ("initial_cents", "1000") ::
                ("recipient_email", "vip@example.com") :: ("note", "VIP reward") :: Nil,
                app, admin));
            let gcAdmin = TestSession.get("/admin/gift-cards", app, admin);
            TestAssert.bodyContains("GIFT-VIP-1000", gcAdmin);

            // Shopper applies both the newly created promo code and gift card to 1x Pulse DAC ($22.00)
            let _ = TestSession.get("/", app, shopper);
            let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper);
            let rPromo = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "LAUNCH25") :: Nil, app, shopper);
            TestAssert.ok(rPromo);
            TestAssert.bodyContains("-$5.50", rPromo);

            let rGc = TestSession.hxPostFormWithCsrf("/cart/gift-card", ("gift_card_code", "GIFT-VIP-1000") :: Nil, app, shopper);
            TestAssert.ok(rGc);
            TestAssert.bodyContains("-$10.00", rGc)
        })

    /// Order discount (WELCOME10) combines cleanly with shipping discount (FREESHIP), plus public gift card balance lookup.
    @Test
    pub def testCombinableOrderAndFreeShippingPromosAndGiftCardBalanceLookup(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Shopper", "Shopper combines an order promo with free shipping and checks gift card balance", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);

            Behavior.action("Shopper checks live gift card balance and gets 404 for invalid code", () -> {
                let okBal = TestSession.get("/gift-cards/balance?code=GIFT-WE-5000", app, shopper);
                TestAssert.ok(okBal);
                TestAssert.bodyContains("\"balanceCents\":5000", okBal);
                TestAssert.bodyContains("$50.00", okBal);

                let badBal = TestSession.get("/gift-cards/balance?code=GIFT-NOPE", app, shopper);
                TestAssert.status(404, badBal)
            });

            Behavior.action("Shopper stacks WELCOME10 (10% off) with FREESHIP ($0 shipping) on a $44.00 bag", () -> {
                let _ = TestSession.get("/", app, shopper);
                let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "2") :: Nil, app, shopper);

                let r1 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "WELCOME10") :: Nil, app, shopper);
                TestAssert.ok(r1);
                TestAssert.bodyContains("-$4.40", r1);

                let r2 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "FREESHIP") :: Nil, app, shopper);
                TestAssert.ok(r2);
                TestAssert.bodyContains("combined with WELCOME10", r2);
                TestAssert.bodyContains("-$4.40", r2);
                TestAssert.bodyContains("FREE", r2);
                TestAssert.bodyContains("$39.60", r2)
            })
        })
}
