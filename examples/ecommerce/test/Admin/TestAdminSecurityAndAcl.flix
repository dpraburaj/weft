mod Tests.Admin.SecurityAndAcl {
    use Assert.{assertEq, assertTrue}
    use Shared.Totp
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.Behavior
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Anonymous requests to /admin redirect to /login (303); regular customers receive 403 Forbidden.
    @Test
    pub def testAnonymousUserRedirectsToLoginAndCustomerGetsForbiddenOnAdmin(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "Customer", "Anonymous user redirects to login and customer gets forbidden on admin", (_ctx, app) -> region rc {
            let anon = TestSession.make(rc);
            let cust = TestSession.make(rc);

            let rAnon1 = TestSession.get("/admin", app, anon);
            TestAssert.status(303, rAnon1);
            assertEq(expected = Some("/login"), Response.header("Location", rAnon1));
            TestAssert.status(303, TestSession.get("/admin/pricing", app, anon));
            TestAssert.status(303, TestSession.get("/admin/security", app, anon));

            let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
            TestAssert.status(403, TestSession.get("/admin", app, cust));
            TestAssert.status(403, TestSession.get("/admin/pricing", app, cust));
            TestAssert.status(403, TestSession.get("/admin/invoices", app, cust));
            TestAssert.status(403, TestSession.get("/admin/security", app, cust));
            TestAssert.status(403, TestSession.get("/admin/system", app, cust))
        })

    /// Admin creates a custom ACL permission role and assigns it to a staff user.
    @Test
    pub def testAdminCreatesCustomPermissionRoleAndAssignsIt(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "Admin", "Admin creates custom permission role and assigns it", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let secPg = TestSession.get("/admin/security", app, admin);
            TestAssert.ok(secPg);
            TestAssert.bodyContains("Super Administrator", secPg);
            TestAssert.bodyContains("Catalog Manager", secPg);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/security/roles",
                ("code", "warehouse_lead") :: ("name", "Warehouse Lead") :: ("permissions", "catalog,sales,system") :: Nil,
                app, admin));
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/security/assign-role",
                ("user_id", "2") :: ("role_code", "warehouse_lead") :: Nil, app, admin));

            let secAfter = TestSession.get("/admin/security", app, admin);
            TestAssert.ok(secAfter);
            TestAssert.bodyContains("Warehouse Lead", secAfter);
            TestAssert.bodyContains("warehouse_lead", secAfter)
        })

    /// Runtime Admin ACL: catalog_manager can access /admin/products & /admin/cms-blocks, but gets 403 on /admin/orders & /admin/security.
    @Test
    pub def testAdminDowngradedToCatalogManagerGets403OnOrdersAndSecurityRoutes(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "Admin", "Admin downgraded to catalog manager gets 403 on orders and security routes", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/security", app, admin);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/security/assign-role",
                ("user_id", "2") :: ("role_code", "catalog_manager") :: Nil, app, admin));

            TestAssert.ok(TestSession.get("/admin/products", app, admin));
            TestAssert.ok(TestSession.get("/admin/cms-blocks", app, admin));
            TestAssert.ok(TestSession.get("/admin/pricing", app, admin));

            TestAssert.status(403, TestSession.get("/admin/orders", app, admin));
            TestAssert.status(403, TestSession.get("/admin/invoices", app, admin));
            TestAssert.status(403, TestSession.get("/admin/security", app, admin));
            TestAssert.status(403, TestSession.get("/admin/system", app, admin))
        })

    /// TOTP 2FA setup: generate Base32 secret -> reject wrong code -> verify live TOTP code & enable -> disable.
    @Test
    pub def testAdminSetsUpVerifiesEnablesAndDisablesTotpTwoFactorAuth(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "Admin", "Admin sets up verifies enables and disables TOTP 2FA auth", (ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/security", app, admin);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/setup", Nil, app, admin));
            let setupPg = TestSession.get("/admin/security", app, admin);
            TestAssert.ok(setupPg);
            TestAssert.bodyContains("otpauth://totp/", setupPg);

            match E2EHarness.extractTotpSecret(Response.body(setupPg)) {
                case None => Assert.fail("Expected otpauth secret on /admin/security")
                case Some(secret) =>
                    TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/enable", ("totp_code", "000000") :: Nil, app, admin));
                    let afterBad = TestSession.get("/admin/security", app, admin);
                    TestAssert.bodyContains("Invalid 6-digit TOTP code", afterBad);

                    match Totp.generateCode(secret, ctx#nowMs) {
                        case Err(e) => Assert.fail("Totp.generateCode failed: ${e}")
                        case Ok(validCode) =>
                            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/enable", ("totp_code", validCode) :: Nil, app, admin));
                            let afterGood = TestSession.get("/admin/security", app, admin);
                            TestAssert.bodyContains("ENABLED", afterGood);

                            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/disable", Nil, app, admin));
                            let afterDis = TestSession.get("/admin/security", app, admin);
                            TestAssert.bodyContains("Verify &amp; Enable 2FA", afterDis)
                    }
            }
        })

    /// Admin with enabled TOTP is gated at /login/2fa before gaining /admin access.
    @Test
    pub def testAdminWithTotpEnabledMustPassTwoFactorChallengeBeforeAdminAccess(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "Admin", "Admin with TOTP enabled must pass 2FA challenge before admin access", (ctx, app) -> region rc {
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

            Behavior.action("Signing back in redirects to /login/2fa and blocks /admin until verified", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/logout", Nil, app, admin));
                let _ = TestSession.get("/login", app, admin);
                let loginResp = TestSession.postFormWithCsrf("/login",
                    ("email", "admin@weftelectronics.com") :: ("password", "admin123") :: Nil, app, admin);
                TestAssert.redirectsTo("/login/2fa", loginResp);

                let blocked = TestSession.get("/admin", app, admin);
                TestAssert.redirectsTo("/login", blocked)
            });

            Behavior.action("Wrong TOTP code is rejected (422) while valid code unlocks /admin", () -> {
                let chalPg = TestSession.get("/login/2fa", app, admin);
                TestAssert.ok(chalPg);
                TestAssert.bodyContains("Two-Factor", chalPg);
                let badPost = TestSession.postFormWithCsrf("/login/2fa", ("totp_code", "000000") :: Nil, app, admin);
                TestAssert.status(422, badPost);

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
