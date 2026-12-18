mod Tests.Api.BehaviorPortalAndOpenApi {
    use Assert.{assertEq, assertTrue}
    use Support.DbHarness
    use weft::Weft.Behavior
    use weft::Weft.BehaviorUi
    use weft::Weft.Request
    use weft::Weft.Response

    import java.io.{File => JFile}
    import java.lang.System

    /// Verifies the Living E2E Behavior Portal (/_behaviors, filters, Markdown, JSON) and Admin OpenAPI/Swagger UI (/_docs/swagger).
    @Test
    pub def testBehaviorPortalAndOpenApiDocsRenderForPmQaAndEngineering(): Unit \ {IO, Assert} =
        DbHarness.withTestEnv((_db, app) -> {
            let portalRes = app(Request.get("/_behaviors"));
            assertEq(expected = 200, Response.statusCode(portalRes));
            assertTrue(String.contains({substr = "Verified Behaviors"}, Response.body(portalRes)));

            let reportRes = app(Request.get("/_behaviors/report.json"));
            assertEq(expected = 200, Response.statusCode(reportRes));
            assertTrue(String.contains({substr = "\"behaviors\""}, Response.body(reportRes)));

            let mdRes = app(Request.get("/_behaviors/spec.md"));
            assertEq(expected = 200, Response.statusCode(mdRes));
            assertTrue(String.contains({substr = "# Weft Electronics"}, Response.body(mdRes)));

            let oaRes = app(Request.get("/_docs/openapi.json"));
            assertEq(expected = 200, Response.statusCode(oaRes));
            assertTrue(String.contains({substr = "/api/admin/v1/products"}, Response.body(oaRes)));

            let swaggerRes = app(Request.get("/_docs/swagger"));
            assertEq(expected = 200, Response.statusCode(swaggerRes));
            assertTrue(String.contains({substr = "/_docs/openapi.json"}, Response.body(swaggerRes)));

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
            let allHtml = Response.body(isolatedApp(Request.get("/_behaviors")));
            assertTrue(String.contains({substr = "beh-sidebar"}, allHtml));
            assertTrue(String.contains({substr = "2 / 2"}, allHtml));
            assertTrue(String.contains({substr = "Pure ✓ 3ms"}, allHtml));
            assertTrue(String.contains({substr = "Real ✓ 11ms"}, allHtml));
            assertTrue(String.contains({substr = "Story &amp; Verification (2 steps"}, allHtml));
            assertTrue(String.contains({substr = "Add 2 qualifying accessories to cart"}, allHtml));
            assertTrue(String.contains({substr = "What happened"}, allHtml));
            assertTrue(String.contains({substr = "Status is 403 Forbidden"}, allHtml));
            assertTrue(String.contains({substr = "/cart/add"}, allHtml));
            assertTrue(String.contains({substr = "product_id=1&amp;qty=2"}, allHtml));
            assertTrue(String.contains({substr = "BOGO Applied"}, allHtml));

            let filteredHtml = Response.body(isolatedApp(Request.get("/_behaviors?persona=Admin&q=acl")));
            assertTrue(String.contains({substr = "Restricted staff cannot open denied admin modules"}, filteredHtml));
            assertTrue(not String.contains({substr = "Buy-One-Get-One promo"}, filteredHtml));

            let isoMd = Response.body(isolatedApp(Request.get("/_behaviors/spec.md")));
            assertTrue(String.contains({substr = "POST /cart/add"}, isoMd));
            assertTrue(String.contains({substr = "Restricted staff cannot open denied admin modules"}, isoMd));

            let _ = (new JFile("${tmpDir}/test-shopper-applies-bogo-promo.json")).delete();
            let _ = (new JFile("${tmpDir}/test-admin-enforces-acl-permissions.json")).delete();
            let _ = (new JFile(tmpDir)).delete();
            ()
        })
}
