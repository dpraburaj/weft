mod Tests.Api.BehaviorPortalAndOpenApi {
    use Support.DbHarness
    use weft::Weft.Behavior
    use weft::Weft.BehaviorUi
    use weft::Weft.Request
    use weft::Weft.TestAssert

    import java.io.{File => JFile}
    import java.lang.System

    /// Verifies that the Admin OpenAPI JSON schema (/_docs/openapi.json) and Swagger UI (/_docs/swagger) render cleanly.
    @Test
    pub def testOpenApiJsonAndSwaggerUiRenderAdminContracts(): Unit \ {IO, Assert} =
        DbHarness.withTestEnv((_db, app) -> {
            let oaRes = app(Request.get("/_docs/openapi.json"));
            TestAssert.ok(oaRes);
            TestAssert.bodyContains("/api/admin/v1/products", oaRes);

            let swaggerRes = app(Request.get("/_docs/swagger"));
            TestAssert.ok(swaggerRes);
            TestAssert.bodyContains("/_docs/openapi.json", swaggerRes)
        })

    /// Verifies the Living E2E Behavior Portal (/_behaviors, filters, Markdown, JSON) renders for PM, QA, and Engineering.
    @Test
    pub def testBehaviorPortalRendersFiltersAndExportsMarkdownSpec(): Unit \ {IO, Assert} =
        DbHarness.withTestEnv((_db, app) -> {
            let portalRes = app(Request.get("/_behaviors"));
            TestAssert.ok(portalRes);
            TestAssert.bodyContains("Verified Behaviors", portalRes);

            let reportRes = app(Request.get("/_behaviors/report.json"));
            TestAssert.ok(reportRes);
            TestAssert.bodyContains("\"behaviors\"", reportRes);

            let mdRes = app(Request.get("/_behaviors/spec.md"));
            TestAssert.ok(mdRes);
            TestAssert.bodyContains("# Weft Electronics", mdRes);

            let tmpDir = "${System.getProperty("java.io.tmpdir")}/weft-behaviors-test-${System.nanoTime()}";
            let rec1 = {
                id = "test-shopper-applies-bogo-promo",
                area = "Cart, Pricing & Promotions",
                persona = "Shopper",
                title = "Shopper automatically gets a free item on Buy-One-Get-One promo",
                pureRan = true, purePassed = true, pureMs = 3i64,
                realRan = true, realPassed = true, realMs = 11i64,
                steps =
                    { stage = "Add 2 qualifying accessories to cart", method = "POST", path = "/cart/add", status = 303, durationMs = 2i64, reqBody = "product_id=1&qty=2", resContentType = "text/plain", resLocation = "/cart", resBody = "", assertions = "Redirects to /cart" :: Nil } ::
                    { stage = "Review cart with automatic BOGO discount", method = "GET", path = "/cart", status = 200, durationMs = 4i64, reqBody = "", resContentType = "text/html", resLocation = "", resBody = "<div>BOGO Applied</div>", assertions = "Response contains \"BOGO Applied\"" :: Nil } :: Nil,
                updatedAtMs = 1700000000000i64
            };
            let rec2 = {
                id = "test-admin-enforces-acl-permissions",
                area = "Admin Security, Ops & REST API",
                persona = "Admin",
                title = "Restricted staff cannot open denied admin modules",
                pureRan = true, purePassed = true, pureMs = 2i64,
                realRan = true, realPassed = true, realMs = 9i64,
                steps = { stage = "", method = "GET", path = "/admin/system", status = 403, durationMs = 1i64, reqBody = "", resContentType = "text/html", resLocation = "", resBody = "Forbidden", assertions = "Status is 403 Forbidden" :: Nil } :: Nil,
                updatedAtMs = 1700000000000i64
            };
            Behavior.writeBehavior(tmpDir, rec1);
            Behavior.writeBehavior(tmpDir, rec2);

            let isoUi = LiveServer.behaviorPortalUi() |> BehaviorUi.withBehaviorsDir(tmpDir);
            let isolatedApp = BehaviorUi.serve(isoUi, app);

            let allRes = isolatedApp(Request.get("/_behaviors"));
            TestAssert.ok(allRes);
            TestAssert.bodyContains("beh-sidebar", allRes);
            TestAssert.bodyContains("2 / 2", allRes);
            TestAssert.bodyContains("Pure ✓ 3ms", allRes);
            TestAssert.bodyContains("Real ✓ 11ms", allRes);
            TestAssert.bodyContains("Story &amp; Verification (2 steps", allRes);
            TestAssert.bodyContains("Add 2 qualifying accessories to cart", allRes);
            TestAssert.bodyContains("What happened", allRes);
            TestAssert.bodyContains("Open admin page (/admin/system)", allRes);
            TestAssert.bodyContains("Status is 403 Forbidden", allRes);
            TestAssert.bodyContains("/cart/add", allRes);
            TestAssert.bodyContains("product_id=1&amp;qty=2", allRes);
            TestAssert.bodyContains("BOGO Applied", allRes);

            let filteredRes = isolatedApp(Request.get("/_behaviors?persona=Admin&q=acl"));
            TestAssert.ok(filteredRes);
            TestAssert.bodyContains("Restricted staff cannot open denied admin modules", filteredRes);
            TestAssert.bodyNotContains("Buy-One-Get-One promo", filteredRes);

            let isoMdRes = isolatedApp(Request.get("/_behaviors/spec.md"));
            TestAssert.ok(isoMdRes);
            TestAssert.bodyContains("POST /cart/add", isoMdRes);
            TestAssert.bodyContains("Restricted staff cannot open denied admin modules", isoMdRes);

            let _ = (new JFile("${tmpDir}/test-shopper-applies-bogo-promo.json")).delete();
            let _ = (new JFile("${tmpDir}/test-admin-enforces-acl-permissions.json")).delete();
            let _ = (new JFile(tmpDir)).delete();
            ()
        })
}
