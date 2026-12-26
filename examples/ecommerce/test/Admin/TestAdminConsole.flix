mod Tests.Admin.Console {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.Request
    use weft::Weft.TestAssert
    use weft::Weft.TestSession
    use weft::Weft.Url

    // =========================================================================
    // Living E2E Behaviors: Weft.Admin Resource Console (`/admin/console`)
    // =========================================================================

    @Test
    pub def testAdminConsoleDashboardGlobalSearchAndCategoriesCrud(): Unit \ {IO, Assert} =
        E2EHarness.behavior(
            "13 Admin Access & Console",
            "Admin",
            "13.04 Use Admin Console dashboard, global search, categories CRUD, FK lookup, and CSV export (builds on 02.01)",
            (_ctx, app) -> region rc {
                let s = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
                Behavior.action("Sign in as admin and open /admin/console dashboard", () -> {
                    let _ = TestSession.submitLoginForm("/login", ("email", "admin@weftelectronics.com") :: ("password", "admin123") :: Nil, app, s);
                    let dash = TestSession.get("/admin/console", app, s);
                    TestAssert.ok(dash);
                    TestAssert.bodyContainsText("Weft Electronics Console", dash);
                    TestAssert.bodyContainsText("Net Revenue", dash);
                    TestAssert.bodyContainsText("Categories", dash);
                    TestAssert.bodyContainsText("Products", dash);
                    TestAssert.bodyContainsText("Orders", dash)
                });
                Behavior.action("Run Cmd+K global search across catalog resources", () -> {
                    let hit = TestSession.get("/admin/console/_search?q=Pulse", app, s);
                    TestAssert.ok(hit);
                    TestAssert.bodyContainsText("Pulse", hit)
                });
                Behavior.action("Create a category, verify FK lookup and CSV export, then delete it", () -> {
                    let _ = TestSession.get("/admin/console/categories/new", app, s);
                    let created = TestSession.postForm(
                        "/admin/console/categories",
                        ("slug", "studio-monitors") :: ("name", "Studio Monitors") :: ("description", "Nearfield reference monitors") :: Nil,
                        app, s
                    );
                    let detailLoc = TestAssert.redirectsPrefix("/admin/console/categories/", created);
                    let detail = TestSession.get(detailLoc, app, s);
                    TestAssert.ok(detail);
                    TestAssert.bodyContainsText("Studio Monitors", detail);

                    let lookup = TestSession.get("/admin/console/categories/_lookup?q=Studio&target=field-cat&results=field-cat-res", app, s);
                    TestAssert.ok(lookup);
                    TestAssert.bodyContainsText("Studio Monitors", lookup);

                    let csv = TestSession.get("/admin/console/categories/export.csv", app, s);
                    TestAssert.ok(csv);
                    TestAssert.bodyContainsText("Studio Monitors", csv);

                    let del = TestSession.postForm("${detailLoc}/delete", Nil, app, s);
                    TestAssert.redirectsTo("/admin/console/categories", del)
                })
            }
        )

    @Test
    pub def testAdminConsoleProductsFieldsetsAndHtmxVariantsInline(): Unit \ {IO, Assert} =
        E2EHarness.behavior(
            "13 Admin Access & Console",
            "Admin",
            "13.05 Filter products and manage product variants inline via HTMX in Admin Console (builds on 02.03, 13.04)",
            (_ctx, app) -> region rc {
                let s = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
                Behavior.action("Sign in and filter active products in Weft.Admin console", () -> {
                    let _ = TestSession.submitLoginForm("/login", ("email", "admin@weftelectronics.com") :: ("password", "admin123") :: Nil, app, s);
                    let listRes = TestSession.get("/admin/console/products?f_status=active", app, s);
                    TestAssert.ok(listRes);
                    TestAssert.bodyContainsText("Pulse", listRes)
                });
                Behavior.action("Open product #1 and add a variant inline via HTMX", () -> {
                    let prodPage = TestSession.get("/admin/console/products/1", app, s);
                    TestAssert.ok(prodPage);
                    TestAssert.bodyContainsText("Catalog Identity", prodPage);
                    TestAssert.bodyContainsText("Product Variants", prodPage);

                    let addReq = Request.post("/admin/console/products/1/inlines/variants")
                        |> Request.withBody(Url.encodeQuery(
                            ("title", "Titanium Edition") ::
                            ("sku", "CON-VAR-TI") ::
                            ("priceCents", "34900") ::
                            ("stock", "12") ::
                            ("weightGrams", "310") :: Nil
                        ))
                        |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                        |> Request.withHeader("HX-Request", "true");
                    let added = TestSession.send(addReq, app, s);
                    TestAssert.ok(added);
                    TestAssert.bodyContainsText("Titanium Edition", added);
                    TestAssert.bodyContainsText("CON-VAR-TI", added);
                    TestAssert.bodyContainsText("$349.00", added)
                })
            }
        )

    @Test
    pub def testAdminConsoleOrdersTypedRefundAndFulfillActionModals(): Unit \ {IO, Assert} =
        E2EHarness.behavior(
            "13 Admin Access & Console",
            "Admin",
            "13.06 Fulfill and refund orders via typed Admin Console action modals with activity log (builds on 10.04, 10.10, 13.04)",
            (_ctx, app) -> region rc {
                let shopper = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
                let admin = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
                let oid = Behavior.action("Place a paid member order so the console has a live order", () -> {
                    let _ = E2EHarness.login("ada@example.com", "tech123", app, shopper);
                    let chk = E2EHarness.placeQuickCardOrder("1", "1", "tok_visa_ok", "standard", "OR", app, shopper);
                    TestAssert.status(303, chk);
                    E2EHarness.extractOrderIdFromLocation(chk) |> Option.getWithDefault(1i64)
                });
                Behavior.action("Inspect order in /admin/console/orders and run Ship & Fulfill and Issue Refund modals", () -> {
                    let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                    let ordersRes = TestSession.get("/admin/console/orders?f_financial=paid", app, admin);
                    TestAssert.ok(ordersRes);
                    TestAssert.bodyContainsText("ada@example.com", ordersRes);

                    let orderDetail = TestSession.get("/admin/console/orders/${oid}", app, admin);
                    TestAssert.ok(orderDetail);
                    TestAssert.bodyContainsText("Order Totals", orderDetail);
                    TestAssert.bodyContainsText("Ship & Fulfill", orderDetail);
                    TestAssert.bodyContainsText("Issue Refund", orderDetail);

                    // Typed Fulfill action modal
                    let badFulfill = TestSession.postForm("/admin/console/orders/${oid}/actions/fulfill", ("carrier", "") :: ("trackingNumber", "") :: Nil, app, admin);
                    TestAssert.status(422, badFulfill);
                    let okFulfill = TestSession.postForm("/admin/console/orders/${oid}/actions/fulfill", ("carrier", "DHL") :: ("trackingNumber", "DHL-9988") :: Nil, app, admin);
                    TestAssert.redirectsTo("/admin/console/orders/${oid}", okFulfill);

                    // Typed Refund action modal
                    let refundModal = TestSession.get("/admin/console/orders/${oid}/actions/refund", app, admin);
                    TestAssert.ok(refundModal);
                    TestAssert.bodyContainsText("Issue Refund", refundModal);
                    let okRefund = TestSession.postForm("/admin/console/orders/${oid}/actions/refund", ("amountCents", "1500") :: ("reason", "Loyalty credit") :: Nil, app, admin);
                    TestAssert.redirectsTo("/admin/console/orders/${oid}", okRefund);

                    let refreshed = TestSession.get("/admin/console/orders/${oid}", app, admin);
                    TestAssert.ok(refreshed);
                    TestAssert.bodyContainsText("$15.00", refreshed);
                    TestAssert.bodyContainsText("partially_refunded", refreshed);

                    // Activity Log panel shows recorded console mutations
                    let actLog = TestSession.get("/admin/console/activity?q=console.order", app, admin);
                    TestAssert.ok(actLog);
                    TestAssert.bodyContainsText("console.order.refund", actLog)
                })
            }
        )

    @Test
    pub def testAdminConsoleEnforcesRoleAndAclPermissions(): Unit \ {IO, Assert} =
        E2EHarness.behavior(
            "13 Admin Access & Console",
            "Admin",
            "13.08 Enforce role and ACL permissions across /admin/console resources with 403 (validates 13.04, 13.07)",
            (_ctx, app) -> region rc {
                let customer = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
                let admin = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
                Behavior.action("Regular customer receives 403 Forbidden on /admin/console", () -> {
                    let _ = TestSession.submitLoginForm("/login", ("email", "ada@example.com") :: ("password", "tech123") :: Nil, app, customer);
                    TestAssert.status(403, TestSession.get("/admin/console", app, customer))
                });
                Behavior.action("Admin downgraded to catalog_manager can access /admin/console/products but receives 403 on /admin/console/orders", () -> {
                    let _ = TestSession.submitLoginForm("/login", ("email", "admin@weftelectronics.com") :: ("password", "admin123") :: Nil, app, admin);
                    let _ = TestSession.postForm("/admin/security/assign-role", ("user_id", "2") :: ("role_code", "catalog_manager") :: Nil, app, admin);
                    TestAssert.ok(TestSession.get("/admin/console/products", app, admin));
                    TestAssert.ok(TestSession.get("/admin/console/categories", app, admin));
                    TestAssert.status(403, TestSession.get("/admin/console/orders", app, admin))
                })
            }
        )

}
