mod Tests.Api.BehaviorPortalAndOpenApi {
    use Support.DbHarness
    use weft::Weft.Behavior
    use weft::Weft.BehaviorUi
    use weft::Weft.Request
    use weft::Weft.Response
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
            let recLaterPhase = {
                id = "02-catalog-inventory-02-01-create-category",
                area = "02 Catalog & Inventory",
                persona = "Admin",
                title = "02.01 Create a top-level product category (builds on 01.01)",
                pureRan = true, purePassed = true, pureMs = 2i64,
                realRan = true, realPassed = true, realMs = 9i64,
                steps = { stage = "", method = "GET", path = "/admin/system", status = 403, durationMs = 1i64, reqBody = "", resContentType = "text/html", resLocation = "", resBody = "Forbidden", assertions = "Status is 403 Forbidden" :: Nil } :: Nil,
                updatedAtMs = 1700000000000i64
            };
            let recFirstPhaseSecond = {
                id = "01-store-launch-setup-01-02-customize-branding",
                area = "01 Store Launch & Setup",
                persona = "Shopper",
                title = "01.02 Customize store branding live on storefront (builds on 01.01)",
                pureRan = true, purePassed = true, pureMs = 3i64,
                realRan = true, realPassed = true, realMs = 11i64,
                steps =
                    { stage = "Add 2 qualifying accessories to cart", method = "POST", path = "/cart/add", status = 303, durationMs = 2i64, reqBody = "product_id=1&qty=2", resContentType = "text/plain", resLocation = "/cart", resBody = "", assertions = "Redirects to /cart" :: Nil } ::
                    { stage = "Review cart with automatic BOGO discount", method = "GET", path = "/cart", status = 200, durationMs = 4i64, reqBody = "", resContentType = "text/html", resLocation = "", resBody = "<div>BOGO Applied</div>", assertions = "Response contains \"BOGO Applied\"" :: Nil } :: Nil,
                updatedAtMs = 1700000000000i64
            };
            let recFirstPhaseFirst = {
                id = "01-store-launch-setup-01-01-initialize-store",
                area = "01 Store Launch & Setup",
                persona = "Admin",
                title = "01.01 Initialize a blank store via the setup wizard",
                pureRan = true, purePassed = true, pureMs = 2i64,
                realRan = true, realPassed = true, realMs = 8i64,
                steps = { stage = "Complete setup wizard", method = "POST", path = "/setup", status = 303, durationMs = 2i64, reqBody = "", resContentType = "text/plain", resLocation = "/admin", resBody = "", assertions = "Redirects to /admin" :: Nil } :: Nil,
                updatedAtMs = 1700000000000i64
            };
            // Write deliberately out of order to verify deterministic hierarchical sorting
            Behavior.writeBehavior(tmpDir, recLaterPhase);
            Behavior.writeBehavior(tmpDir, recFirstPhaseSecond);
            Behavior.writeBehavior(tmpDir, recFirstPhaseFirst);

            let isoUi = LiveServer.behaviorPortalUi() |> BehaviorUi.withBehaviorsDir(tmpDir);
            let isolatedApp = BehaviorUi.serve(isoUi, app);

            let assertOrdered = (label: String, body: String, a: String, b: String) -> {
                match (String.indexOf({substr = a}, body), String.indexOf({substr = b}, body)) {
                    case (Some(ia), Some(ib)) =>
                        if (ia < ib) ()
                        else Assert.fail("${label}: expected '${a}' before '${b}', got indices ${ia} vs ${ib}")
                    case _ =>
                        Assert.fail("${label}: expected both '${a}' and '${b}' in response body")
                }
            };

            let allRes = isolatedApp(Request.get("/_behaviors"));
            TestAssert.ok(allRes);
            TestAssert.bodyContains("beh-sidebar", allRes);
            TestAssert.bodyContains("3 / 3", allRes);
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

            let allBody = Response.body(allRes);
            assertOrdered("portal sidebar phases", allBody, "01 Store Launch &amp; Setup", "02 Catalog &amp; Inventory");
            assertOrdered("portal phase 01 items", allBody, "01.01 Initialize a blank store", "01.02 Customize store branding");
            assertOrdered("portal phase 01 before 02", allBody, "01.02 Customize store branding", "02.01 Create a top-level product category");

            let filteredRes = isolatedApp(Request.get("/_behaviors?persona=Admin"));
            TestAssert.ok(filteredRes);
            let filteredBody = Response.body(filteredRes);
            assertOrdered("filtered persona order", filteredBody, "01.01 Initialize a blank store", "02.01 Create a top-level product category");
            TestAssert.bodyNotContains("01.02 Customize store branding", filteredRes);

            let searchRes = isolatedApp(Request.get("/_behaviors?q=01.01"));
            TestAssert.ok(searchRes);
            TestAssert.bodyContains("01.01 Initialize a blank store", searchRes);
            TestAssert.bodyContains("01.02 Customize store branding", searchRes);
            TestAssert.bodyContains("02.01 Create a top-level product category", searchRes);

            let isoMdRes = isolatedApp(Request.get("/_behaviors/spec.md"));
            TestAssert.ok(isoMdRes);
            TestAssert.bodyContains("POST /cart/add", isoMdRes);
            let isoMdBody = Response.body(isoMdRes);
            assertOrdered("markdown phase order", isoMdBody, "## 01 Store Launch", "## 02 Catalog");
            assertOrdered("markdown item order", isoMdBody, "### 01.01 Initialize a blank store", "### 01.02 Customize store branding");
            assertOrdered("markdown cross-phase order", isoMdBody, "### 01.02 Customize store branding", "### 02.01 Create a top-level product category");

            let isoJsonRes = isolatedApp(Request.get("/_behaviors/report.json"));
            TestAssert.ok(isoJsonRes);
            let isoJsonBody = Response.body(isoJsonRes);
            assertOrdered("json item order", isoJsonBody, "01.01 Initialize a blank store", "01.02 Customize store branding");
            assertOrdered("json cross-phase order", isoJsonBody, "01.02 Customize store branding", "02.01 Create a top-level product category");

            let _ = (new JFile("${tmpDir}/02-catalog-inventory-02-01-create-category.json")).delete();
            let _ = (new JFile("${tmpDir}/01-store-launch-setup-01-02-customize-branding.json")).delete();
            let _ = (new JFile("${tmpDir}/01-store-launch-setup-01-01-initialize-store.json")).delete();
            let _ = (new JFile(tmpDir)).delete();
            ()
        })
}
