pub mod Specs.OrderLifecycleSpecs {
    use Shared.Domain
    use Shared.Schema
    use Specs.SpecSupport
    use Support.DbHarness
    use Support.Fixtures
    use weft::Weft.Db.Sqlite
    use weft::Weft.DbError
    use weft::Weft.Health
    use weft::Weft.Random
    use weft::Weft.Response
    use weft::Weft.Spec
    use weft::Weft.Spec.JourneyReport
    use weft::Weft.Spec.TransitionOutcome
    use weft::Weft.TestSession

    pub def runners(): List[Unit -> Result[String, JourneyReport] \ IO] =
        refundRestockPolicyTable ::
        orderFulfillmentLifecycleSpec ::
        orderFinancialLifecycleSpec ::
        accessControlAndAdminOpsSpec ::
        Nil

    def refundRestockPolicyTable(): Result[String, JourneyReport] \ IO =
        Ok(Spec.tableUnder(
            "Order Lifecycle, Fulfillments & Refunds",
            "Refund restock policy determines inventory delta: cancel & return restore units to stock; no_restock leaves stock untouched",
            "Refund Restock Policy Matrix",
            "Restock Type" :: "Line Qty" :: Nil,
            "Inventory Delta",
            Spec.row2("no_restock", 3, 0) ::
            Spec.row2("cancel",     3, 3) ::
            Spec.row2("return",     2, 2) ::
            Nil,
            match (rt, qty) -> Domain.restockDelta(rt, qty)
        ))

