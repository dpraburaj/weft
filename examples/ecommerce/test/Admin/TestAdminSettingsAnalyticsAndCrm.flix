mod Tests.Admin.SettingsAnalyticsAndCrm {
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Admin updates white-label store branding, accent color, and settings and sees them live on the storefront.
    @Test
    pub def testAdminUpdatesStoreBrandingSettings(): Unit \ {IO, Assert} =
        E2EHarness.behavior("01 Store Launch & Setup", "Admin", "01.02 Customize store branding, hero copy, and accent theme live on the storefront (builds on 01.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Sign in as admin and open store settings", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                TestAssert.ok(TestSession.get("/admin/settings", app, admin))
            });

            Behavior.action("Save updated store name, hero copy, and brand accent color", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/settings",
                    ("store_name", "Atlas Hardware Labs") :: ("tagline", "Modular desktop electronics.") ::
                    ("announcement_text", "NEW HARDWARE LIVE") :: ("free_ship_threshold_cents", "6000") ::
                    ("support_email", "care@atlashardware.io") :: ("store_address", "100 Circuit Way") ::
                    ("currency_code", "USD") :: ("hero_kicker", "ATLAS") ::
                    ("hero_title", "Precision Engineered.") :: ("hero_subtitle", "Calibrated every batch.") ::
                    ("accent_color", "#1f4e5f") :: ("payment_mode", "sandbox") ::
                    ("guest_checkout_enabled", "1") :: Nil, app, admin))
            });

            Behavior.action("Load the storefront home page as a shopper and confirm branding is live", () -> {
                let home = TestSession.get("/", app, shopper);
                TestAssert.ok(home);
                TestAssert.bodyContains("Atlas Hardware Labs", home);
                TestAssert.bodyContains("#1f4e5f", home)
            })
        })

    /// Admin downloads the orders CSV export from the backoffice.
    @Test
    pub def testAdminExportsOrdersCsv(): Unit \ {IO, Assert} =
        E2EHarness.behavior("12 Analytics & Operations", "Admin", "12.02 Export order records to CSV for accounting and fulfillment (builds on 09.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Sign in as admin", () -> {
                TestAssert.status(303, E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin))
            });

            Behavior.action("Download /admin/orders/export.csv and confirm CSV header columns", () -> {
                let csvOrders = TestSession.get("/admin/orders/export.csv", app, admin);
                TestAssert.ok(csvOrders);
                TestAssert.bodyContains("order_number", csvOrders)
            })
        })

    /// Admin views revenue analytics after a customer places an order.
    @Test
    pub def testAdminViewsStoreAnalytics(): Unit \ {IO, Assert} =
        E2EHarness.behavior("12 Analytics & Operations", "Admin", "12.01 Track live store revenue and product analytics after orders are placed (builds on 09.01)", (_ctx, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);

            Behavior.action("Customer signs in and places a paid card order", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, ada);
                let chk = E2EHarness.placeQuickCardOrder("1", "2", "tok_visa_ok", "pickup", "OR", app, ada);
                TestAssert.status(303, chk)
            });

            Behavior.action("Admin opens store analytics and sees the ordered product reflected", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let ana = TestSession.get("/admin/analytics", app, admin);
                TestAssert.ok(ana);
                TestAssert.bodyContainsText("Pulse USB-C DAC & Headphone Amp", ana)
            })
        })

    /// Admin views customer CRM directory and updates customer tags and notes.
    @Test
    pub def testAdminUpdatesCustomerCrmProfile(): Unit \ {IO, Assert} =
        E2EHarness.behavior("11 Subscriptions & CRM", "Admin", "11.04 Enrich customer CRM profiles with merchant tags and internal notes (builds on 06.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Sign in as admin and open the customer CRM directory", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let crmList = TestSession.get("/admin/customers", app, admin);
                TestAssert.ok(crmList);
                TestAssert.bodyContains("Ada Lovelace", crmList)
            });

            Behavior.action("Open Ada Lovelace's profile and save VIP tags and notes", () -> {
                let custDet = TestSession.get("/admin/customers/1", app, admin);
                TestAssert.ok(custDet);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/customers/1",
                    ("tags", "vip,audiophile") :: ("notes", "Prefers balanced 4.4mm connectors") :: Nil,
                    app, admin))
            });

            Behavior.action("Reload the customer profile and confirm tags and notes persisted", () -> {
                let custAfter = TestSession.get("/admin/customers/1", app, admin);
                TestAssert.ok(custAfter);
                TestAssert.bodyContains("vip,audiophile", custAfter);
                TestAssert.bodyContains("Prefers balanced 4.4mm connectors", custAfter)
            })
        })

    /// Admin creates, toggles, and deletes outgoing webhook subscriptions from the backoffice UI.
    @Test
    pub def testAdminManagesOutgoingWebhookSubscriptionsInBackoffice(): Unit \ {IO, Assert} =
        E2EHarness.behavior("14 APIs & Webhooks", "Admin", "14.13 Create, toggle, and delete outgoing webhook subscriptions in admin backoffice (complements 14.12)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Sign in as admin and create an outgoing orders/create webhook", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/webhooks", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/webhooks",
                    ("topic", "orders/create") ::
                    ("target_url", "https://erp.example.com/hooks/orders") ::
                    ("secret", "whsec_backoffice_12345") :: Nil,
                    app, admin))
            });

            Behavior.action("Confirm the new webhook subscription appears in the list", () -> {
                let list1 = TestSession.get("/admin/webhooks", app, admin);
                TestAssert.ok(list1);
                TestAssert.bodyContains("https://erp.example.com/hooks/orders", list1)
            });

            Behavior.action("Toggle and delete the webhook subscription", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/webhooks/1/toggle", Nil, app, admin));
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/webhooks/1/delete", Nil, app, admin))
            });

            Behavior.action("Reload webhooks and confirm the deleted subscription is removed", () -> {
                let list2 = TestSession.get("/admin/webhooks", app, admin);
                TestAssert.ok(list2);
                TestAssert.bodyNotContains("https://erp.example.com/hooks/orders", list2)
            })
        })

    /// Admin exports catalog products and customer records as CSV files.
    @Test
    pub def testAdminExportsProductsAndCustomersCsv(): Unit \ {IO, Assert} =
        E2EHarness.behavior("12 Analytics & Operations", "Admin", "12.03 Export catalog products and customer lifetime-spend profiles to CSV (builds on 02.03, 06.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Sign in as admin", () -> {
                TestAssert.status(303, E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin))
            });

            Behavior.action("Export products CSV and verify SKU and slug data", () -> {
                let prodCsv = TestSession.get("/admin/products/export.csv", app, admin);
                TestAssert.ok(prodCsv);
                TestAssert.bodyContains("AUD-DAC-01", prodCsv);
                TestAssert.bodyContains("pulse-usbc-dac-amp", prodCsv)
            });

            Behavior.action("Export customers CSV and verify email and lifetime spend columns", () -> {
                let custCsv = TestSession.get("/admin/customers/export.csv", app, admin);
                TestAssert.ok(custCsv);
                TestAssert.bodyContains("ada@example.com", custCsv);
                TestAssert.bodyContains("lifetime_spend_cents", custCsv)
            })
        })

    /// Admin runs bulk product status updates to archive selected catalog products.
    @Test
    pub def testAdminBulkArchivesProducts(): Unit \ {IO, Assert} =
        E2EHarness.behavior("02 Catalog & Inventory", "Admin", "02.14 Bulk-archive selected products from the catalog list (extends 02.03)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Sign in as admin and open the products list", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                TestAssert.ok(TestSession.get("/admin/products", app, admin))
            });

            Behavior.action("Submit a bulk archive update for product 2", () -> {
                let bulkRes = TestSession.postFormWithCsrf("/admin/products/bulk",
                    ("product_ids", "2") :: ("bulk_status", "archived") :: Nil,
                    app, admin);
                TestAssert.status(303, bulkRes)
            });

            Behavior.action("Reload products list and confirm the archive status banner", () -> {
                let prodsAfter = TestSession.get("/admin/products", app, admin);
                TestAssert.ok(prodsAfter);
                TestAssert.bodyContainsText("Updated 1 product(s) to 'archived'", prodsAfter)
            })
        })
}
