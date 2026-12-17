mod Unit.TestMagentoCatalogGraphQlAndSecurity {
    use Assert.{assertTrue}
    use Shared.Totp
    use Support.PureHarness
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    @Test
    pub def testGraphQlCompareAndStockAlertsPure(): Unit \ Assert = {
        let _ = PureHarness.runPureShop(app -> region rc {
            let client = TestSession.make(rc);

            // 1. Storefront GraphQL API (POST /graphql) with arguments & field projection
            let gqlReq = Request.make(Method.Post, "/graphql")
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withBody("{\"query\":\"{ storeConfig { storeName currencyCode } storeViews { code currencyCode } product(slug: \\\"ethiopia-yirgacheffe\\\") { sku name attributes tierPrices } cmsBlocks(identifier: \\\"home_promo\\\") { identifier title } }\"}");
            let gqlRes = TestSession.send(gqlReq, app, client);
            TestAssert.ok(gqlRes);
            TestAssert.bodyContains("Weft Commerce", gqlRes);
            TestAssert.bodyContains("COF-ETH-01", gqlRes);
            TestAssert.bodyContains("Gedeb, Yirgacheffe, Ethiopia", gqlRes);
            TestAssert.bodyContains("home_promo", gqlRes);

            // Malformed GraphQL returns 400
            let badGql = Request.make(Method.Post, "/graphql")
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withBody("{\"query\":\"invalid\"}");
            TestAssert.status(400, TestSession.send(badGql, app, client));

            // 2. PDP renders EAV Attributes, Up-Sells (#1) & Volume Tier Pricing (#2)
            let pdpRes = TestSession.get("/products/ethiopia-yirgacheffe", app, client);
            TestAssert.ok(pdpRes);
            TestAssert.bodyContains("Gedeb, Yirgacheffe, Ethiopia", pdpRes);
            TestAssert.bodyContains("Recommended Upgrades (Up-Sell)", pdpRes);
            let pdp2Res = TestSession.get("/products/colombia-huila-pink-bourbon", app, client);
            TestAssert.ok(pdp2Res);
            TestAssert.bodyContains("Volume Tier Pricing", pdp2Res);

            // 3. Product Comparison (/compare/add -> /compare -> /compare/remove)
            let add1 = TestSession.postFormWithCsrf("/compare/add", ("product_id", "1") :: Nil, app, client);
            TestAssert.status(303, add1);
            let add2 = TestSession.postFormWithCsrf("/compare/add", ("product_id", "2") :: Nil, app, client);
            TestAssert.status(303, add2);
            let cmpRes = TestSession.get("/compare", app, client);
            TestAssert.ok(cmpRes);
            TestAssert.bodyContains("Ethiopia Yirgacheffe", cmpRes);
            TestAssert.bodyContains("Colombia Huila", cmpRes);
            TestAssert.bodyContains("Gedeb, Yirgacheffe, Ethiopia", cmpRes);
            let rem1 = TestSession.postFormWithCsrf("/compare/remove", ("product_id", "1") :: Nil, app, client);
            TestAssert.status(303, rem1);

            // 4. Back-in-Stock / Price-Drop Alert
            let alertRes = TestSession.postFormWithCsrf("/products/1/alerts",
                ("email", "watcher@example.com") :: ("alert_type", "stock") :: Nil, app, client);
            TestAssert.status(303, alertRes)
        });
        ()
    }

    @Test
    pub def testAdminAclTotp2FaAndSystemIndexersPure(): Unit \ Assert = {
        let _ = PureHarness.runPureShop(app -> region rc {
            let admin = TestSession.make(rc);
            let _ = PureHarness.loginPure("admin@weftroasters.com", "admin123", app, admin);

            // 1. Admin Security page: ACL roles + TOTP 2FA Setup -> Verify -> Enable -> Disable
            let secRes = TestSession.get("/admin/security", app, admin);
            TestAssert.ok(secRes);
            TestAssert.bodyContains("Super Administrator", secRes);
            TestAssert.bodyContains("Two-Factor Authentication", secRes);

            // Save a custom ACL role
            let roleRes = TestSession.postFormWithCsrf("/admin/security/roles",
                ("code", "merchandiser") :: ("name", "Merchandiser") :: ("permissions", "catalog,content") :: Nil,
                app, admin);
            TestAssert.status(303, roleRes);

            // Setup TOTP 2FA secret
            let setupRes = TestSession.postFormWithCsrf("/admin/2fa/setup", Nil, app, admin);
            TestAssert.status(303, setupRes);
            let secAfterSetup = TestSession.get("/admin/security", app, admin);
            TestAssert.ok(secAfterSetup);
            TestAssert.bodyContains("otpauth://totp/", secAfterSetup);

            // Extract Base32 secret from `secret=<BASE32>&issuer=`
            let bodyStr = Response.body(secAfterSetup);
            let secretOpt = extractTotpSecret(bodyStr);
            match secretOpt {
                case None => Assert.fail("Expected otpauth secret in /admin/security HTML")
                case Some(secret) =>
                    // Wrong code fails to enable
                    let badEn = TestSession.postFormWithCsrf("/admin/2fa/enable", ("totp_code", "000000") :: Nil, app, admin);
                    TestAssert.status(303, badEn);
                    // Valid code computed at PureHarness fixed clock (1735689600000ms) enables 2FA!
                    match Totp.generateCode(secret, 1735689600000i64) {
                        case Err(e) => Assert.fail("Could not generate test TOTP code: ${e}")
                        case Ok(validCode) =>
                            let okEn = TestSession.postFormWithCsrf("/admin/2fa/enable", ("totp_code", validCode) :: Nil, app, admin);
                            TestAssert.status(303, okEn);
                            let secEnabled = TestSession.get("/admin/security", app, admin);
                            TestAssert.bodyContains("ENABLED", secEnabled);
                            // Disable 2FA
                            let disRes = TestSession.postFormWithCsrf("/admin/2fa/disable", Nil, app, admin);
                            TestAssert.status(303, disRes)
                    }
            };

            // 2. Admin System: Cache Flush & Indexers Reindex
            let sysRes = TestSession.get("/admin/system", app, admin);
            TestAssert.ok(sysRes);
            TestAssert.bodyContains("catalog_product_price", sysRes);
            let flushRes = TestSession.postFormWithCsrf("/admin/system/cache/flush", Nil, app, admin);
            TestAssert.status(303, flushRes);
            let reidxRes = TestSession.postFormWithCsrf("/admin/system/reindex-all", Nil, app, admin);
            TestAssert.status(303, reidxRes);
            let sysAfter = TestSession.get("/admin/system", app, admin);
            TestAssert.bodyContains("Successfully reindexed", sysAfter);
            assertTrue(true)
        });
        ()
    }

    def extractTotpSecret(html: String): Option[String] = {
        let marker = "secret=";
        match String.indexOf({substr = marker}, html) {
            case None => None
            case Some(idx) =>
                let rest = String.drop(idx + String.length(marker), html);
                match String.indexOf({substr = "&"}, rest) {
                    case None    => None
                    case Some(e) => Some(String.slice({start = 0}, {end = e}, rest))
                }
        }
    }
}
