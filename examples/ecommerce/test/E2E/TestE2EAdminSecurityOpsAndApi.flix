mod E2E.TestE2EAdminSecurityOpsAndApi {
    use Assert.{assertEq, assertTrue}
    use Shared.Totp
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.Json
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// MFTF Admin Security: Anonymous requests to /admin redirect to /login (303); regular customers receive 403 Forbidden.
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

    /// MFTF Admin ACL Roles: Admin creates custom ACL role and assigns it to a user.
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

    /// MFTF TwoFactorAuth (RFC 6238 TOTP): Generate Base32 secret -> reject wrong code -> verify live TOTP code & enable -> disable.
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
        })

    /// MFTF Indexer & Cache: Flush storefront cache, reindex single indexer, and reindex all indexers.
    @Test
    pub def testAdminFlushesStorefrontCacheAndReindexesCatalogIndexers(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "Admin", "Admin flushes storefront cache and reindexes catalog indexers", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let sysPg = TestSession.get("/admin/system", app, admin);
            TestAssert.ok(sysPg);
            TestAssert.bodyContains("catalog_product_price", sysPg);
            TestAssert.bodyContains("inventory_stock_ledger", sysPg);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/system/cache/flush", Nil, app, admin));
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/system/reindex/catalog_product_price", Nil, app, admin));
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/system/reindex-all", Nil, app, admin));
            let sysAfter = TestSession.get("/admin/system", app, admin);
            TestAssert.bodyContains("Successfully reindexed", sysAfter)
        })

    /// MFTF Store Settings & Audit: Admin updates white-label store name/accent/currency -> storefront reflects live + audit logged.
    @Test
    pub def testAdminUpdatesStoreBrandingSettingsAndExportsOrdersCsv(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "Admin", "Admin updates store branding settings and exports orders CSV", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/settings", app, admin);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/settings",
                ("store_name", "Atlas Hardware Labs") :: ("tagline", "Modular desktop electronics.") ::
                ("announcement_text", "NEW HARVEST LIVE") :: ("free_ship_threshold_cents", "6000") ::
                ("support_email", "care@atlashardware.io") :: ("store_address", "100 Circuit Way") ::
                ("currency_code", "USD") :: ("hero_kicker", "ATLAS") ::
                ("hero_title", "Precision Engineered.") :: ("hero_subtitle", "Calibrated every batch.") ::
                ("accent_color", "#1f4e5f") :: ("payment_mode", "sandbox") ::
                ("guest_checkout_enabled", "1") :: Nil, app, admin));

            let home = TestSession.get("/", app, shopper);
            TestAssert.ok(home);
            TestAssert.bodyContains("Atlas Hardware Labs", home);
            TestAssert.bodyContains("#1f4e5f", home);

            let csvOrders = TestSession.get("/admin/orders/export.csv", app, admin);
            TestAssert.ok(csvOrders);
            TestAssert.bodyContains("order_number", csvOrders)
        })

    /// MFTF Admin REST API: JWT issuance rejects non-admins (401), issues Bearer token for admin, creates product & adjusts inventory.
    @Test
    pub def testAdminRestApiRequiresJwtToCreateProductsAndAdjustInventory(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "API Client", "Admin REST API requires JWT to create products and adjust inventory", (_ctx, app) -> region rc {
            let api = TestSession.make(rc);
            TestAssert.status(401, E2EHarness.postJson("/api/auth/token", "{\"email\":\"ada@example.com\",\"password\":\"tech123\"}", app, api));
            TestAssert.status(401, TestSession.get("/api/admin/v1/products", app, api));

            let tokRes = E2EHarness.postJson("/api/auth/token", "{\"email\":\"admin@weftelectronics.com\",\"password\":\"admin123\"}", app, api);
            TestAssert.ok(tokRes);
            let tok = match Json.parse(Response.body(tokRes)) {
                case Ok(j) => match Json.getField("token", j) { case Some(Json.JString(s)) => s case _ => "" }
                case Err(_) => ""
            };
            assertTrue(not String.isEmpty(tok));

            let listRes = E2EHarness.getBearer("/api/admin/v1/products", tok, app, api);
            TestAssert.ok(listRes);
            TestAssert.bodyContains("AUD-DAC-01", listRes);

            let mkRes = E2EHarness.postBearer("/api/admin/v1/products", tok,
                "{\"sku\":\"AUD-MIC-77\",\"name\":\"Studio USB-C Condenser Mic\",\"category\":\"audio\",\"description\":\"Cardioid USB-C broadcast condenser microphone.\",\"priceCents\":2150,\"stock\":18}",
                app, api);
            TestAssert.status(201, mkRes);

            let adjRes = E2EHarness.postBearer("/api/admin/v1/variants/1/inventory", tok,
                "{\"delta\":4,\"reason\":\"restock\"}", app, api);
            TestAssert.ok(adjRes)
        })

    /// MFTF Admin REST API Orders & Webhooks: Fulfill + Refund + Analytics + Outgoing Webhook subscription over JWT API.
    @Test
    pub def testAdminRestApiFulfillsRefundsFetchesAnalyticsAndCreatesWebhooks(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "API Client", "Admin REST API fulfills refunds fetches analytics and creates webhooks", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let api = TestSession.make(rc);
            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
            let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "pickup", "OR", app, ada);
            TestAssert.status(303, chk);
            let oid = E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64);

            let tokRes = E2EHarness.postJson("/api/auth/token", "{\"email\":\"admin@weftelectronics.com\",\"password\":\"admin123\"}", app, api);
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
        })

    /// MFTF Observability & Storefront API: /healthz, /metrics, /api/products, /api/collections, /api/events/catalog SSE.
    @Test
    pub def testHealthzMetricsStorefrontJsonApiAndCatalogSseRespondOk(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "API Client", "Healthz metrics storefront JSON API and catalog SSE respond ok", (_ctx, app) -> region rc {
            let client = TestSession.make(rc);
            TestAssert.ok(TestSession.get("/healthz", app, client));
            let met = TestSession.get("/metrics", app, client);
            TestAssert.ok(met);
            TestAssert.bodyContains("weft_http_requests_total", met);

            let prods = TestSession.get("/api/products", app, client);
            TestAssert.ok(prods);
            TestAssert.bodyContains("AUD-DAC-01", prods);
            TestAssert.ok(TestSession.get("/api/collections", app, client));
            let sse = TestSession.get("/api/events/catalog", app, client);
            TestAssert.ok(sse);
            TestAssert.bodyContains("event: catalog.summary", sse)
        })
}
