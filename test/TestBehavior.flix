mod TestBehavior {
    use Assert.assertEq
    use Assert.assertTrue
    use Weft.App
    use Weft.Behavior
    use Weft.BehaviorUi
    use Weft.Endpoint
    use Weft.Json
    use Weft.Middleware
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Status
    use Weft.TestSession

    import java.io.{File => JFile}
    import java.lang.System

    def cleanupDir(dir: String): Unit \ IO = {
        let d = new JFile(dir);
        let files = d.listFiles();
        if (not Object.isNull(files)) {
            Array.forEach(f -> { let _ = f.delete(); () }, files)
        } else ();
        let _ = d.delete();
        ()
    }

    @Test
    def testSlugifyAndJsonRoundTrip(): Unit \ Assert = {
        assertEq(expected = "checkout-guest-places-order", Behavior.slugify("Checkout: Guest Places Order!"));
        let rec = {
            id          = "checkout-guest-places-order",
            area        = "Checkout",
            persona     = "Guest",
            title       = "Guest places order",
            pureRan     = true,
            purePassed  = true,
            pureMs      = 4i64,
            realRan     = true,
            realPassed  = true,
            realMs      = 12i64,
            steps       = {
                method = "POST", path = "/checkout", status = 303, durationMs = 5i64,
                reqBody = "email=ada@example.com", resContentType = "text/plain",
                resLocation = "/orders/1", resBody = ""
            } :: Nil,
            updatedAtMs = 1700000000000i64
        };
        let encoded = Json.encode(Behavior.recordToJson(rec));
        match Json.parse(encoded) {
            case Err(msg) => Assert.fail("Failed to parse encoded record: ${msg}")
            case Ok(j) =>
                match Behavior.recordFromJson(j) {
                    case None => Assert.fail("recordFromJson returned None")
                    case Some(decoded) =>
                        assertEq(expected = rec#id, decoded#id);
                        assertEq(expected = rec#area, decoded#area);
                        assertEq(expected = rec#persona, decoded#persona);
                        assertEq(expected = rec#title, decoded#title);
                        assertEq(expected = true, decoded#purePassed);
                        assertEq(expected = true, decoded#realPassed);
                        assertEq(expected = 1, List.length(decoded#steps));
                        match decoded#steps {
                            case st :: Nil =>
                                assertEq(expected = "email=ada@example.com", st#reqBody);
                                assertEq(expected = "/orders/1", st#resLocation)
                            case _ => Assert.fail("Expected 1 step")
                        }
                }
        }
    }

    @Test
    def testRecordDualAndBehaviorPortalServeEndToEnd(): Unit \ {IO, Assert} = {
        let tmpDir = "${System.getProperty("java.io.tmpdir")}/weft-behavior-unit-${System.nanoTime()}";

        let ep = Endpoint.get("/api/ping")
            |> Endpoint.summary("Health ping")
            |> Endpoint.tag("System");
        let router: Router[{}] = Router.empty()
            |> Router.get("/api/ping", () -> Response.text("pong"))
            |> Router.post("/api/items", () -> Response.withStatus(Status.created(), Response.text("created")));
        let innerApp: App[{}] = Router.toApp(router) |> Middleware.errorJson;
        let ioApp: App[IO] = req -> innerApp(req);

        Behavior.recordDualInDir(
            tmpDir,
            "System Health",
            "API Client",
            "Client pings health endpoint and creates item",
            f -> f(ioApp),
            f -> f(ioApp),
            app -> region rc {
                let sess = TestSession.make(rc);
                let r1 = TestSession.get("/api/ping", app, sess);
                assertEq(expected = 200, Response.statusCode(r1));
                let r2 = TestSession.postJson("/api/items", Json.obj(("sku", Json.str("ETH-01")) :: Nil), app, sess);
                assertEq(expected = 201, Response.statusCode(r2))
            }
        );

        Behavior.recordInDir(
            tmpDir,
            false,
            "Admin Ops",
            "Admin",
            "Admin checks system ping",
            ioApp,
            app -> region rc {
                let sess = TestSession.make(rc);
                let r = TestSession.get("/api/ping", app, sess);
                assertEq(expected = 200, Response.statusCode(r))
            }
        );

        let loaded = Behavior.loadAll(tmpDir);
        assertEq(expected = 2, List.length(loaded));

        let ui = BehaviorUi.make("Demo Service", "1.0.0")
            |> BehaviorUi.withBehaviorsDir(tmpDir)
            |> BehaviorUi.withEndpoints(Endpoint.meta(ep) :: Nil)
            |> BehaviorUi.withNavLink("Home", "/");
        let served = BehaviorUi.serve(ui, innerApp);

        // 1. Portal HTML (Admin-style left sidebar + toggleable request/response payloads)
        let portalRes = served(Request.get("/_behaviors"));
        assertEq(expected = 200, Response.statusCode(portalRes));
        let html = Response.body(portalRes);
        assertTrue(String.contains({substr = "beh-sidebar"}, html));
        assertTrue(String.contains({substr = "2 / 2"}, html));
        assertTrue(String.contains({substr = "Client pings health endpoint and creates item"}, html));
        assertTrue(String.contains({substr = "Verified User Journey (2 HTTP steps)"}, html));
        assertTrue(String.contains({substr = "/api/items"}, html));
        assertTrue(String.contains({substr = "payload-details"}, html));
        assertTrue(String.contains({substr = "ETH-01"}, html));
        assertTrue(String.contains({substr = "created"}, html));

        // 2. Filtering by persona & query
        let filteredHtml = Response.body(served(Request.get("/_behaviors?persona=Admin&q=ping")));
        assertTrue(String.contains({substr = "Admin checks system ping"}, filteredHtml));
        assertTrue(not String.contains({substr = "creates item"}, filteredHtml));

        // 3. JSON report & Markdown spec
        let jsonRes = served(Request.get("/_behaviors/report.json"));
        assertEq(expected = 200, Response.statusCode(jsonRes));
        assertTrue(String.contains({substr = "\"passing\":2"}, Response.body(jsonRes)));

        let mdRes = served(Request.get("/_behaviors/spec.md"));
        assertEq(expected = 200, Response.statusCode(mdRes));
        assertTrue(String.contains({substr = "POST /api/items"}, Response.body(mdRes)));

        // 4. OpenAPI & Swagger UI
        let oaRes = served(Request.get("/_docs/openapi.json"));
        assertEq(expected = 200, Response.statusCode(oaRes));
        assertTrue(String.contains({substr = "/api/ping"}, Response.body(oaRes)));

        let swRes = served(Request.get("/_docs/swagger"));
        assertEq(expected = 200, Response.statusCode(swRes));
        assertTrue(String.contains({substr = "/_docs/openapi.json"}, Response.body(swRes)));

        // 5. Passthrough to inner app
        let passRes = served(Request.get("/api/ping"));
        assertEq(expected = 200, Response.statusCode(passRes));
        assertEq(expected = "pong", Response.body(passRes));

        cleanupDir(tmpDir)
    }
}
