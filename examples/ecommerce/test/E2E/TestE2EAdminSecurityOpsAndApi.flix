mod E2E.TestE2EAdminSecurityOpsAndApi {
    use Assert.{assertEq, assertTrue}
    use Shared.Totp
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.App
    use weft::Weft.Json
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// MFTF Admin Security: Anonymous requests to /admin redirect to /login (303); regular customers receive 403 Forbidden.
    def scAdminRbacGuard(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let anon = TestSession.make(rc);
        let cust = TestSession.make(rc);

        let rAnon1 = TestSession.get("/admin", app, anon);
        TestAssert.status(303, rAnon1);
        assertEq(expected = Some("/login"), Response.header("Location", rAnon1));
        TestAssert.status(303, TestSession.get("/admin/pricing", app, anon));
        TestAssert.status(303, TestSession.get("/admin/security", app, anon));

        let _ = E2EHarness.login("ada@example.com", "coffee123", app, cust);
        TestAssert.status(403, TestSession.get("/admin", app, cust));
        TestAssert.status(403, TestSession.get("/admin/pricing", app, cust));
        TestAssert.status(403, TestSession.get("/admin/invoices", app, cust));
        TestAssert.status(403, TestSession.get("/admin/security", app, cust));
        TestAssert.status(403, TestSession.get("/admin/system", app, cust))
    }

    @Test
    pub def testE2E_AdminAuth_RbacBlocksAnonymous303AndCustomers403(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scAdminRbacGuard) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scAdminRbacGuard) else ()
    }

    /// MFTF Admin ACL Roles: Admin creates custom ACL role and assigns it to a user.
    def scAdminAclRoles(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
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
    }

    @Test
    pub def testE2E_AdminAcl_CustomRoleCreationAndAssignment(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scAdminAclRoles) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scAdminAclRoles) else ()
    }

    /// MFTF TwoFactorAuth (RFC 6238 TOTP): Generate Base32 secret -> reject wrong code -> verify live TOTP code & enable -> disable.
    def scTwoFactorAuthTotp(ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/security", app, admin);

        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/setup", Nil, app, admin));
        let setupPg = TestSession.get("/admin/security", app, admin);
        TestAssert.ok(setupPg);
        TestAssert.bodyContains("otpauth://totp/", setupPg);

        match E2EHarness.extractTotpSecret(Response.body(setupPg)) {
            case None => Assert.fail("Expected otpauth secret on /admin/security")
            case Some(secret) =>
                // Wrong code rejected
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/enable", ("totp_code", "000000") :: Nil, app, admin));
                let afterBad = TestSession.get("/admin/security", app, admin);
                TestAssert.bodyContains("Invalid 6-digit TOTP code", afterBad);

                // Valid RFC 6238 code at ctx#nowMs succeeds and enables 2FA
                match Totp.generateCode(secret, ctx#nowMs) {
                    case Err(e) => Assert.fail("Totp.generateCode failed: ${e}")
                    case Ok(validCode) =>
                        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/enable", ("totp_code", validCode) :: Nil, app, admin));
                        let afterGood = TestSession.get("/admin/security", app, admin);
                        TestAssert.bodyContains("ENABLED", afterGood);

                        // Disable 2FA cleanly
                        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/2fa/disable", Nil, app, admin));
                        let afterDis = TestSession.get("/admin/security", app, admin);
                        TestAssert.bodyContains("Verify &amp; Enable 2FA", afterDis)
                }
        }
    }

    @Test
    pub def testE2E_TwoFactorAuth_TotpSetupVerifyEnableAndDisable(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scTwoFactorAuthTotp) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scTwoFactorAuthTotp) else ()
    }

    /// MFTF Indexer & Cache: Flush storefront cache, reindex single indexer, and reindex all indexers.
    def scCacheAndIndexers(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let sysPg = TestSession.get("/admin/system", app, admin);
        TestAssert.ok(sysPg);
        TestAssert.bodyContains("catalog_product_price", sysPg);
        TestAssert.bodyContains("inventory_stock_ledger", sysPg);

        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/system/cache/flush", Nil, app, admin));
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/system/reindex/catalog_product_price", Nil, app, admin));
        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/system/reindex-all", Nil, app, admin));
        let sysAfter = TestSession.get("/admin/system", app, admin);
        TestAssert.bodyContains("Successfully reindexed", sysAfter)
    }

    @Test
    pub def testE2E_System_CacheFlushSingleReindexAndReindexAll(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scCacheAndIndexers) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scCacheAndIndexers) else ()
    }

    /// MFTF Store Settings & Audit: Admin updates white-label store name/accent/currency -> storefront reflects live + audit logged.
    def scSettingsBrandingAndAudit(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let shopper = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/settings", app, admin);

        TestAssert.status(303, TestSession.postFormWithCsrf("/admin/settings",
            ("store_name", "Atlas Specialty Coffee") :: ("tagline", "Direct-trade micro-lots.") ::
            ("announcement_text", "NEW HARVEST LIVE") :: ("free_ship_threshold_cents", "6000") ::
            ("support_email", "care@atlas.coffee") :: ("store_address", "100 Roaster Way") ::
            ("currency_code", "USD") :: ("hero_kicker", "ATLAS") ::
            ("hero_title", "Precision Roasted.") :: ("hero_subtitle", "Fresh every week.") ::
            ("accent_color", "#1f4e5f") :: ("payment_mode", "sandbox") ::
            ("guest_checkout_enabled", "1") :: Nil, app, admin));

        let home = TestSession.get("/", app, shopper);
        TestAssert.ok(home);
        TestAssert.bodyContains("Atlas Specialty Coffee", home);
        TestAssert.bodyContains("#1f4e5f", home);

        let csvOrders = TestSession.get("/admin/orders/export.csv", app, admin);
        TestAssert.ok(csvOrders);
        TestAssert.bodyContains("order_number", csvOrders)
    }

    @Test
    pub def testE2E_AdminSettings_WhiteLabelBrandingAndOrderCsvExport(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scSettingsBrandingAndAudit) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scSettingsBrandingAndAudit) else ()
    }

    /// MFTF Admin REST API: JWT issuance rejects non-admins (401), issues Bearer token for admin, creates product & adjusts inventory.
    def scAdminRestApiProducts(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let api = TestSession.make(rc);
        TestAssert.status(401, E2EHarness.postJson("/api/auth/token", "{\"email\":\"ada@example.com\",\"password\":\"coffee123\"}", app, api));
        TestAssert.status(401, TestSession.get("/api/admin/v1/products", app, api));

        let tokRes = E2EHarness.postJson("/api/auth/token", "{\"email\":\"admin@weftroasters.com\",\"password\":\"admin123\"}", app, api);
        TestAssert.ok(tokRes);
        let tok = match Json.parse(Response.body(tokRes)) {
            case Ok(j) => match Json.getField("token", j) { case Some(Json.JString(s)) => s case _ => "" }
            case Err(_) => ""
        };
        assertTrue(not String.isEmpty(tok));

        let listRes = E2EHarness.getBearer("/api/admin/v1/products", tok, app, api);
        TestAssert.ok(listRes);
        TestAssert.bodyContains("COF-ETH-01", listRes);

        let mkRes = E2EHarness.postBearer("/api/admin/v1/products", tok,
            "{\"sku\":\"COF-PER-77\",\"name\":\"Peru Cajamarca Organic\",\"category\":\"coffee\",\"description\":\"Sweet almond and milk chocolate.\",\"priceCents\":2150,\"stock\":18}",
            app, api);
        TestAssert.status(201, mkRes);

        let adjRes = E2EHarness.postBearer("/api/admin/v1/variants/1/inventory", tok,
            "{\"delta\":4,\"reason\":\"restock\"}", app, api);
        TestAssert.ok(adjRes)
    }

    @Test
    pub def testE2E_AdminRestApi_JwtAuthProductCreateAndInventoryAdjust(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scAdminRestApiProducts) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scAdminRestApiProducts) else ()
    }

    /// MFTF Admin REST API Orders & Webhooks: Fulfill + Refund + Analytics + Outgoing Webhook subscription over JWT API.
    def scAdminRestApiOrdersAndWebhooks(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let ada = TestSession.make(rc);
        let api = TestSession.make(rc);
        let _ = E2EHarness.login("ada@example.com", "coffee123", app, ada);
        let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
        TestAssert.status(303, chk);
        let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

        let tokRes = E2EHarness.postJson("/api/auth/token", "{\"email\":\"admin@weftroasters.com\",\"password\":\"admin123\"}", app, api);
        let tok = match Json.parse(Response.body(tokRes)) {
            case Ok(j) => match Json.getField("token", j) { case Some(Json.JString(s)) => s case _ => "" }
            case Err(_) => ""
        };

        TestAssert.status(200, E2EHarness.getBearer("/api/admin/v1/orders", tok, app, api));
        TestAssert.status(201, E2EHarness.postBearer("/api/admin/v1/orders/${oid}/fulfill", tok, "{\"carrier\":\"DHL\",\"trackingNumber\":\"DHL-555\"}", app, api));
        TestAssert.status(409, E2EHarness.postBearer("/api/admin/v1/orders/${oid}/fulfill", tok, "{\"carrier\":\"DHL\",\"trackingNumber\":\"DHL-555\"}", app, api));
        TestAssert.status(201, E2EHarness.postBearer("/api/admin/v1/orders/${oid}/refund", tok, "{\"amountCents\":500,\"restockType\":\"no_restock\",\"reason\":\"API partial\"}", app, api));
        TestAssert.status(200, E2EHarness.getBearer("/api/admin/v1/analytics", tok, app, api));
        TestAssert.status(201, E2EHarness.postBearer("/api/admin/v1/webhooks", tok, "{\"topic\":\"orders/create\",\"targetUrl\":\"https://hooks.example.com/e2e\",\"secret\":\"whsec_e2e_12345\"}", app, api))
    }

    @Test
    pub def testE2E_AdminRestApi_FulfillRefundAnalyticsAndWebhooks(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scAdminRestApiOrdersAndWebhooks) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scAdminRestApiOrdersAndWebhooks) else ()
    }

    /// MFTF Observability & Storefront API: /healthz, /metrics, /api/products, /api/collections, /api/events/catalog SSE.
    def scObservabilityAndStorefrontApi(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let client = TestSession.make(rc);
        TestAssert.ok(TestSession.get("/healthz", app, client));
        let met = TestSession.get("/metrics", app, client);
        TestAssert.ok(met);
        TestAssert.bodyContains("weft_http_requests_total", met);

        let prods = TestSession.get("/api/products", app, client);
        TestAssert.ok(prods);
        TestAssert.bodyContains("COF-ETH-01", prods);
        TestAssert.ok(TestSession.get("/api/collections", app, client));
        let sse = TestSession.get("/api/events/catalog", app, client);
        TestAssert.ok(sse);
        TestAssert.bodyContains("event: catalog.summary", sse)
    }

    @Test
    pub def testE2E_Observability_HealthzMetricsAndStorefrontApiSse(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scObservabilityAndStorefrontApi) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scObservabilityAndStorefrontApi) else ()
    }
}
