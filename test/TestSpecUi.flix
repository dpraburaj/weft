mod TestSpecUi {
    use Assert.assertTrue
    use Weft.App
    use Weft.Codec
    use Weft.ContractRouter
    use Weft.Endpoint
    use Weft.Middleware
    use Weft.Router
    use Weft.Spec
    use Weft.SpecTrace
    use Weft.SpecUi
    use Weft.Status
    use Weft.TestAssert
    use Weft.TestClient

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
    def testSpecUiScenariosFirstAndOpenApiExports(): Unit \ Assert = {
        let cr = ContractRouter.empty()
            |> ContractRouter.implement(createItemEp(), inp -> {
                let CreateItem.CreateItem(r) = inp;
                SpecTrace.record("Catalog", "insert", "name=${r#name}");
                ItemView.ItemView({ id = 1i64, name = r#name, priceCents = r#priceCents })
            });

        let apiApp = ContractRouter.toApp(cr)
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;

        let specSuite = Spec.suite("Catalog Spec",
            Spec.featureScenarios("Catalog CRUD",
                Spec.scenario("Creates a valid item", () -> {
                    let _ = Spec.whenCall(createItemEp(), CreateItem.CreateItem({ name = "Espresso", priceCents = 450 }));
                    Spec.thenStatus(201);
                    Spec.thenResponseMatches(createItemEp());
                    Spec.thenEffect("Catalog", "insert")
                }) :: Nil
            ) :: Nil
        )
            |> Spec.withVersion("2.0.0")
            |> Spec.withContractRouter(cr);

        let portal = SpecUi.make("Catalog API", "2.0.0")
            |> SpecUi.withDescription("Living behavioral specs & OpenAPI contracts")
            |> SpecUi.withContractRouter(cr)
            |> SpecUi.withLiveRunner(() -> Spec.execute(apiApp, specSuite));

        let portalApp: App[{}] = Router.toApp(SpecUi.mountAt("/_specs", portal))
            |> Middleware.errorJson;

        // 1. Scenarios-first landing page with Product/QA/Engineering perspectives & native SVG sequence diagram
        let home = TestClient.get("/_specs", portalApp);
        TestAssert.ok(home);
        TestAssert.bodyContains("Catalog API", home);
        TestAssert.bodyContains("1/1 scenarios passing", home);
        TestAssert.bodyContains("100% route coverage", home);
        TestAssert.bodyContains("Creates a valid item", home);
        TestAssert.bodyContains("Business Guarantees", home);
        TestAssert.bodyContains("Price must be positive", home);
        TestAssert.bodyContains("Catalog.insert", home);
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
        TestAssert.bodyContains("App->>Catalog: insert", md)
    }

    @Test
    def testSpecUiStaticReportSnapshotMode(): Unit \ Assert = {
        let cr = ContractRouter.empty()
            |> ContractRouter.implement(createItemEp(), inp -> {
                let CreateItem.CreateItem(r) = inp;
                ItemView.ItemView({ id = 1i64, name = r#name, priceCents = r#priceCents })
            });
        let apiApp = ContractRouter.toApp(cr)
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;
        let specSuite = Spec.suite("Snapshot Spec", Nil) |> Spec.withContractRouter(cr);
        let staticReport = Spec.execute(apiApp, specSuite);

        let portal = SpecUi.make("Snapshot API", "1.0.0")
            |> SpecUi.withContractRouter(cr)
            |> SpecUi.withReport(staticReport);

        let app: App[{}] = Router.toApp(SpecUi.mountAt("/specs", portal)) |> Middleware.errorJson;
        let res = TestClient.get("/specs", app);
        TestAssert.ok(res);
        TestAssert.bodyContains("Snapshot", res);
        TestAssert.bodyContains("uncovered", res)
    }

}
