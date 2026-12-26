mod Tests.Auth.SetupAndAuthentication {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Fresh uninitialized store redirects `/` -> `/setup`, creates owner admin, then permanently locks `/setup`.
    @Test
    pub def testFreshStoreRunsFirstTimeSetupWizardAndLocksItDown(): Unit \ {IO, Assert} =
        E2EHarness.behaviorFreshStore("01 Store Launch & Setup", "Admin", "01.01 Initialize a blank store via the setup wizard and lock /setup", (_ctx, app) -> region rc {
            let owner = TestSession.make(rc);
            Behavior.action("Visiting an uninitialized store redirects to /setup", () -> {
                let rootRes = TestSession.get("/", app, owner);
                TestAssert.status(303, rootRes);
                TestAssert.redirectsTo("/setup", rootRes)
            });

            Behavior.action("Owner completes the first-time setup wizard and lands on /admin", () -> {
                let setupPg = TestSession.get("/setup", app, owner);
                TestAssert.ok(setupPg);
                let postSetup = TestSession.postFormWithCsrf("/setup",
                    ("store_name", "Nordic Tech") :: ("currency_code", "EUR") ::
                    ("support_email", "hello@nordictech.eu") ::
                    ("admin_name", "Soren Owner") :: ("admin_email", "soren@nordictech.eu") ::
                    ("admin_password", "supersecret99") :: Nil, app, owner);
                TestAssert.status(303, postSetup);
                TestAssert.redirectsTo("/admin", postSetup)
            });

            Behavior.action("Re-opening /setup redirects away once initialized", () -> {
                let lockedGet = TestSession.get("/setup", app, owner);
                TestAssert.status(303, lockedGet)
            });

            Behavior.action("Submitting /setup again is rejected with 403 Forbidden", () -> {
                let lockedPost = TestSession.postFormWithCsrf("/setup",
                    ("store_name", "Hijack") :: ("currency_code", "USD") :: ("support_email", "x@y.z") ::
                    ("admin_name", "Bad") :: ("admin_email", "bad@x.y") :: ("admin_password", "12345678") :: Nil,
                    app, owner);
                TestAssert.status(403, lockedPost)
            })
        })

    /// Register new account, log out, and sign back in cleanly.
    @Test
    pub def testCustomerRegistersLogsOutAndSignsBackIn(): Unit \ {IO, Assert} =
        E2EHarness.behavior("06 Customer Accounts", "Customer", "06.01 Register a customer account, sign out, and sign back in", (_ctx, app) -> region rc {
            let user = TestSession.make(rc);
            Behavior.action("Shopper registers a new customer account", () -> {
                TestAssert.ok(TestSession.get("/register", app, user));
                let regOk = TestSession.postFormWithCsrf("/register",
                    ("name", "Grace Hopper") :: ("email", "grace@example.com") :: ("password", "cobol1959") :: Nil,
                    app, user);
                TestAssert.status(303, regOk)
            });

            Behavior.action("Customer logs out of the active session", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/logout", Nil, app, user))
            });

            Behavior.action("Customer signs back in and views account profile", () -> {
                let okLogin = E2EHarness.login("grace@example.com", "cobol1959", app, user);
                TestAssert.status(303, okLogin);
                let acct = TestSession.get("/account", app, user);
                TestAssert.ok(acct);
                TestAssert.bodyContains("Grace Hopper", acct)
            })
        })

    /// Duplicate email registration and wrong password login attempts are rejected with 422.
    @Test
    pub def testDuplicateEmailRegistrationAndWrongPasswordAreRejected(): Unit \ {IO, Assert} =
        E2EHarness.behavior("06 Customer Accounts", "Customer", "06.08 Reject duplicate email registration and invalid login credentials with 422 (validates 06.01)", (_ctx, app) -> region rc {
            let user = TestSession.make(rc);
            Behavior.action("Customer registers an account, logs out, and opens the registration form", () -> {
                TestAssert.ok(TestSession.get("/register", app, user));
                TestAssert.status(303, TestSession.postFormWithCsrf("/register",
                    ("name", "Grace Hopper") :: ("email", "grace@example.com") :: ("password", "cobol1959") :: Nil,
                    app, user));
                TestAssert.status(303, TestSession.postFormWithCsrf("/logout", Nil, app, user));
                TestAssert.ok(TestSession.get("/register", app, user))
            });

            Behavior.action("Registering again with the same email is rejected with 422", () -> {
                let regDup = TestSession.postFormWithCsrf("/register",
                    ("name", "Grace Duplicate") :: ("email", "grace@example.com") :: ("password", "cobol1959") :: Nil,
                    app, user);
                TestAssert.status(422, regDup)
            });

            Behavior.action("Signing in with an incorrect password is rejected with 422", () -> {
                let badLogin = TestSession.postFormWithCsrf("/login",
                    ("email", "grace@example.com") :: ("password", "wrongpass") :: Nil,
                    app, user);
                TestAssert.status(422, badLogin)
            })
        })

    /// Login brute-force protection returns 429 Too Many Requests after threshold.
    @Test
    pub def testRepeatedFailedLoginsTrigger429RateLimiting(): Unit \ {IO, Assert} =
        E2EHarness.behavior("06 Customer Accounts", "Guest", "06.09 Throttle repeated failed login attempts with 429 Too Many Requests (protects 06.01)", (_ctx, app) -> region rc {
            let attacker = TestSession.make(rc);
            Behavior.action("Client opens the login form", () -> {
                TestAssert.ok(TestSession.get("/login", app, attacker))
            });

            Behavior.action("Repeated failed login attempts trigger 429 Too Many Requests", () -> {
                def hammer(n: Int32): Response \ {IO, Read[rc], Write[rc]} = {
                    let res = TestSession.postFormWithCsrf("/login",
                        ("email", "ada@example.com") :: ("password", "bad-guess") :: Nil, app, attacker);
                    if (n <= 1 or Response.statusCode(res) == 429) res else hammer(n - 1)
                };
                let finalRes = hammer(15);
                TestAssert.status(429, finalRes)
            })
        })

    /// Password reset hides account existence (anti-enumeration) and rejects invalid reset tokens.
    @Test
    pub def testPasswordResetHidesAccountExistenceAndRejectsInvalidTokens(): Unit \ {IO, Assert} =
        E2EHarness.behavior("06 Customer Accounts", "Guest", "06.07 Handle password reset without leaking account existence and reject invalid tokens (protects 06.01)", (_ctx, app) -> region rc {
            let guest = TestSession.make(rc);
            Behavior.action("Guest submits password reset requests for known and unknown emails with identical 303 redirects", () -> {
                TestAssert.ok(TestSession.get("/forgot-password", app, guest));
                TestAssert.status(303, TestSession.postFormWithCsrf("/forgot-password", ("email", "ada@example.com") :: Nil, app, guest));
                TestAssert.status(303, TestSession.postFormWithCsrf("/forgot-password", ("email", "nobody@nowhere.invalid") :: Nil, app, guest))
            });

            Behavior.action("Guest opens a password reset link with an invalid token", () -> {
                let resetPg = TestSession.get("/reset-password/bogus-token-123", app, guest);
                TestAssert.ok(resetPg)
            });

            Behavior.action("Submitting a new password with the invalid token redirects with an expiration error", () -> {
                let badReset = TestSession.postFormWithCsrf("/reset-password/bogus-token-123",
                    ("password", "newpassword123") :: Nil, app, guest);
                TestAssert.status(303, badReset);
                let after = TestSession.get("/forgot-password", app, guest);
                TestAssert.ok(after);
                TestAssert.bodyContains("invalid or has expired", after)
            })
        })
}
