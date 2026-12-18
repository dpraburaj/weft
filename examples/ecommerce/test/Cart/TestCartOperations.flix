mod Tests.Cart.CartOperations {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// HTMX add item, update qty, save order note, and remove item cleanly.
    @Test
    pub def testShopperAddsUpdatesQuantityAddsNoteAndRemovesCartItemViaHtmx(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Shopper", "Shopper adds updates quantity adds note and removes cart item via HTMX", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            Behavior.action("Shopper adds two units of a product to cart via HTMX", () -> {
                TestAssert.ok(TestSession.get("/", app, shopper));
                let addRes = TestSession.hxPostFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("variant_id", "1") :: ("quantity", "2") :: Nil, app, shopper);
                TestAssert.ok(addRes);
                TestAssert.bodyContains("2", addRes)
            });

            Behavior.action("Shopper updates quantity to three and sees $66.00 subtotal", () -> {
                let qtyRes = TestSession.hxPostFormWithCsrf("/cart/items/1/qty", ("quantity", "3") :: Nil, app, shopper);
                TestAssert.ok(qtyRes);
                TestAssert.bodyContains("$66.00", qtyRes)
            });

            Behavior.action("Shopper saves an order note on the cart", () -> {
                let noteRes = TestSession.hxPostFormWithCsrf("/cart/note", ("note", "Include USB-C adapter") :: Nil, app, shopper);
                TestAssert.ok(noteRes);
                TestAssert.bodyContains("Include USB-C adapter", noteRes)
            });

            Behavior.action("Shopper removes the item and the cart becomes empty", () -> {
                let delRes = TestSession.hxPostFormWithCsrf("/cart/items/1/remove", Nil, app, shopper);
                TestAssert.ok(delRes);
                TestAssert.bodyContains("empty", delRes)
            })
        })

    /// Forged cart mutation without CSRF token is rejected with 403 Forbidden.
    @Test
    pub def testForgedCartPostWithoutCsrfTokenIsRejectedWith403(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Shopper", "Forged cart post without CSRF token is rejected with 403", (_ctx, app) -> region rc {
            let attacker = TestSession.make(rc);
            Behavior.action("Forged POST /cart/items without a CSRF token is rejected with 403 Forbidden", () -> {
                let forged = Request.make(Method.Post, "/cart/items")
                    |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                    |> Request.withBody("product_id=1&quantity=1");
                TestAssert.status(403, TestSession.send(forged, app, attacker))
            })
        })

    /// Adding more than available variant stock returns 409 Conflict.
    @Test
    pub def testAddingMoreThanAvailableStockReturns409Conflict(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Shopper", "Adding more than available stock returns 409 conflict", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            Behavior.action("Shopper visits the storefront to establish a cart session", () -> {
                TestAssert.ok(TestSession.get("/", app, shopper))
            });

            Behavior.action("Requesting 99 units beyond available variant stock is rejected with 409 Conflict", () -> {
                let res = TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("variant_id", "1") :: ("quantity", "99") :: Nil, app, shopper);
                TestAssert.status(409, res)
            })
        })

    /// Guest adds items to cart, signs in, and guest cart merges seamlessly into customer cart.
    @Test
    pub def testGuestCartItemsMergeIntoCustomerAccountUponLogin(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Cart, Pricing & Promotions", "Guest", "Guest cart items merge into customer account upon login", (_ctx, app) -> region rc {
            let browser = TestSession.make(rc);
            Behavior.action("Guest adds two Pulse USB-C DAC units to cart", () -> {
                TestAssert.ok(TestSession.get("/", app, browser));
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "2") :: Nil, app, browser))
            });

            Behavior.action("Guest signs in to an existing customer account", () -> {
                TestAssert.status(303, E2EHarness.login("ada@example.com", "tech123", app, browser))
            });

            Behavior.action("Guest cart items appear merged in the customer cart with $44.00 subtotal", () -> {
                let cartPg = TestSession.get("/cart", app, browser);
                TestAssert.ok(cartPg);
                TestAssert.bodyContains("Pulse USB-C DAC", cartPg);
                TestAssert.bodyContains("$44.00", cartPg)
            })
        })
}
