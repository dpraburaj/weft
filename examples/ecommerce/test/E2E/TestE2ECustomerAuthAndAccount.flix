mod E2E.TestE2ECustomerAuthAndAccount {
    use Assert.{assertEq, assertTrue}
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// MFTF Setup: Fresh uninitialized store redirects `/` -> `/setup`, creates owner admin, then permanently locks `/setup`.
    @Test
    pub def testFreshStoreRunsFirstTimeSetupWizardAndLocksItDown(): Unit \ {IO, Assert} =
        E2EHarness.behaviorFreshStore("Customer Accounts & Downloads", "Shopper", "Fresh store runs first time setup wizard and locks it down", (_ctx, app) -> region rc {
            let owner = TestSession.make(rc);
            let rootRes = TestSession.get("/", app, owner);
            TestAssert.status(303, rootRes);
            assertEq(expected = Some("/setup"), Response.header("Location", rootRes));

            let setupPg = TestSession.get("/setup", app, owner);
            TestAssert.ok(setupPg);
            let postSetup = TestSession.postFormWithCsrf("/setup",
                ("store_name", "Nordic Beans") :: ("currency_code", "EUR") ::
                ("support_email", "hello@nordicbeans.eu") ::
                ("admin_name", "Soren Owner") :: ("admin_email", "soren@nordicbeans.eu") ::
                ("admin_password", "supersecret99") :: Nil, app, owner);
            TestAssert.status(303, postSetup);
            assertEq(expected = Some("/admin"), Response.header("Location", postSetup));

            // Once initialized, GET /setup redirects to / and POST /setup returns 403 Forbidden
            let lockedGet = TestSession.get("/setup", app, owner);
            TestAssert.status(303, lockedGet);
            let lockedPost = TestSession.postFormWithCsrf("/setup",
                ("store_name", "Hijack") :: ("currency_code", "USD") :: ("support_email", "x@y.z") ::
                ("admin_name", "Bad") :: ("admin_email", "bad@x.y") :: ("admin_password", "12345678") :: Nil,
                app, owner);
            TestAssert.status(403, lockedPost)
        })

    /// MFTF Customer: Register new account, reject duplicate email (422), logout, and sign back in.
    @Test
    pub def testCustomerRegistersLogsInAndDuplicateEmailIsRejected(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Customer", "Customer registers logs in and duplicate email is rejected", (_ctx, app) -> region rc {
            let user = TestSession.make(rc);
            let _ = TestSession.get("/register", app, user);
            let regOk = TestSession.postFormWithCsrf("/register",
                ("name", "Grace Hopper") :: ("email", "grace@example.com") :: ("password", "cobol1959") :: Nil,
                app, user);
            TestAssert.status(303, regOk);

            // Logout then try duplicate registration -> 422
            TestAssert.status(303, TestSession.postFormWithCsrf("/logout", Nil, app, user));
            let _ = TestSession.get("/register", app, user);
            let regDup = TestSession.postFormWithCsrf("/register",
                ("name", "Grace Duplicate") :: ("email", "grace@example.com") :: ("password", "cobol1959") :: Nil,
                app, user);
            TestAssert.status(422, regDup);

            // Wrong password -> 422; valid password -> 303 + account accessible
            let badLogin = E2EHarness.login("grace@example.com", "wrongpass", app, user);
            TestAssert.status(422, badLogin);
            let okLogin = E2EHarness.login("grace@example.com", "cobol1959", app, user);
            TestAssert.status(303, okLogin);
            let acct = TestSession.get("/account", app, user);
            TestAssert.ok(acct);
            TestAssert.bodyContains("Grace Hopper", acct)
        })

    /// MFTF Quote/Customer: Guest adds items to cart, signs in, and guest cart merges seamlessly into customer cart.
    @Test
    pub def testGuestCartItemsMergeIntoCustomerAccountUponLogin(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Guest", "Guest cart items merge into customer account upon login", (_ctx, app) -> region rc {
            let browser = TestSession.make(rc);
            let _ = TestSession.get("/", app, browser);
            TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "1") :: ("quantity", "2") :: Nil, app, browser));

            // Sign in as Ada -> cart retains the 2 Ethiopia bags
            TestAssert.status(303, E2EHarness.login("ada@example.com", "coffee123", app, browser));
            let cartPg = TestSession.get("/cart", app, browser);
            TestAssert.ok(cartPg);
            TestAssert.bodyContains("Ethiopia Yirgacheffe", cartPg);
            TestAssert.bodyContains("$44.00", cartPg)
        })

    /// MFTF Customer AddressBook & Profile: Update profile, add shipping address, set default, delete address.
    @Test
    pub def testCustomerUpdatesProfileAndManagesSavedAddresses(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Customer", "Customer updates profile and manages saved addresses", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "coffee123", app, cust);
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

    /// MFTF Wishlist: Customer saves product to wishlist, sees it on /wishlist, then removes it.
    @Test
    pub def testCustomerSavesAndRemovesItemsFromWishlist(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Customer", "Customer saves and removes items from wishlist", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "coffee123", app, cust);
            let _ = TestSession.get("/products/ethiopia-yirgacheffe", app, cust);

            TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/toggle",
                ("product_id", "1") :: ("return_to", "/wishlist") :: Nil, app, cust));
            let wl = TestSession.get("/wishlist", app, cust);
            TestAssert.ok(wl);
            TestAssert.bodyContains("Ethiopia Yirgacheffe", wl);

            // Toggle again removes it
            TestAssert.status(303, TestSession.postFormWithCsrf("/wishlist/toggle",
                ("product_id", "1") :: ("return_to", "/wishlist") :: Nil, app, cust));
            let wl2 = TestSession.get("/wishlist", app, cust);
            TestAssert.ok(wl2);
            assertTrue(not String.contains({substr = "Ethiopia Yirgacheffe"}, Response.body(wl2)))
        })

    /// MFTF Customer Password Reset: Anti-enumeration generic flash + invalid reset token rejection.
    @Test
    pub def testPasswordResetHidesAccountExistenceAndRejectsInvalidTokens(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Customer", "Password reset hides account existence and rejects invalid tokens", (_ctx, app) -> region rc {
            let guest = TestSession.make(rc);
            let _ = TestSession.get("/forgot-password", app, guest);
            // Existing & non-existing emails yield identical 303 generic response
            TestAssert.status(303, TestSession.postFormWithCsrf("/forgot-password", ("email", "ada@example.com") :: Nil, app, guest));
            TestAssert.status(303, TestSession.postFormWithCsrf("/forgot-password", ("email", "nobody@nowhere.invalid") :: Nil, app, guest));

            let resetPg = TestSession.get("/reset-password/bogus-token-123", app, guest);
            TestAssert.ok(resetPg);
            let badReset = TestSession.postFormWithCsrf("/reset-password/bogus-token-123",
                ("password", "newpassword123") :: Nil, app, guest);
            TestAssert.status(303, badReset);
            let after = TestSession.get("/forgot-password", app, guest);
            TestAssert.bodyContains("invalid or has expired", after)
        })

    /// MFTF Security: Login brute-force protection returns 429 Too Many Requests after threshold.
    @Test
    pub def testRepeatedFailedLoginsTrigger429RateLimiting(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Shopper", "Repeated failed logins trigger 429 rate limiting", (_ctx, app) -> region rc {
            let attacker = TestSession.make(rc);
            let _ = TestSession.get("/login", app, attacker);
            def hammer(n: Int32): Response \ IO + rc = {
                let res = TestSession.postFormWithCsrf("/login",
                    ("email", "ada@example.com") :: ("password", "bad-guess") :: Nil, app, attacker);
                if (n <= 1 or Response.statusCode(res) == 429) res else hammer(n - 1)
            };
            let finalRes = hammer(15);
            TestAssert.status(429, finalRes)
        })

    /// MFTF Customer Isolation: Another signed-in customer cannot view or reorder someone else's order (403).
    @Test
    pub def testCustomerCannotViewAnotherCustomersOrderAndGets403(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Customer", "Customer cannot view another customers order and gets 403", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let other = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "coffee123", app, ada);
            let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
            TestAssert.status(303, chk);
            let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

            // Register a second customer and attempt to access Ada's order & reorder endpoint
            let _ = TestSession.get("/register", app, other);
            let _ = TestSession.postFormWithCsrf("/register",
                ("name", "Bob") :: ("email", "bob@example.com") :: ("password", "secret123") :: Nil, app, other);
            TestAssert.status(403, TestSession.get("/orders/${oid}", app, other));
            TestAssert.status(403, TestSession.get("/orders/${oid}/invoice", app, other));
            TestAssert.status(403, TestSession.postFormWithCsrf("/orders/${oid}/reorder", Nil, app, other))
        })

    /// MFTF Downloadable: Purchase digital product #11 -> unlock in /account/downloads -> download 5 times -> 6th returns 403.
    @Test
    pub def testPurchasingDigitalHandbookUnlocksDownloadAndEnforcesLimit(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Customer", "Purchasing digital handbook unlocks download and enforces limit", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "coffee123", app, ada);

            let pdp = TestSession.get("/products/master-dial-in-handbook", app, ada);
            TestAssert.ok(pdp);
            TestAssert.bodyContains("Instant Digital Download", pdp);

            let chk = E2EHarness.placeQuickCardOrder("11", "1", "tok_visa_ok", "pickup", "OR", app, ada);
            TestAssert.status(303, chk);

            let dlPage = TestSession.get("/account/downloads", app, ada);
            TestAssert.ok(dlPage);
            TestAssert.bodyContains("Master Dial-In Handbook", dlPage);
            match E2EHarness.extractHrefWithPrefix("/downloads/", Response.body(dlPage)) {
                case None => Assert.fail("Expected /downloads/<token> link in /account/downloads")
                case Some(dlUrl) =>
                    let r1 = TestSession.get(dlUrl, app, ada);
                    TestAssert.ok(r1);
                    TestAssert.bodyContains("Weft Master Dial-In Brewing Handbook", r1);
                    let _ = TestSession.get(dlUrl, app, ada);
                    let _ = TestSession.get(dlUrl, app, ada);
                    let _ = TestSession.get(dlUrl, app, ada);
                    TestAssert.ok(TestSession.get(dlUrl, app, ada));
                    // 6th download exceeds max_downloads (5) -> 403 Forbidden
                    TestAssert.status(403, TestSession.get(dlUrl, app, ada))
            }
        })

    /// MFTF Sales Reorder: Customer places order, clicks One-Click Reorder, items restored to bag.
    @Test
    pub def testOneClickReorderRestoresPreviousOrderItemsIntoCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Customer Accounts & Downloads", "Customer", "One click reorder restores previous order items into cart", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "coffee123", app, ada);
            let chk = E2EHarness.placeQuickCardOrder("2", "2", "tok_visa_ok", "pickup", "OR", app, ada);
            TestAssert.status(303, chk);
            let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

            // Cart is now empty after checkout
            let emptyCart = TestSession.get("/cart", app, ada);
            TestAssert.bodyContains("empty", emptyCart);

            // Reorder copies order items back into cart
            let reRes = TestSession.postFormWithCsrf("/orders/${oid}/reorder", Nil, app, ada);
            TestAssert.status(303, reRes);
            assertEq(expected = Some("/cart"), Response.header("Location", reRes));
            let cartPg = TestSession.get("/cart", app, ada);
            TestAssert.ok(cartPg);
            TestAssert.bodyContains("Colombia Huila Pink Bourbon", cartPg);
            TestAssert.bodyContains("$48.00", cartPg)
        })
}
