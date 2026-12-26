mod Tests.Admin.SecurityAndAcl {
    use Assert.{assertEq, assertTrue}
    use Shared.Totp
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.Behavior
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Anonymous requests to /admin routes redirect to /login (303).
    @Test
    pub def testAnonymousVisitorRedirectsToLoginOnAdminRoutes(): Unit \ {IO, Assert} =
        E2EHarness.behavior("13 Admin Access & Console", "Guest", "13.10 Redirect anonymous visitors to /login on protected /admin routes (protects 01.01)", (_ctx, app) -> region rc {
            let anon = TestSession.make(rc);

            Behavior.action("Request the admin dashboard anonymously and confirm redirect to /login", () -> {
                let rAnon = TestSession.get("/admin", app, anon);
                TestAssert.status(303, rAnon);
                TestAssert.redirectsTo("/login", rAnon)
            });

            Behavior.action("Request admin pricing and security routes anonymously and confirm 303 redirects", () -> {
                TestAssert.status(303, TestSession.get("/admin/pricing", app, anon));
                TestAssert.status(303, TestSession.get("/admin/security", app, anon))
            })
        })

    /// Regular customers receive 403 Forbidden on all protected /admin routes.
    @Test
    pub def testRegularCustomerReceivesForbiddenOnAdminRoutes(): Unit \ {IO, Assert} =
        E2EHarness.behavior("13 Admin Access & Console", "Customer", "13.09 Block regular customer accounts from all /admin backoffice routes with 403 (protects 01.01, 06.01)", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);

            Behavior.action("Sign in as a regular storefront customer", () -> {
                TestAssert.status(303, E2EHarness.login("ada@example.com", "tech123", app, cust))
            });

            Behavior.action("Request protected admin sections and confirm 403 Forbidden", () -> {
                TestAssert.forbidden(TestSession.get("/admin", app, cust));
                TestAssert.forbidden(TestSession.get("/admin/pricing", app, cust));
                TestAssert.forbidden(TestSession.get("/admin/invoices", app, cust));
                TestAssert.forbidden(TestSession.get("/admin/security", app, cust));
                TestAssert.forbidden(TestSession.get("/admin/system", app, cust))
            })
        })

    /// Admin creates a custom ACL permission role and assigns it to a staff user.
    @Test
    pub def testAdminCreatesCustomPermissionRoleAndAssignsIt(): Unit \ {IO, Assert} =
        E2EHarness.behavior("13 Admin Access & Console", "Admin", "13.01 Create custom ACL permission roles and assign them to staff accounts (builds on 01.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Sign in as admin and open the security roles screen", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let secPg = TestSession.get("/admin/security", app, admin);
                TestAssert.ok(secPg);
                TestAssert.bodyContains("Super Administrator", secPg);
                TestAssert.bodyContains("Catalog Manager", secPg)
            });

            Behavior.action("Create the Warehouse Lead role and assign it to a staff account", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/security/roles",
                    ("code", "warehouse_lead") :: ("name", "Warehouse Lead") :: ("permissions", "catalog,sales,system") :: Nil,
                    app, admin));
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/security/assign-role",
                    ("user_id", "2") :: ("role_code", "warehouse_lead") :: Nil, app, admin))
            });

            Behavior.action("Reload security settings and confirm the custom role is active", () -> {
                let secAfter = TestSession.get("/admin/security", app, admin);
                TestAssert.ok(secAfter);
                TestAssert.bodyContains("Warehouse Lead", secAfter);
                TestAssert.bodyContains("warehouse_lead", secAfter)
            })
        })

    /// Runtime Admin ACL: catalog_manager can access /admin/products & /admin/cms-blocks, but gets 403 on /admin/orders & /admin/security.
    @Test
    pub def testAdminDowngradedToCatalogManagerGets403OnOrdersAndSecurityRoutes(): Unit \ {IO, Assert} =
        E2EHarness.behavior("13 Admin Access & Console", "Admin", "13.07 Restrict Catalog Managers to catalog modules and return 403 on orders and security (validates 13.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Sign in as admin and assign the catalog_manager role", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/security", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/security/assign-role",
                    ("user_id", "2") :: ("role_code", "catalog_manager") :: Nil, app, admin))
            });

            Behavior.action("Confirm catalog manager can open products, CMS blocks, and pricing", () -> {
                TestAssert.ok(TestSession.get("/admin/products", app, admin));
                TestAssert.ok(TestSession.get("/admin/cms-blocks", app, admin));
                TestAssert.ok(TestSession.get("/admin/pricing", app, admin))
            });

            Behavior.action("Confirm catalog manager receives 403 Forbidden on orders, invoices, security, and system", () -> {
                TestAssert.forbidden(TestSession.get("/admin/orders", app, admin));
                TestAssert.forbidden(TestSession.get("/admin/invoices", app, admin));
                TestAssert.forbidden(TestSession.get("/admin/security", app, admin));
                TestAssert.forbidden(TestSession.get("/admin/system", app, admin))
            })
        })

    /// TOTP 2FA setup: generate Base32 secret -> reject wrong code -> verify live TOTP code & enable -> disable.
    @Test
    pub def testAdminSetsUpVerifiesEnablesAndDisablesTotpTwoFactorAuth(): Unit \ {IO, Assert} =
        E2EHarness.behavior("13 Admin Access & Console", "Admin", "13.02 Enroll in RFC 6238 TOTP 2FA, reject invalid codes, enable, and disable it (builds on 01.01)", (ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            let secret = Behavior.action("Sign in as admin and generate a new TOTP 2FA provisioning secret", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/security", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/setup", Nil, app, admin));
                let setupPg = TestSession.get("/admin/security", app, admin);
                TestAssert.ok(setupPg);
                TestAssert.bodyContains("otpauth://totp/", setupPg);
                match E2EHarness.extractTotpSecret(Response.body(setupPg)) {
                    case None => { Assert.fail("Expected otpauth secret on /admin/security"); "" }
                    case Some(s) =>
                        Behavior.verify("Extracted TOTP provisioning secret is non-empty", not String.isEmpty(s));
                        s
                }
            });

            Behavior.action("Submit an invalid 6-digit TOTP code and confirm enrollment is rejected", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/enable", ("totp_code", "000000") :: Nil, app, admin));
                let afterBad = TestSession.get("/admin/security", app, admin);
                TestAssert.ok(afterBad);
                TestAssert.bodyContains("Invalid 6-digit TOTP code", afterBad)
            });

            Behavior.action("Submit the valid RFC 6238 TOTP code and confirm 2FA is enabled", () -> {
                match Totp.generateCode(secret, ctx#nowMs) {
                    case Err(e) => Assert.fail("Totp.generateCode failed: ${e}")
                    case Ok(validCode) =>
                        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/enable", ("totp_code", validCode) :: Nil, app, admin));
                        let afterGood = TestSession.get("/admin/security", app, admin);
                        TestAssert.ok(afterGood);
                        TestAssert.bodyContains("ENABLED", afterGood)
                }
            });

            Behavior.action("Disable 2FA and confirm security screen returns to setup state", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/disable", Nil, app, admin));
                let afterDis = TestSession.get("/admin/security", app, admin);
                TestAssert.ok(afterDis);
                TestAssert.bodyContainsText("Verify & Enable 2FA", afterDis)
            })
        })

    /// Admin with enabled TOTP is gated at /login/2fa before gaining /admin access.
    @Test
    pub def testAdminWithTotpEnabledMustPassTwoFactorChallengeBeforeAdminAccess(): Unit \ {IO, Assert} =
        E2EHarness.behavior("13 Admin Access & Console", "Admin", "13.03 Require TOTP 2FA challenge on sign-in before unlocking /admin access (extends 13.02)", (ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            let validCode = Behavior.action("Admin enables RFC 6238 TOTP 2FA on their account", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/security", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/setup", Nil, app, admin));
                let setupPg = TestSession.get("/admin/security", app, admin);
                match E2EHarness.extractTotpSecret(Response.body(setupPg)) {
                    case None => { Assert.fail("Expected TOTP secret on /admin/security"); "" }
                    case Some(secret) =>
                        match Totp.generateCode(secret, ctx#nowMs) {
                            case Err(e) => { Assert.fail("Totp.generateCode failed: ${e}"); "" }
                            case Ok(code) =>
                                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/enable",
                                    ("totp_code", code) :: Nil, app, admin));
                                code
                        }
                }
            });

            Behavior.action("Sign back in, confirm /admin stays blocked, and open the /login/2fa challenge", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/logout", Nil, app, admin));
                let _ = TestSession.get("/login", app, admin);
                let loginResp = TestSession.postFormWithCsrf("/login",
                    ("email", "admin@weftelectronics.com") :: ("password", "admin123") :: Nil, app, admin);
                TestAssert.redirectsTo("/login/2fa", loginResp);

                let blocked = TestSession.get("/admin", app, admin);
                TestAssert.redirectsTo("/login", blocked);

                let chalPg = TestSession.get("/login/2fa", app, admin);
                TestAssert.ok(chalPg);
                TestAssert.bodyContains("Two-Factor", chalPg)
            });

            Behavior.action("Submit an invalid TOTP code on /login/2fa and receive 422 Unprocessable", () -> {
                let badPost = TestSession.postFormWithCsrf("/login/2fa", ("totp_code", "000000") :: Nil, app, admin);
                TestAssert.unprocessable(badPost)
            });

            Behavior.action("Submit the valid TOTP code and unlock the /admin dashboard", () -> {
                let okPost = TestSession.postFormWithCsrf("/login/2fa", ("totp_code", validCode) :: Nil, app, admin);
                TestAssert.redirectsTo("/admin", okPost);
                TestAssert.ok(TestSession.get("/admin", app, admin))
            })
        })

    /// Pure RFC 4648 Base32 & RFC 6238 Appendix B SHA-1 TOTP test vector check.
    @Test
    pub def testTotpRfc6238AndBase32Pure(): Unit \ Assert = {
        let raw = Vector#{ 72i8, 101i8, 108i8, 108i8, 111i8 };
        let b32 = Totp.base32Encode(raw);
        assertEq(expected = "JBSWY3DP", b32);
        match Totp.base32Decode(b32) {
            case Ok(dec) => assertEq(expected = raw, dec)
            case Err(e)  => Assert.fail("Base32 decode failed: ${e}")
        };

        let rfcSecret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
        match Totp.generateCode(rfcSecret, 59000i64) {
            case Ok(code) => assertEq(expected = "287082", code)
            case Err(e)   => Assert.fail("TOTP RFC 6238 failed: ${e}")
        };
        assertTrue(Totp.verifyCode(rfcSecret, "287082", 59000i64));
        assertTrue(Totp.verifyCode(rfcSecret, "287082", 89000i64));
        assertTrue(not Totp.verifyCode(rfcSecret, "000000", 59000i64));
        assertTrue(String.contains({substr = "otpauth://totp/"}, Totp.otpAuthUri("Weft Store", "admin@weft.test", rfcSecret)))
    }
}
