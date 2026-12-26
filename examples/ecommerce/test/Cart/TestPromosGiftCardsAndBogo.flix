mod Tests.Cart.PromosGiftCardsAndBogo {
    use Support.E2EHarness
    use weft::Weft.App
    use weft::Weft.Behavior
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
        TestAssert.redirectLocation(r)
    }

    /// Percent and fixed promo codes do not stack and replace cleanly.
    @Test
    pub def testShopperAppliesPercentAndFixedPromoCodesWithoutStacking(): Unit \ {IO, Assert} =
        E2EHarness.behavior("07 Pricing & Promotions", "Shopper", "07.06 Apply percent and fixed promo codes without stacking and reject unknown codes (extends 07.05)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            Behavior.action("Shopper adds three Pulse USB-C DAC units to cart", () -> {
                TestAssert.ok(TestSession.get("/", app, shopper));
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "3") :: Nil, app, shopper))
            });

            Behavior.action("Applying WELCOME10 deducts 10% (-$6.60) from cart", () -> {
                let r1 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "WELCOME10") :: Nil, app, shopper);
                TestAssert.ok(r1);
                TestAssert.bodyContains("-$6.60", r1)
            });

            Behavior.action("Applying SAVE15 replaces the percentage promo with a flat -$15.00 discount", () -> {
                let r2 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "SAVE15") :: Nil, app, shopper);
                TestAssert.ok(r2);
                TestAssert.bodyContains("-$15.00", r2)
            });

            Behavior.action("Submitting an unknown promo code displays an error message", () -> {
                let r3 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "NOPE999") :: Nil, app, shopper);
                TestAssert.ok(r3);
                TestAssert.bodyContains("Unknown promo code", r3)
            })
        })

    /// Apply GIFT-WE-5000 ($50 balance) to cart and redeem atomically at checkout.
    @Test
    pub def testShopperAppliesAndRedeemsGiftCardBalanceAtCheckout(): Unit \ {IO, Assert} =
        E2EHarness.behavior("07 Pricing & Promotions", "Customer", "07.10 Redeem gift card balance to cover checkout total atomically (extends 07.09)", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            Behavior.action("Customer signs in and adds a Pulse USB-C DAC to cart", () -> {
                TestAssert.status(303, E2EHarness.login("ada@example.com", "tech123", app, cust));
                TestAssert.ok(TestSession.get("/", app, cust));
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, cust))
            });

            Behavior.action("Customer applies gift card GIFT-WE-5000 to the cart", () -> {
                let gcRes = TestSession.hxPostFormWithCsrf("/cart/gift-card", ("gift_card_code", "GIFT-WE-5000") :: Nil, app, cust);
                TestAssert.ok(gcRes);
                TestAssert.bodyContains("GIFT-WE-5000", gcRes)
            });

            Behavior.action("Customer completes checkout with gift card covering the full $0.00 balance due", () -> {
                TestAssert.ok(TestSession.get("/checkout", app, cust));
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
                TestAssert.bodyContains("Gift Card", rec);
                TestAssert.bodyContains("$0.00", rec)
            })
        })

    /// Buy 2 Get 1 Free accessories auto-applies in cart and persists on order receipt.
    @Test
    pub def testBuyingThreeAccessoriesAutoAppliesBuyTwoGetOneFree(): Unit \ {IO, Assert} =
        E2EHarness.behavior("07 Pricing & Promotions", "Shopper", "07.03 Auto-apply Buy 2 Get 1 Free cart rule and persist discount to order (builds on 05.01)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            Behavior.action("Shopper adds 3 OLED Power Meters and gets 1 free automatically (-$64.00)", () -> {
                TestAssert.ok(TestSession.get("/products/oled-usbc-power-meter", app, shopper));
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
            })
        })

    /// Admin creates and toggles a custom category cart price rule.
    @Test
    pub def testAdminCreatesAndTogglesCategoryCartPriceRule(): Unit \ {IO, Assert} =
        E2EHarness.behavior("07 Pricing & Promotions", "Admin", "07.04 Create and toggle a custom category cart price rule in admin (extends 07.03)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            Behavior.action("Admin signs in and opens the pricing rules page", () -> {
                TestAssert.status(303, E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin));
                TestAssert.ok(TestSession.get("/admin/pricing", app, admin))
            });

            Behavior.action("Admin creates a Displays 15% Auto Promo cart price rule", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pricing/cart-rules",
                    ("name", "Displays 15% Auto Promo") :: ("rule_kind", "category_pct") ::
                    ("target_category", "displays") :: ("target_sku", "") ::
                    ("buy_qty", "1") :: ("get_qty", "1") :: ("discount_pct", "15") :: ("discount_cents", "0") :: Nil,
                    app, admin));
                let pricingAfter = TestSession.get("/admin/pricing", app, admin);
                TestAssert.ok(pricingAfter);
                TestAssert.bodyContains("Displays 15% Auto Promo", pricingAfter)
            });

            Behavior.action("Admin toggles the custom category cart price rule", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/pricing/cart-rules/2/toggle", Nil, app, admin));
                TestAssert.ok(TestSession.get("/admin/pricing", app, admin))
            })
        })

    /// Admin creates a custom promo code that shoppers immediately apply in cart.
    @Test
    pub def testAdminCreatesPromoCodeThatShopperAppliesInCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("07 Pricing & Promotions", "Admin", "07.05 Create a custom promo code that shoppers apply in the cart (builds on 05.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            Behavior.action("Admin creates the LAUNCH25 25% off promo code", () -> {
                TestAssert.status(303, E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin));
                TestAssert.ok(TestSession.get("/admin/discounts", app, admin));
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/discounts",
                    ("code", "LAUNCH25") :: ("kind", "percentage") :: ("percent_off", "25") ::
                    ("value_cents", "0") :: ("min_subtotal_cents", "1000") :: ("description", "25% launch offer") :: Nil,
                    app, admin));
                let discPg = TestSession.get("/admin/discounts", app, admin);
                TestAssert.ok(discPg);
                TestAssert.bodyContains("LAUNCH25", discPg)
            });

            Behavior.action("Shopper adds a Pulse USB-C DAC to cart", () -> {
                TestAssert.ok(TestSession.get("/", app, shopper));
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper))
            });

            Behavior.action("Shopper applies LAUNCH25 and receives a -$5.50 discount", () -> {
                let rPromo = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "LAUNCH25") :: Nil, app, shopper);
                TestAssert.ok(rPromo);
                TestAssert.bodyContains("-$5.50", rPromo)
            })
        })

    /// Admin issues a new gift card that shoppers immediately apply in cart.
    @Test
    pub def testAdminIssuesGiftCardThatShopperAppliesInCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("07 Pricing & Promotions", "Admin", "07.09 Issue a store gift card that shoppers apply to their cart (builds on 05.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            Behavior.action("Admin issues the GIFT-VIP-1000 $10.00 gift card", () -> {
                TestAssert.status(303, E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin));
                TestAssert.ok(TestSession.get("/admin/gift-cards", app, admin));
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/gift-cards",
                    ("code", "GIFT-VIP-1000") :: ("initial_cents", "1000") ::
                    ("recipient_email", "vip@example.com") :: ("note", "VIP reward") :: Nil,
                    app, admin));
                let gcAdmin = TestSession.get("/admin/gift-cards", app, admin);
                TestAssert.ok(gcAdmin);
                TestAssert.bodyContains("GIFT-VIP-1000", gcAdmin)
            });

            Behavior.action("Shopper adds a Pulse USB-C DAC to cart", () -> {
                TestAssert.ok(TestSession.get("/", app, shopper));
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper))
            });

            Behavior.action("Shopper applies GIFT-VIP-1000 and receives a -$10.00 credit", () -> {
                let rGc = TestSession.hxPostFormWithCsrf("/cart/gift-card", ("gift_card_code", "GIFT-VIP-1000") :: Nil, app, shopper);
                TestAssert.ok(rGc);
                TestAssert.bodyContains("-$10.00", rGc)
            })
        })

    /// Order discount (WELCOME10) combines cleanly with shipping discount (FREESHIP).
    @Test
    pub def testShopperCombinesOrderPromoWithFreeShipping(): Unit \ {IO, Assert} =
        E2EHarness.behavior("07 Pricing & Promotions", "Shopper", "07.07 Stack an order discount promo code with a free-shipping promo code (extends 07.05)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            Behavior.action("Shopper adds two Pulse USB-C DAC units ($44.00) to cart", () -> {
                TestAssert.ok(TestSession.get("/", app, shopper));
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "2") :: Nil, app, shopper))
            });

            Behavior.action("Applying WELCOME10 deducts 10% (-$4.40) from the order", () -> {
                let r1 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "WELCOME10") :: Nil, app, shopper);
                TestAssert.ok(r1);
                TestAssert.bodyContains("-$4.40", r1)
            });

            Behavior.action("Adding FREESHIP stacks free shipping with WELCOME10 for a $39.60 total", () -> {
                let r2 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "FREESHIP") :: Nil, app, shopper);
                TestAssert.ok(r2);
                TestAssert.bodyContains("combined with WELCOME10", r2);
                TestAssert.bodyContains("-$4.40", r2);
                TestAssert.bodyContains("FREE", r2);
                TestAssert.bodyContains("$39.60", r2)
            })
        })

    /// Public gift card balance lookup returns remaining balance and 404 for unknown codes.
    @Test
    pub def testShopperChecksGiftCardBalanceAndInvalidCodeReturns404(): Unit \ {IO, Assert} =
        E2EHarness.behavior("07 Pricing & Promotions", "Shopper", "07.11 Check live gift card balance and return 404 for unknown codes (extends 07.09)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            Behavior.action("Checking an active gift card code returns its $50.00 balance", () -> {
                let okBal = TestSession.get("/gift-cards/balance?code=GIFT-WE-5000", app, shopper);
                TestAssert.ok(okBal);
                TestAssert.bodyContains("\"balanceCents\":5000", okBal);
                TestAssert.bodyContains("$50.00", okBal)
            });

            Behavior.action("Checking an unknown gift card code returns 404 Not Found", () -> {
                let badBal = TestSession.get("/gift-cards/balance?code=GIFT-NOPE", app, shopper);
                TestAssert.status(404, badBal)
            })
        })
}