    def stepFulfillmentTransition(fromState: String, cmdStatus: String): TransitionOutcome[String] \ IO =
        match Sqlite.withInMemory(db -> {
            let _ = run { Schema.initAndSeed(1000) } with Sqlite.runWith(db) with DbError.runToResult with Random.runWithSecureRandom;
            let app = ShopApp.buildWithBaseUrl(Fixtures.testSecret(), 1000, Fixtures.testBaseUrl());
            let wired = DbHarness.wireTestApp(db, Health.makeDrainState(), Fixtures.defaultStaticAssets(), app);
            region rc {
                let targetOrderId =
                    if (fromState == "missing-order") 999i64
                    else {
                        let ada = TestSession.make(rc);
                        let _ = DbHarness.loginAs("ada@example.com", "coffee123", wired, ada);
                        let _ = TestSession.get("/", wired, ada);
                        let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "1") :: Nil, wired, ada);
                        let _ = TestSession.get("/checkout", wired, ada);
                        let _ = TestSession.postFormWithCsrf("/checkout",
                            ("shipping_name", "Ada") :: ("address", "12 Engine Way") :: ("city", "Portland") ::
                            ("region", "OR") :: ("postal_code", "97209") :: ("country", "United States") :: Nil, wired, ada);
                        let oid = DbHarness.latestOrderId(db);
                        if (fromState != "paid") {
                            let adminSetup = TestSession.make(rc);
                            let _ = DbHarness.loginAs("admin@weftroasters.com", "admin123", wired, adminSetup);
                            let _ = TestSession.get("/admin", wired, adminSetup);
                            let _ = TestSession.hxPostFormWithCsrf("/admin/orders/${oid}/status", ("status", fromState) :: Nil, wired, adminSetup);
                            ()
                        } else ();
                        oid
                    };
                let admin = TestSession.make(rc);
                let _ = DbHarness.loginAs("admin@weftroasters.com", "admin123", wired, admin);
                let _ = TestSession.get("/admin", wired, admin);
                let res = TestSession.hxPostFormWithCsrf("/admin/orders/${targetOrderId}/status", ("status", cmdStatus) :: Nil, wired, admin);
                let code = Response.statusCode(res);
                if (code == 200) TransitionOutcome.Transitioned(cmdStatus)
                else TransitionOutcome.Rejected("HTTP ${code}")
            }
        }) {
            case Ok(out) => out
            case Err(e)  => TransitionOutcome.Rejected(e)
        }

    def orderFulfillmentLifecycleSpec(): Result[String, JourneyReport] \ IO =
        Ok(Spec.transitionsUnder(
            "Order Lifecycle, Fulfillments & Refunds",
            "Merchant orders progress paid -> roasted -> shipped -> delivered; undeclared statuses (400) and unknown order IDs (404) are rejected",
            "Merchant Order Fulfillment State Machine",
            Spec.allowed("paid",            "roasted",   "roasted") ::
            Spec.allowed("roasted",         "shipped",   "shipped") ::
            Spec.allowed("shipped",         "delivered", "delivered") ::
            Spec.forbidden("paid",          "bogus",     "HTTP 400") ::
            Spec.forbidden("shipped",       "unknown",   "HTTP 400") ::
            Spec.forbidden("missing-order", "shipped",   "HTTP 404") ::
            Nil,
            (st, cmd) -> stepFulfillmentTransition(st, cmd)
        ))

    def orderFinancialLifecycleSpec(): Result[String, JourneyReport] \ IO =
        Ok(Spec.transitionsUnder(
            "Order Lifecycle, Fulfillments & Refunds",
            "Order financial state progresses paid -> partially_refunded -> refunded; refunds exceeding remaining balance or on refunded orders are rejected",
            "Order Financial Status State Machine",
            Spec.allowed("paid",               "refund $20 of $50", "partially_refunded") ::
            Spec.allowed("partially_refunded", "refund $30 of $30", "refunded") ::
            Spec.allowed("paid",               "refund $50 of $50", "refunded") ::
            Spec.forbidden("paid",             "refund $60 of $50", "Refund exceeds remaining refundable balance") ::
            Spec.forbidden("refunded",         "refund $10 of $0",  "Order is already fully refunded") ::
            Nil,
            (st, cmd) -> {
                let (alreadyRef, reqAmt) = match (st, cmd) {
                    case ("paid",               "refund $20 of $50") => (0i64,    2000i64)
                    case ("partially_refunded", "refund $30 of $30") => (2000i64, 3000i64)
                    case ("paid",               "refund $50 of $50") => (0i64,    5000i64)
                    case ("paid",               "refund $60 of $50") => (0i64,    6000i64)
                    case _                                           => (5000i64, 1000i64)
                };
                match Domain.nextFinancialStatus(5000i64, alreadyRef, reqAmt) {
                    case Ok(nextSt) => TransitionOutcome.Transitioned(nextSt)
                    case Err(msg)   => TransitionOutcome.Rejected(msg)
                }
            }
        ))

    def accessControlAndAdminOpsSpec(): Result[String, JourneyReport] \ IO =
        SpecSupport.runShopJourney(
            "Order Lifecycle, Fulfillments & Refunds",
            "CSRF tokens guard mutations, customers cannot view other customers' orders or /admin, admin can adjust stock, ship orders, and export accounting/catalog CSVs",
            "CSRF, Cross-Customer Isolation, Admin Role Guard, CSV Exports & Shipment Notification",
            (db, app) -> {
                Spec.tag("security");
                Spec.tag("admin");
                region rc {
                    let anon = TestSession.make(rc);
                    Spec.whenStep("Anonymous visitor hits CSRF 403 on forged cart POST and 303 -> /login on /admin", anon, () -> {
                        let _ = TestSession.get("/", app, anon);
                        Spec.expectStatus("Forged POST /cart/items without CSRF", 403, TestSession.postForm("/cart/items", ("variant_id", "1") :: ("quantity", "1") :: Nil, app, anon));
                        Spec.expectStatus("Anonymous GET /admin redirect", 303, TestSession.get("/admin", app, anon))
                    });

                    let ada = TestSession.make(rc);
                    Spec.givenStep("Ada is denied /admin (403) and places order #1", ada, () -> {
                        let _ = DbHarness.loginAs("ada@example.com", "coffee123", app, ada);
                        Spec.expectStatus("Customer GET /admin role guard", 403, TestSession.get("/admin", app, ada));
                        let _ = TestSession.get("/", app, ada);
                        Spec.expectStatus("Customer POST /admin/products/1/stock", 403, TestSession.hxPostFormWithCsrf("/admin/products/1/stock", ("stock", "99") :: Nil, app, ada));
                        Spec.expectStatus("Customer POST /admin/orders/1/status", 403, TestSession.hxPostFormWithCsrf("/admin/orders/1/status", ("status", "shipped") :: Nil, app, ada));

                        let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "1") :: Nil, app, ada);
                        let _ = TestSession.get("/checkout", app, ada);
                        Spec.expectStatus("Ada order creation", 303, TestSession.postFormWithCsrf("/checkout",
                            ("shipping_name", "Ada Lovelace") :: ("address", "12 Engine Way") ::
                            ("city", "Portland") :: ("region", "OR") :: ("postal_code", "97209") :: ("country", "United States") :: Nil, app, ada))
                    });

                    let _ = DbHarness.drainJobs(db);
                    let orderId = DbHarness.latestOrderId(db);

                    let grace = TestSession.make(rc);
                    Spec.whenStep("Another customer (Grace) attempting to read Ada's order receives 403 Forbidden", grace, () -> {
                        let _ = TestSession.get("/register", app, grace);
                        let _ = TestSession.postFormWithCsrf("/register",
                            ("name", "Grace Hopper") :: ("email", "grace@example.com") :: ("password", "compiler42") :: Nil, app, grace);
                        Spec.expectStatus("Cross-customer GET /orders/:id isolation", 403, TestSession.get("/orders/${orderId}", app, grace))
                    });

                    let admin = TestSession.make(rc);
                    Spec.whenStep("Admin rejects invalid status (400) & missing order (404), adjusts stock, exports CSVs, and ships order", admin, () -> {
                        let _ = DbHarness.loginAs("admin@weftroasters.com", "admin123", app, admin);
                        Spec.expectStatus("Admin GET /admin dashboard", 200, TestSession.get("/admin", app, admin));
                        Spec.expectStatus("Admin GET /admin/products/export.csv", 200, TestSession.get("/admin/products/export.csv", app, admin));
                        Spec.expectStatus("Admin GET /admin/orders/export.csv", 200, TestSession.get("/admin/orders/export.csv", app, admin));
                        Spec.expectStatus("Undeclared status rejected", 400, TestSession.hxPostFormWithCsrf("/admin/orders/${orderId}/status", ("status", "bogus") :: Nil, app, admin));
                        Spec.expectStatus("Unknown order ID rejected", 404, TestSession.hxPostFormWithCsrf("/admin/orders/999/status", ("status", "shipped") :: Nil, app, admin));
                        Spec.expectStatus("Admin stock update", 200, TestSession.hxPostFormWithCsrf("/admin/products/1/stock", ("stock", "42") :: Nil, app, admin));
                        Spec.expectStatus("Transition order to shipped", 200, TestSession.hxPostFormWithCsrf("/admin/orders/${orderId}/status", ("status", "shipped") :: Nil, app, admin))
                    });

                    Spec.check("Warehouse stock equals 42 and shipment notification email delivered to Ada", () -> {
                        Spec.expectEq("Updated SQLite stock for Variant #1", 42, DbHarness.variantStock(db, 1i64));
                        Spec.expectEq("Shipment notification emails sent", 1, List.length(DbHarness.drainJobs(db)))
                    })
                }
            }
        )

}
