mod Tests.Admin.SettingsAnalyticsAndCrm {
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Admin updates white-label store branding/accent/settings -> storefront reflects live + orders CSV exports.
    @Test
    pub def testAdminUpdatesStoreBrandingSettingsAndExportsOrdersCsv(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "Admin", "Admin updates store branding settings and exports orders CSV", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/settings", app, admin);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/settings",
                ("store_name", "Atlas Hardware Labs") :: ("tagline", "Modular desktop electronics.") ::
                ("announcement_text", "NEW HARDWARE LIVE") :: ("free_ship_threshold_cents", "6000") ::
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

    /// Admin views revenue analytics after order placement and updates customer CRM tags & notes.
    @Test
    pub def testAdminViewsStoreAnalyticsAndUpdatesCustomerCrmProfile(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "Admin", "Admin views store analytics and updates customer CRM profile", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);

            let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
            let chk = E2EHarness.placeQuickCardOrder("1", "2", "tok_visa_ok", "pickup", "OR", app, ada);
            TestAssert.status(303, chk);

            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let ana = TestSession.get("/admin/analytics", app, admin);
            TestAssert.ok(ana);
            TestAssert.bodyContains("Pulse USB-C DAC &amp; Headphone Amp", ana);

            let crmList = TestSession.get("/admin/customers", app, admin);
            TestAssert.ok(crmList);
            TestAssert.bodyContains("Ada Lovelace", crmList);

            let custDet = TestSession.get("/admin/customers/1", app, admin);
            TestAssert.ok(custDet);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/customers/1",
                ("tags", "vip,audiophile") :: ("notes", "Prefers balanced 4.4mm connectors") :: Nil,
                app, admin));

            let custAfter = TestSession.get("/admin/customers/1", app, admin);
            TestAssert.ok(custAfter);
            TestAssert.bodyContains("vip,audiophile", custAfter);
            TestAssert.bodyContains("Prefers balanced 4.4mm connectors", custAfter)
        })

    /// Admin creates, toggles, and deletes outgoing webhook subscriptions from the backoffice UI.
    @Test
    pub def testAdminManagesOutgoingWebhookSubscriptionsInBackoffice(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "Admin", "Admin manages outgoing webhook subscriptions in backoffice", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/webhooks", app, admin);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/webhooks",
                ("topic", "orders/create") ::
                ("target_url", "https://erp.example.com/hooks/orders") ::
                ("secret", "whsec_backoffice_12345") :: Nil,
                app, admin));

            let list1 = TestSession.get("/admin/webhooks", app, admin);
            TestAssert.ok(list1);
            TestAssert.bodyContains("https://erp.example.com/hooks/orders", list1);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/webhooks/1/toggle", Nil, app, admin));
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/webhooks/1/delete", Nil, app, admin));
            let list2 = TestSession.get("/admin/webhooks", app, admin);
            TestAssert.ok(list2);
            TestAssert.bodyNotContains("https://erp.example.com/hooks/orders", list2)
        })

    /// Admin exports Products CSV and Customers CSV and runs bulk product status updates.
    @Test
    pub def testAdminExportsProductsAndCustomersCsvAndBulkUpdatesProductStatus(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Admin Security, Ops & REST API", "Merchant Admin", "Admin exports products and customers CSV and bulk archives products", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);

            let prodCsv = TestSession.get("/admin/products/export.csv", app, admin);
            TestAssert.ok(prodCsv);
            TestAssert.bodyContains("AUD-DAC-01", prodCsv);
            TestAssert.bodyContains("pulse-usbc-dac-amp", prodCsv);

            let custCsv = TestSession.get("/admin/customers/export.csv", app, admin);
            TestAssert.ok(custCsv);
            TestAssert.bodyContains("ada@example.com", custCsv);
            TestAssert.bodyContains("lifetime_spend_cents", custCsv);

            let _ = TestSession.get("/admin/products", app, admin);
            let bulkRes = TestSession.postFormWithCsrf("/admin/products/bulk",
                ("product_ids", "2") :: ("bulk_status", "archived") :: Nil,
                app, admin);
            TestAssert.status(303, bulkRes);

            let prodsAfter = TestSession.get("/admin/products", app, admin);
            TestAssert.ok(prodsAfter);
            TestAssert.bodyContains("Updated 1 product(s) to &#39;archived&#39;", prodsAfter)
        })
}
