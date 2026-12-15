mod TestSpecUi {
    use Assert.{assertEq, assertTrue}
    use Weft.App
    use Weft.Codec
    use Weft.ContractRouter
    use Weft.Endpoint
    use Weft.Json
    use Weft.Middleware
    use Weft.Response
    use Weft.Router
    use Weft.Spec
    use Weft.SpecUi
    use Weft.Status
    use Weft.TestAssert
    use Weft.TestClient
    use Weft.TestSession

    import java.io.File
    import java.lang.System
    import java.nio.charset.StandardCharsets
    import java.nio.file.Files

    enum CreateItem {
        case CreateItem({ name = String, priceCents = Int32 })
    }

    enum ItemView {
        case ItemView({ id = Int64, name = String, priceCents = Int32 })
    }

    def createItemCodec(): Codec[CreateItem] =
        Codec.obj("CreateItem", name -> price -> CreateItem.CreateItem({ name = name, priceCents = price }))
            |> Codec.objDescription("Input payload to create a catalog item")
            |> Codec.reqFieldDoc("name", "Display name", i -> { let CreateItem.CreateItem(r) = i; r#name }, Codec.nonEmptyString() |> Codec.maxLength(60))
            |> Codec.reqFieldDoc("price_cents", "Price in USD cents", i -> { let CreateItem.CreateItem(r) = i; r#priceCents }, Codec.int32() |> Codec.positiveInt)
            |> Codec.finish

    def itemViewCodec(): Codec[ItemView] =
        Codec.obj("ItemView", id -> name -> price -> ItemView.ItemView({ id = id, name = name, priceCents = price }))
            |> Codec.reqField("id",          i -> { let ItemView.ItemView(r) = i; r#id },         Codec.int64() |> Codec.positiveInt64)
            |> Codec.reqField("name",        i -> { let ItemView.ItemView(r) = i; r#name },       Codec.nonEmptyString())
            |> Codec.reqField("price_cents", i -> { let ItemView.ItemView(r) = i; r#priceCents }, Codec.int32() |> Codec.positiveInt)
            |> Codec.finish

    def createItemEp(): Endpoint[CreateItem, ItemView] =
        Endpoint.post("/api/items")
            |> Endpoint.summary("Create a catalog item")
            |> Endpoint.tag("Catalog")
            |> Endpoint.jsonBody(createItemCodec())
            |> Endpoint.jsonResponse(Status.created(), itemViewCodec())
            |> Endpoint.invariant("Price must be positive")

    @Test
    def testSpecUiJourneysFirstAndOpenApiExports(): Unit \ Assert = {
        let cr = ContractRouter.empty()
            |> ContractRouter.implement(createItemEp(), inp -> {
                let CreateItem.CreateItem(r) = inp;
                ItemView.ItemView({ id = 1i64, name = r#name, priceCents = r#priceCents })
            });

        let apiApp: App[{}] = ContractRouter.toApp(cr)
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;

        let runReport = () -> {
            let j1 = Spec.captureJourney("Catalog CRUD", "Creates a valid item", () -> {
                Spec.tag("smoke");
                region rc {
                    let sess = TestSession.make(rc);
                    let res = Spec.whenStep("POST /api/items with Espresso", sess, () -> {
                        let body = Json.obj(("name", Json.str("Espresso")) :: ("price_cents", Json.int(450)) :: Nil);
                        let r = TestSession.postJson("/api/items", body, apiApp, sess);
                        TestAssert.created(r);
                        r
                    });
                    Spec.thenStep("Returns persisted ItemView", sess, () -> {
                        TestAssert.bodyContains("Espresso", res);
                        TestAssert.bodyContains("450", res)
                    })
                }
            });
            Spec.report("Catalog Spec", "2.0.0", j1 :: Nil)
                |> Spec.withContractRouterCoverage(cr)
        };

        let portal = SpecUi.make("Catalog API", "2.0.0")
            |> SpecUi.withDescription("Living E2E specifications & OpenAPI contracts")
            |> SpecUi.withContractRouter(cr)
            |> SpecUi.withLiveRunner(runReport);

        let portalApp: App[{}] = Router.toApp(SpecUi.mountAt("/_specs", portal))
            |> Middleware.errorJson;

        // 1. Journeys-first landing page with Product/QA/Engineering perspectives & native SVG sequence diagram
        let home = TestClient.get("/_specs", portalApp);
        TestAssert.ok(home);
        TestAssert.bodyContains("Catalog API", home);
        TestAssert.bodyContains("1/1 journeys passing", home);
        TestAssert.bodyContains("100% route coverage", home);
        TestAssert.bodyContains("Creates a valid item", home);
        TestAssert.bodyContains("Business Guarantees", home);
        TestAssert.bodyContains("Price must be positive", home);
        TestAssert.bodyContains("seq-svg", home);
        TestAssert.bodyContains("data-role=\"product\"", home);
        TestAssert.bodyContains("data-role=\"qa\"", home);
        TestAssert.bodyContains("data-role=\"dev\"", home);
        TestAssert.bodyContains("/_specs/swagger", home);
        TestAssert.bodyNotContains("/_specs/endpoints", home);
        TestAssert.bodyNotContains("/_specs/schemas", home);

        // 2. OpenAPI 3.1 JSON + Swagger UI handle endpoints & schemas
        let oa = TestClient.get("/_specs/openapi.json", portalApp);
        TestAssert.ok(oa);
        TestAssert.bodyContains("\"openapi\":\"3.1.0\"", oa);
        TestAssert.bodyContains("/api/items", oa);
        TestAssert.bodyContains("CreateItem", oa);

        let swagger = TestClient.get("/_specs/swagger", portalApp);
        TestAssert.ok(swagger);
        TestAssert.bodyContains("/_specs/openapi.json", swagger);

        // 3. Machine-readable JSON report & Living Markdown export
        let repJson = TestClient.get("/_specs/report.json", portalApp);
        TestAssert.ok(repJson);
        TestAssert.bodyContains("\"coveragePercent\":100", repJson);

        let md = TestClient.get("/_specs/spec.md", portalApp);
        TestAssert.ok(md);
        TestAssert.bodyContains("# Catalog Spec (v2.0.0)", md);
        TestAssert.bodyContains("POST /api/items", md)
    }

    @Test
    def testSpecUiWriteHtmlStandaloneReport(): Unit \ {Assert, IO} = {
        let cr = ContractRouter.empty()
            |> ContractRouter.implement(createItemEp(), inp -> {
                let CreateItem.CreateItem(r) = inp;
                ItemView.ItemView({ id = 1i64, name = r#name, priceCents = r#priceCents })
            });
        let staticReport = Spec.report("Snapshot Spec", "1.0.0", Nil)
            |> Spec.withContractRouterCoverage(cr);

        let portal = SpecUi.make("Snapshot API", "1.0.0")
            |> SpecUi.withContractRouter(cr)
            |> SpecUi.withReport(staticReport);

        let tmpRoot = System.getProperty("java.io.tmpdir");
        let outFile = new File(tmpRoot, "weft-spec-ui-test-${System.nanoTime()}/spec-report.html");
        let outPath = outFile.getAbsolutePath();

        match SpecUi.writeHtml(outPath, portal) {
            case Err(msg) => Assert.fail("writeHtml failed: ${msg}")
            case Ok(()) =>
                let content = Files.readString(outFile.toPath(), StandardCharsets.UTF_8);
                assertTrue(String.contains({substr = "Snapshot API"}, content));
                assertTrue(String.contains({substr = "E2E TEST REPORT"}, content));
                assertTrue(String.contains({substr = "uncovered"}, content));
                // Standalone HTML omits live server-only export links
                assertEq(expected = false, String.contains({substr = "/_specs/openapi.json"}, content));
                let _ = outFile.delete();
                let parent = outFile.getParentFile();
                if (not Object.isNull(parent)) { let _ = parent.delete(); () } else ()
        }
    }

    @Test
    def testSpecUiScalesToHundredsOfSpecsWithCompactModeTriageAndLazyTraces(): Unit \ Assert = {
        let okApp: App[{}] = _ -> Response.ok("ok");
        let journeys = List.range(1, 11) |> List.flatMap(fIdx ->
            List.range(1, 21) |> List.map(sIdx -> {
                let isFailing = fIdx == 7 and sIdx == 13;
                Spec.captureJourney("Domain Area ${fIdx}", "Feature ${fIdx} journey ${sIdx}", () -> {
                    if (sIdx == 1) Spec.tag("smoke") else ();
                    if (fIdx == 7) Spec.tag("billing") else ();
                    region rc {
                        let sess = TestSession.make(rc);
                        Spec.step("GET /f/${fIdx}/s/${sIdx}", sess, () -> {
                            let r = TestSession.get("/f/${fIdx}/s/${sIdx}", okApp, sess);
                            if (isFailing) TestAssert.status(500, r) else TestAssert.ok(r)
                        })
                    }
                })
            })
        );

        let rep = Spec.report("Enterprise Spec Suite", "3.0.0", journeys);
        let portal = SpecUi.make("Enterprise Spec Suite", "3.0.0")
            |> SpecUi.withReport(rep);
        let app: App[{}] = Router.toApp(SpecUi.mountAt("/_specs", portal)) |> Middleware.errorJson;

        let res = TestClient.get("/_specs", app);
        TestAssert.ok(res);
        TestAssert.bodyContains("199/200 journeys passing", res);
        TestAssert.bodyContains("1 journey(s) require attention", res);
        TestAssert.bodyContains("id=\"toc-filter\"", res);
        TestAssert.bodyContains("Expand all", res);
        TestAssert.bodyContains("#smoke", res);
        TestAssert.bodyContains("#billing", res);
        TestAssert.bodyContains("class=\"trace-tpl\"", res);
        // Failing clause starts open automatically while passing clauses stay compact
        TestAssert.bodyContains("class=\"clause is-fail\" open", res);
        TestAssert.bodyContains("class=\"clause is-pass\" data-status=\"pass\"", res)
    }

}
