mod Unit.TestAuthSetupAndWishlist {
    use Assert.assertTrue
    use Support.PureHarness
    use weft::Weft.App
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    @Test
    pub def testPureFirstRunSetupWizardAndLockdown(): Unit \ Assert = {
        let _ = PureHarness.runPureFreshStore(app -> {
            region rc {
                let s = TestSession.make(rc);
                // Fresh store without admin redirects `/` -> `/setup`
                let rHome = TestSession.get("/", app, s);
                TestAssert.status(303, rHome);
                TestAssert.redirectsTo("/setup", rHome);

                let rSetup = TestSession.get("/setup", app, s);
                TestAssert.ok(rSetup);
                TestAssert.bodyContains("Launch Your Online Store", rSetup);

                // Invalid password (<8 chars) returns 422
                let rBad = TestSession.postFormWithCsrf("/setup",
                    ("store_name", "Nordic Goods") :: ("currency_code", "EUR") ::
                    ("support_email", "hello@nordic.shop") :: ("admin_name", "Freja") ::
                    ("admin_email", "freja@nordic.shop") :: ("admin_password", "short") :: Nil, app, s);
                TestAssert.status(422, rBad);

                // Valid setup creates EUR store + owner admin + logs in -> /admin
                let rOk = TestSession.postFormWithCsrf("/setup",
                    ("store_name", "Nordic Goods") :: ("currency_code", "EUR") ::
                    ("support_email", "hello@nordic.shop") :: ("admin_name", "Freja") ::
                    ("admin_email", "freja@nordic.shop") :: ("admin_password", "supersecret99") :: Nil, app, s);
                TestAssert.status(303, rOk);
                TestAssert.redirectsTo("/admin", rOk);

                let dash = TestSession.follow(rOk, app, s);
                TestAssert.ok(dash);
                TestAssert.bodyContains("Nordic Goods", dash);
                TestAssert.bodyContains("EUR", dash);

                // Subsequent /setup GET redirects away and POST is 403 Forbidden!
                let rLockedGet = TestSession.get("/setup", app, s);
                TestAssert.status(303, rLockedGet);
                let rLockedPost = TestSession.postFormWithCsrf("/setup", ("store_name", "Hijack") :: Nil, app, s);
                TestAssert.status(403, rLockedPost)
            }
        });
        ()
    }

    @Test
    pub def testPureAccountAddressesWishlistAndPasswordReset(): Unit \ Assert = {
        let _ = PureHarness.runPureShop(app -> {
            region rc {
                let s = TestSession.make(rc);
                let _ = PureHarness.loginPure("ada@example.com", "tech123", app, s);

                // Account & Address Book
                let rAcc = TestSession.get("/account", app, s);
                TestAssert.ok(rAcc);
                let rAdd = TestSession.postFormWithCsrf("/account/addresses",
                    ("label", "Office") :: ("shipping_name", "Ada Lovelace") ::
                    ("address", "100 Main St") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") :: Nil, app, s);
                TestAssert.status(303, rAdd);
                let accAfter = TestSession.follow(rAdd, app, s);
                TestAssert.bodyContains("Office", accAfter);

                // Wishlist toggle add & remove
                let rWish = TestSession.postFormWithCsrf("/wishlist/toggle",
                    ("product_id", "1") :: ("return_to", "/wishlist") :: Nil, app, s);
                TestAssert.status(303, rWish);
                let wishPage = TestSession.follow(rWish, app, s);
                TestAssert.ok(wishPage);
                TestAssert.bodyContains("Pulse USB-C DAC &amp; Headphone Amp", wishPage);

                // Forgot password page never leaks whether account exists
                let rFp = TestSession.get("/forgot-password", app, s);
                TestAssert.ok(rFp);
                let rFpPost = TestSession.postFormWithCsrf("/forgot-password", ("email", "nobody@example.com") :: Nil, app, s);
                TestAssert.status(303, rFpPost);
                let fpAfter = TestSession.follow(rFpPost, app, s);
                TestAssert.bodyContains("If an account exists", fpAfter)
            }
        });
        ()
    }

    def attemptRateLimit(
        n: Int32,
        app: App[ShopApp.ShopEffects],
        s: TestSession[r]
    ): Bool \ ShopApp.ShopEffects + r =
        if (n >= 12) false
        else {
            let r = TestSession.postFormWithCsrf("/login",
                ("email", "ada@example.com") :: ("password", "wrong") :: Nil, app, s);
            if (Response.statusCode(r) == 429) true else attemptRateLimit(n + 1, app, s)
        }

    @Test
    pub def testPureLoginRateLimitEnforces429(): Unit \ Assert = {
        let _ = PureHarness.runPureShop(app -> {
            region rc {
                let s = TestSession.make(rc);
                let _ = TestSession.get("/login", app, s);
                assertTrue(attemptRateLimit(0, app, s))
            }
        });
        ()
    }

}
