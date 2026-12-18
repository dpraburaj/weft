mod Tests.Auth.AccountAddressesAndWishlist {
    use Assert.assertTrue
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.Behavior
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Customer updates profile and adds saved shipping address.
    @Test
    pub def testCustomerUpdatesProfileAndManagesSavedAddresses(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Customer", "Customer updates profile and manages saved addresses", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
            let _ = TestSession.get("/account", app, cust);

            TestAssert.status(303, TestSession.postFormWithCsrf("/account/profile",
                ("name", "Ada Byron") :: ("phone", "+1-503-555-0199") :: ("marketing_opt_in", "1") :: Nil,
                app, cust));
            TestAssert.status(303, TestSession.postFormWithCsrf("/account/addresses",
                ("label", "Studio") :: ("shipping_name", "Ada Byron") :: ("address", "44 NW Couch St") ::
                ("city", "Portland") :: ("region", "OR") :: ("postal_code", "97209") ::
                ("country", "United States") :: ("is_default", "1") :: Nil, app, cust));

            let acct = TestSession.get("/account", app, cust);
            TestAssert.ok(acct);
            TestAssert.bodyContains("Ada Byron", acct);
            TestAssert.bodyContains("44 NW Couch St", acct)
        })

    /// Authenticated change password in /account + login verification with new password.
    @Test
    pub def testCustomerChangesPasswordFromAccountPageAndLogsInWithNewPassword(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Customer", "Customer changes password from account page and logs in with new password", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
            let _ = TestSession.get("/account", app, cust);

            TestAssert.status(303, TestSession.postFormWithCsrf("/account/password",
                ("current_password", "wrongpass") :: ("new_password", "NewStrongPass99") :: ("confirm_password", "NewStrongPass99") :: Nil,
                app, cust));
            let accErr = TestSession.get("/account", app, cust);
            TestAssert.bodyContains("Current password is incorrect", accErr);

            TestAssert.status(303, TestSession.postFormWithCsrf("/account/password",
                ("current_password", "tech123") :: ("new_password", "NewStrongPass99") :: ("confirm_password", "NewStrongPass99") :: Nil,
                app, cust));
            let accOk = TestSession.get("/account", app, cust);
            TestAssert.bodyContains("Your password has been updated", accOk);

            TestAssert.status(303, TestSession.postFormWithCsrf("/logout", Nil, app, cust));
            let badLogin = E2EHarness.login("ada@example.com", "tech123", app, cust);
            TestAssert.status(422, badLogin);
            let goodLogin = E2EHarness.login("ada@example.com", "NewStrongPass99", app, cust);
            TestAssert.status(303, goodLogin)
        })

    /// Customer saves product to wishlist, sees it on /wishlist, then removes it.
    @Test
    pub def testCustomerSavesAndRemovesItemsFromWishlist(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Customer", "Customer saves and removes items from wishlist", (_ctx, app) -> region rc {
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
        E2EHarness.behavior("Customer Accounts & Downloads", "Customer", "Customer moves single and all wishlist items directly into cart", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
            let _ = TestSession.get("/wishlist", app, cust);

            TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/toggle",
                ("product_id", "1") :: ("return_to", "/wishlist") :: Nil, app, cust));
            TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/toggle",
                ("product_id", "2") :: ("return_to", "/wishlist") :: Nil, app, cust));

            TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/1/move-to-cart", Nil, app, cust));
            let cart1 = TestSession.get("/cart", app, cust);
            TestAssert.ok(cart1);
            TestAssert.bodyContains("Pulse USB-C DAC", cart1);

            TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/add-all-to-cart", Nil, app, cust));
            let cart2 = TestSession.get("/cart", app, cust);
            TestAssert.ok(cart2);
            TestAssert.bodyContains("Nova Studio In-Ear Monitors", cart2);

            let emptyWl = TestSession.get("/wishlist", app, cust);
            TestAssert.bodyContains("Your wishlist is empty", emptyWl)
        })

    /// Another signed-in customer cannot view or reorder someone else's order (403).
    @Test
    pub def testCustomerCannotViewAnotherCustomersOrderAndGets403(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Customer", "Customer cannot view another customers order and gets 403", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let other = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
            let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
            TestAssert.status(303, chk);
            let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

            let _ = TestSession.get("/register", app, other);
            let _ = TestSession.postFormWithCsrf("/register",
                ("name", "Bob") :: ("email", "bob@example.com") :: ("password", "secret123") :: Nil, app, other);
            TestAssert.status(403, TestSession.get("/orders/${oid}", app, other));
            TestAssert.status(403, TestSession.get("/orders/${oid}/invoice", app, other));
            TestAssert.status(403, TestSession.postFormWithCsrf("/orders/${oid}/reorder", Nil, app, other))
        })
}
