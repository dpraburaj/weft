mod Features.TestAuth {
    use Assert.assertNeq
    use Assert.assertTrue
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    @Test
    pub def testRegistrationValidationAndGuestCartMerge(): Unit \ {IO, Assert} =
        TestHarness.withTestEnv((_, app) -> region rc {
            let browser = TestSession.make(rc);
            let _ = TestSession.get("/", app, browser);

            // Guest adds 2 units of product #1 before registering
            let addRes = TestSession.hxPostWithCsrf(
                "/cart/items",
                ("product_id", "1") :: ("quantity", "2") :: Nil,
                app,
                browser
            );
            TestAssert.ok(addRes);

            // 1. Invalid registration returns 422 with inline field errors
            let _ = TestSession.get("/register", app, browser);
            let badReg = TestSession.postFormWithCsrf(
                "/register",
                ("name", "A") :: ("email", "not-an-email") :: ("password", "123") :: Nil,
                app,
                browser
            );
            TestAssert.unprocessable(badReg);
            TestAssert.bodyContains("field-error", badReg);

            // 2. Duplicate seeded email rejected with 422
            let dupReg = TestSession.postFormWithCsrf(
                "/register",
                ("name", "Ada Clone") :: ("email", "ada@example.com") :: ("password", "secret123") :: Nil,
                app,
                browser
            );
            TestAssert.unprocessable(dupReg);
            TestAssert.bodyContains("already exists", dupReg);

            // 3. Valid registration succeeds (303 -> /), logs user in, and merges guest cart
            let okReg = TestSession.postFormWithCsrf(
                "/register",
                ("name", "Grace Hopper") :: ("email", "grace@example.com") :: ("password", "compiler42") :: Nil,
                app,
                browser
            );
            TestAssert.redirectsTo("/", okReg);

            let cartRes = TestSession.get("/cart", app, browser);
            TestAssert.ok(cartRes);
            TestAssert.bodyContains("Hi, Grace Hopper", cartRes);
            TestAssert.bodyContains("Ethiopia Yirgacheffe Washed", cartRes);
            TestAssert.bodyContains("$44.00", cartRes)
        })

    @Test
    pub def testLoginSessionRotationGuestCartMergeAndLogout(): Unit \ {IO, Assert} =
        TestHarness.withTestEnv((_, app) -> region rc {
            let browser = TestSession.make(rc);
            let _ = TestSession.get("/", app, browser);

            // Guest adds product #1
            let _ = TestSession.hxPostWithCsrf(
                "/cart/items",
                ("product_id", "1") :: ("quantity", "1") :: Nil,
                app,
                browser
            );
            let preLoginCookie = TestSession.cookie("weft_shop_session", browser);
            assertTrue(Option.nonEmpty(preLoginCookie));

            // 1. Bad password returns 422
            let badLogin = TestHarness.loginAs("ada@example.com", "wrong-password", app, browser);
            TestAssert.unprocessable(badLogin);
            TestAssert.bodyContains("Invalid email or password", badLogin);

            // 2. Valid login rotates session cookie (anti-fixation) and merges guest cart
            let okLogin = TestHarness.loginAs("ada@example.com", "coffee123", app, browser);
            TestAssert.status(303, okLogin);
            let postLoginCookie = TestSession.cookie("weft_shop_session", browser);
            assertTrue(Option.nonEmpty(postLoginCookie));
            assertNeq(unexpected = preLoginCookie, postLoginCookie);

            let cartRes = TestSession.get("/cart", app, browser);
            TestAssert.bodyContains("Hi, Ada Lovelace", cartRes);
            TestAssert.bodyContains("Ethiopia Yirgacheffe Washed", cartRes);

            // 3. Logout destroys session and returns to guest state
            let logoutRes = TestSession.postFormWithCsrf("/logout", Nil, app, browser);
            TestAssert.status(303, logoutRes);

            let afterLogout = TestSession.get("/checkout", app, browser);
            TestAssert.redirectsTo("/login", afterLogout)
        })

    @Test
    pub def testLoginRateLimitedAfterTooManyAttempts(): Unit \ {IO, Assert} =
        TestHarness.withTestEnv((_, app) -> region rc {
            let browser = TestSession.make(rc)
                |> TestSession.withHeader("X-Forwarded-For", "203.0.113.42");
            let _ = TestSession.get("/login", app, browser);

            // 10 failed login attempts from the same IP hit the per-minute auth limit
            def attemptFailed(n: Int32): Unit \ {IO, Assert, rc} = {
                if (n <= 0) ()
                else {
                    let r = TestSession.postFormWithCsrf(
                        "/login",
                        ("email", "ada@example.com") :: ("password", "wrong") :: Nil,
                        app,
                        browser
                    );
                    TestAssert.unprocessable(r);
                    attemptFailed(n - 1)
                }
            };
            attemptFailed(10);

            // 11th attempt is throttled with 429 Too Many Requests + Retry-After
            let blockedRes = TestSession.postFormWithCsrf(
                "/login",
                ("email", "ada@example.com") :: ("password", "wrong") :: Nil,
                app,
                browser
            );
            TestAssert.tooManyRequests(blockedRes);
            let _ = TestAssert.headerPresent("Retry-After", blockedRes);
            ()
        })

}
