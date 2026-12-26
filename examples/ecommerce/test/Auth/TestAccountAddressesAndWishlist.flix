mod Tests.Auth.AccountAddressesAndWishlist {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Customer updates profile and adds saved shipping address.
    @Test
    pub def testCustomerUpdatesProfileAndManagesSavedAddresses(): Unit \ {IO, Assert} =
        E2EHarness.behavior("06 Customer Accounts", "Customer", "06.03 Update customer profile details and manage saved shipping addresses (builds on 06.01)", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            Behavior.action("Customer signs in and opens account settings", () -> {
                TestAssert.status(303, E2EHarness.login("ada@example.com", "tech123", app, cust));
                TestAssert.ok(TestSession.get("/account", app, cust))
            });
            Behavior.action("Customer updates profile name, phone, and marketing preference", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/account/profile",
                    ("name", "Ada Byron") :: ("phone", "+1-503-555-0199") :: ("marketing_opt_in", "1") :: Nil,
                    app, cust));
                let acct = TestSession.get("/account", app, cust);
                TestAssert.ok(acct);
                TestAssert.bodyContains("Ada Byron", acct)
            });
            Behavior.action("Customer adds a default shipping address and sees it saved on /account", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/account/addresses",
                    ("label", "Studio") :: ("shipping_name", "Ada Byron") :: ("address", "44 NW Couch St") ::
                    ("city", "Portland") :: ("region", "OR") :: ("postal_code", "97209") ::
                    ("country", "United States") :: ("is_default", "1") :: Nil, app, cust));
                let acct = TestSession.get("/account", app, cust);
                TestAssert.ok(acct);
                TestAssert.bodyContains("Ada Byron", acct);
                TestAssert.bodyContains("44 NW Couch St", acct)
            })
        })

    /// Authenticated change password in /account + login verification with new password.
    @Test
    pub def testCustomerChangesPasswordFromAccountPageAndLogsInWithNewPassword(): Unit \ {IO, Assert} =
        E2EHarness.behavior("06 Customer Accounts", "Customer", "06.06 Change account password with current-password validation and re-authenticate (builds on 06.01)", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            Behavior.action("Customer signs in and opens account settings", () -> {
                TestAssert.status(303, E2EHarness.login("ada@example.com", "tech123", app, cust));
                TestAssert.ok(TestSession.get("/account", app, cust))
            });
            Behavior.action("Submitting an incorrect current password shows a validation error", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/account/password",
                    ("current_password", "wrongpass") :: ("new_password", "NewStrongPass99") :: ("confirm_password", "NewStrongPass99") :: Nil,
                    app, cust));
                let accErr = TestSession.get("/account", app, cust);
                TestAssert.ok(accErr);
                TestAssert.bodyContains("Current password is incorrect", accErr)
            });
            Behavior.action("Customer updates password with valid credentials, logs out, and opens login", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/account/password",
                    ("current_password", "tech123") :: ("new_password", "NewStrongPass99") :: ("confirm_password", "NewStrongPass99") :: Nil,
                    app, cust));
                let accOk = TestSession.get("/account", app, cust);
                TestAssert.ok(accOk);
                TestAssert.bodyContains("Your password has been updated", accOk);
                TestAssert.status(303, TestSession.postFormWithCsrf("/logout", Nil, app, cust));
                TestAssert.ok(TestSession.get("/login", app, cust))
            });
            Behavior.action("Signing in with the old password is rejected with 422", () -> {
                let badLogin = TestSession.postFormWithCsrf("/login",
                    ("email", "ada@example.com") :: ("password", "tech123") :: Nil, app, cust);
                TestAssert.status(422, badLogin)
            });
            Behavior.action("Customer signs back in with the new password", () -> {
                let goodLogin = E2EHarness.login("ada@example.com", "NewStrongPass99", app, cust);
                TestAssert.status(303, goodLogin)
            })
        })

    /// Customer saves product to wishlist, sees it on /wishlist, then removes it.
    @Test
    pub def testCustomerSavesAndRemovesItemsFromWishlist(): Unit \ {IO, Assert} =
        E2EHarness.behavior("06 Customer Accounts", "Customer", "06.04 Save and remove products in the personal customer wishlist (builds on 02.03, 06.01)", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            Behavior.action("Customer signs in and opens Pulse USB-C DAC product page", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
                TestAssert.ok(TestSession.get("/products/pulse-usbc-dac-amp", app, cust))
            });
            Behavior.action("Customer saves Pulse USB-C DAC to wishlist", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/toggle",
                    ("product_id", "1") :: ("return_to", "/wishlist") :: Nil, app, cust));
                let wl = TestSession.get("/wishlist", app, cust);
                TestAssert.ok(wl);
                TestAssert.bodyContains("Pulse USB-C DAC", wl)
            });
            Behavior.action("Customer removes Pulse USB-C DAC from wishlist", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/toggle",
                    ("product_id", "1") :: ("return_to", "/wishlist") :: Nil, app, cust));
                let wl2 = TestSession.get("/wishlist", app, cust);
                TestAssert.ok(wl2);
                TestAssert.bodyNotContains("Pulse USB-C DAC", wl2)
            })
        })

    /// Wishlist Move-to-Cart and Add-All-to-Cart actions.
    @Test
    pub def testCustomerMovesSingleAndAllWishlistItemsDirectlyIntoCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("06 Customer Accounts", "Customer", "06.05 Move single or all saved wishlist items directly into the shopping cart (builds on 05.01, 06.04)", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            Behavior.action("Customer signs in and saves two products to wishlist", () -> {
                TestAssert.status(303, E2EHarness.login("ada@example.com", "tech123", app, cust));
                TestAssert.ok(TestSession.get("/wishlist", app, cust));
                TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/toggle",
                    ("product_id", "1") :: ("return_to", "/wishlist") :: Nil, app, cust));
                TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/toggle",
                    ("product_id", "2") :: ("return_to", "/wishlist") :: Nil, app, cust))
            });
            Behavior.action("Customer moves a single wishlist item directly into cart", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/1/move-to-cart", Nil, app, cust));
                let cart1 = TestSession.get("/cart", app, cust);
                TestAssert.ok(cart1);
                TestAssert.bodyContains("Pulse USB-C DAC", cart1)
            });
            Behavior.action("Customer adds remaining wishlist items to cart and empties wishlist", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/add-all-to-cart", Nil, app, cust));
                let cart2 = TestSession.get("/cart", app, cust);
                TestAssert.ok(cart2);
                TestAssert.bodyContains("Nova Studio In-Ear Monitors", cart2);
                let emptyWl = TestSession.get("/wishlist", app, cust);
                TestAssert.ok(emptyWl);
                TestAssert.bodyContains("Your wishlist is empty", emptyWl)
            })
        })

    /// Another signed-in customer cannot view or reorder someone else's order (403).
    @Test
    pub def testCustomerCannotViewAnotherCustomersOrderAndGets403(): Unit \ {IO, Assert} =
        E2EHarness.behavior("10 Fulfillment & Returns", "Customer", "10.15 Block customers from viewing another customer's order, invoice, or reorder with 403 (protects 06.01, 09.01)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let other = TestSession.make(rc);
            let oid = Behavior.action("Ada signs in and places an order", () -> {
                TestAssert.status(303, E2EHarness.login("ada@example.com", "tech123", app, ada));
                let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
                TestAssert.status(303, chk);
                E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64)
            });
            Behavior.action("Another customer registers a separate account", () -> {
                TestAssert.ok(TestSession.get("/register", app, other));
                TestAssert.status(303, TestSession.postFormWithCsrf("/register",
                    ("name", "Bob") :: ("email", "bob@example.com") :: ("password", "secret123") :: Nil, app, other))
            });
            Behavior.action("Other customer receives 403 Forbidden for Ada's order, invoice, and reorder", () -> {
                TestAssert.status(403, TestSession.get("/orders/${oid}", app, other));
                TestAssert.status(403, TestSession.get("/orders/${oid}/invoice", app, other));
                TestAssert.status(403, TestSession.postFormWithCsrf("/orders/${oid}/reorder", Nil, app, other))
            })
        })
}
