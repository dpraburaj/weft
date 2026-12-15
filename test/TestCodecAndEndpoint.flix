mod TestCodecAndEndpoint {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Weft.App
    use Weft.Auth
    use Weft.Codec
    use Weft.ContractRouter
    use Weft.Endpoint
    use Weft.HtmlDoc
    use Weft.Json
    use Weft.Method
    use Weft.Middleware
    use Weft.OpenApi
    use Weft.Principal
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Status
    use Weft.TestAssert
    use Weft.ValidationErrors
    use Weft.View

    enum CreateOrderInput {
        case CreateOrderInput({
            email = String,
            qty   = Int32,
            tier  = String,
            note  = Option[String]
        })
    }

    instance Eq[CreateOrderInput] {
        pub def eq(a: CreateOrderInput, b: CreateOrderInput): Bool = {
            let CreateOrderInput.CreateOrderInput(x) = a;
            let CreateOrderInput.CreateOrderInput(y) = b;
            x#email == y#email and x#qty == y#qty and x#tier == y#tier and x#note == y#note
        }
    }

    instance ToString[CreateOrderInput] {
        pub def toString(a: CreateOrderInput): String =
            Codec.encodeString(createOrderCodec(), a)
    }

    enum OrderView {
        case OrderView({
            id    = Int64,
            email = String,
            qty   = Int32,
            tier  = String
        })
    }

    instance Eq[OrderView] {
        pub def eq(a: OrderView, b: OrderView): Bool = {
            let OrderView.OrderView(x) = a;
            let OrderView.OrderView(y) = b;
            x#id == y#id and x#email == y#email and x#qty == y#qty and x#tier == y#tier
        }
    }

    instance ToString[OrderView] {
        pub def toString(a: OrderView): String =
            Codec.encodeString(orderViewCodec(), a)
    }

    def createOrderCodec(): Codec[CreateOrderInput] =
        Codec.obj(
            "CreateOrderInput",
            email -> qty -> tier -> note -> CreateOrderInput.CreateOrderInput({
                email = email,
                qty   = qty,
                tier  = tier,
                note  = note
            })
        )
            |> Codec.objDescription("Payload to place a new coffee order")
            |> Codec.reqFieldDoc("email", "Customer email", o -> { let CreateOrderInput.CreateOrderInput(r) = o; r#email }, Codec.email())
            |> Codec.reqFieldDoc("qty", "Bag count (1..20)", o -> { let CreateOrderInput.CreateOrderInput(r) = o; r#qty }, Codec.int32() |> Codec.minInt(1) |> Codec.maxInt(20))
            |> Codec.reqField("tier", o -> { let CreateOrderInput.CreateOrderInput(r) = o; r#tier }, Codec.oneOf("standard" :: "express" :: Nil))
            |> Codec.optField("note", o -> { let CreateOrderInput.CreateOrderInput(r) = o; r#note }, Codec.string() |> Codec.maxLength(100))
            |> Codec.finish

    def orderViewCodec(): Codec[OrderView] =
        Codec.obj(
            "OrderView",
            id -> email -> qty -> tier -> OrderView.OrderView({
                id    = id,
                email = email,
                qty   = qty,
                tier  = tier
            })
        )
            |> Codec.reqField("id",    o -> { let OrderView.OrderView(r) = o; r#id },    Codec.int64() |> Codec.positiveInt64)
            |> Codec.reqField("email", o -> { let OrderView.OrderView(r) = o; r#email }, Codec.email())
            |> Codec.reqField("qty",   o -> { let OrderView.OrderView(r) = o; r#qty },   Codec.int32() |> Codec.positiveInt)
            |> Codec.reqField("tier",  o -> { let OrderView.OrderView(r) = o; r#tier },  Codec.oneOf("standard" :: "express" :: Nil))
            |> Codec.finish

    def createOrderEndpoint(): Endpoint[CreateOrderInput, OrderView] =
        Endpoint.post("/orders")
            |> Endpoint.summary("Create an order")
            |> Endpoint.description("Validates and persists a new customer order")
            |> Endpoint.tag("Orders")
            |> Endpoint.bearerAuth
            |> Endpoint.jsonBody(createOrderCodec())
            |> Endpoint.jsonResponse(Status.created(), orderViewCodec())
            |> Endpoint.errorResponse(Status.conflict(), "Duplicate order")
            |> Endpoint.invariant("Quantity must be between 1 and 20")

    def getOrderEndpoint(): Endpoint[Unit, OrderView] =
        Endpoint.get("/orders/:id")
            |> Endpoint.summary("Fetch an order by ID")
            |> Endpoint.tag("Orders")
            |> Endpoint.pathParam("id", OpenApi.int64Schema(), "Order numeric identifier")
            |> Endpoint.jsonResponse(Status.ok(), orderViewCodec())
            |> Endpoint.errorResponse(Status.notFound(), "Order not found")

    @Test
    def testCodecRoundtripAndSelfValidExample(): Unit \ Assert = {
        let codec = createOrderCodec();
        let sample = CreateOrderInput.CreateOrderInput({
            email = "ada@example.com",
            qty   = 3,
            tier  = "express",
            note  = Some("Leave at door")
        });

        let encoded = Codec.encode(codec, sample);
        match Codec.decode(codec, encoded) {
            case Ok(decoded) => assertEq(expected = sample, decoded)
            case Err(errs)   => Assert.fail("Expected valid roundtrip, got: ${errs}")
        };

        // The auto-generated example must always decode cleanly through its own codec
        match Codec.decode(codec, Codec.example(codec)) {
            case Ok(_)     => ()
            case Err(errs) => Assert.fail("Auto-generated example failed decode: ${errs}")
        };

        // Every auto-generated invalid example must fail decode
        let invalids = Codec.invalidExamples(codec);
        assertTrue(List.length(invalids) >= 6);
        List.forEach(match (label, badJson) -> {
            match Codec.decode(codec, badJson) {
                case Err(_) => ()
                case Ok(_)  => Assert.fail("Expected invalid example [${label}] to fail decoding")
            }
        }, invalids)
    }

    @Test
    def testCodecAccumulatesAllFieldErrors(): Unit \ Assert = {
        let codec = createOrderCodec();
        let bad = Json.obj(
            ("email", Json.str("not-an-email")) ::
            ("qty",   Json.int(0)) ::
            ("tier",  Json.str("overnight")) ::
            ("note",  Json.str(String.repeat(120, "x"))) ::
            Nil
        );
        match Codec.decode(codec, bad) {
            case Ok(_) => Assert.fail("Expected validation failure")
            case Err(errs) =>
                assertTrue(ValidationErrors.hasField("email", errs));
                assertTrue(ValidationErrors.hasField("qty", errs));
                assertTrue(ValidationErrors.hasField("tier", errs));
                assertTrue(ValidationErrors.hasField("note", errs));
                assertEq(expected = 4, ValidationErrors.count(errs))
        }
    }

    @Test
    def testContractRouterExecutionNegativeContractsAndOpenApi(): Unit \ Assert = {
        let verifyToken = tok ->
            if (tok == "secret-tok") Some(Principal.make("u1", "Ada", "customer" :: Nil))
            else None;

        let protectedApi = ContractRouter.empty()
            |> ContractRouter.implement(createOrderEndpoint(), inp -> {
                let CreateOrderInput.CreateOrderInput(r) = inp;
                let _ = Auth.userId();
                OrderView.OrderView({
                    id    = 101i64,
                    email = r#email,
                    qty   = r#qty,
                    tier  = r#tier
                })
            })
            |> ContractRouter.withMiddleware(Middleware.bearerAuth(verifyToken));

        let publicApi = ContractRouter.empty()
            |> ContractRouter.implement(getOrderEndpoint(), _ -> {
                let id = Req.requireInt64Param("id");
                OrderView.OrderView({
                    id    = id,
                    email = "ada@example.com",
                    qty   = 2,
                    tier  = "standard"
                })
            });

        let api = ContractRouter.empty()
            |> ContractRouter.scope("/api/v1", protectedApi)
            |> ContractRouter.scope("/api/v1", publicApi);

        let app: App[{}] = ContractRouter.toApp(api)
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;

        // 1. Typed endpoint call (with prefix applied via scoped endpoint)
        let scopedCreate = Endpoint.post("/api/v1/orders")
            |> Endpoint.jsonBody(createOrderCodec())
            |> Endpoint.jsonResponse(Status.created(), orderViewCodec());

        let req = Endpoint.toRequest(
            scopedCreate,
            Nil,
            CreateOrderInput.CreateOrderInput({
                email = "ada@example.com",
                qty   = 4,
                tier  = "express",
                note  = None
            })
        ) |> Request.withHeader("Authorization", "Bearer secret-tok");

        let res = app(req);
        TestAssert.created(res);
        match Endpoint.decodeResponse(scopedCreate, res) {
            case Ok(order) =>
                assertEq(
                    expected = OrderView.OrderView({ id = 101i64, email = "ada@example.com", qty = 4, tier = "express" }),
                    order
                )
            case Err(e) => Assert.fail("Expected valid decoded response: ${e}")
        };

        // 2. Unauthenticated call rejected with 401
        let unauthRes = Endpoint.testCall(
            scopedCreate,
            CreateOrderInput.CreateOrderInput({ email = "ada@example.com", qty = 1, tier = "standard", note = None }),
            app
        );
        TestAssert.unauthorized(unauthRes);

        // 3. Automatic negative contract testing for every synthesized invalid payload
        Endpoint.assertInvalidPayloadsRejected(
            scopedCreate,
            Nil,
            r -> Request.withHeader("Authorization", "Bearer secret-tok", r),
            app
        );

        // 4. Path parameter resolution and GET call
        let scopedGet = Endpoint.get("/api/v1/orders/:id")
            |> Endpoint.jsonResponse(Status.ok(), orderViewCodec());
        let getRes = Endpoint.testCallWithParams(scopedGet, ("id", "55") :: Nil, (), app);
        TestAssert.ok(getRes);
        match Endpoint.decodeResponse(scopedGet, getRes) {
            case Ok(OrderView.OrderView(o)) => assertEq(expected = 55i64, o#id)
            case Err(e)                     => Assert.fail("Expected decoded GET order: ${e}")
        };

        // 5. Zero-drift OpenAPI 3.1 generation from ContractRouter
        let oaJson = Json.encode(OpenApi.toJson(ContractRouter.toOpenApi("Orders API", "1.0.0", api)));
        assertTrue(String.contains({substr = "/api/v1/orders"}, oaJson));
        assertTrue(String.contains({substr = "/api/v1/orders/{id}"}, oaJson));
        assertTrue(String.contains({substr = "CreateOrderInput"}, oaJson));
        assertTrue(String.contains({substr = "OrderView"}, oaJson));
        assertTrue(String.contains({substr = "bearerAuth"}, oaJson));
        assertEq(expected = 2, List.length(ContractRouter.endpoints(api)));
        assertEq(expected = 2, List.length(ContractRouter.schemas(api)));

        // 6. Generative & boundary fuzzing across all endpoints in ContractRouter
        let fuzzCfg = ContractRouter.defaultFuzzConfig()
            |> ContractRouter.withFuzzSamples(15)
            |> ContractRouter.withFuzzBearer("secret-tok")
            |> ContractRouter.withFuzzPathParam("id", "42");
        let fuzzSum = ContractRouter.assertContracts(fuzzCfg, app, api);
        assertTrue(ContractRouter.fuzzPassed(fuzzSum));
        assertEq(expected = 2, ContractRouter.fuzzEndpointsChecked(fuzzSum));
        assertEq(expected = 1, ContractRouter.fuzzAuthChecks(fuzzSum));
        assertEq(expected = 30, ContractRouter.fuzzValidSamples(fuzzSum))
    }

    @Test
    def testCodecGenerativeLawfulnessAndUnifiedFormHtmlRedirectEndpoints(): Unit \ Assert = {
        let orderCodec = createOrderCodec();
        let outCodec = orderViewCodec();

        // 1. Property-test 40 generated samples + all negative boundaries automatically
        Codec.assertLawful(12345i64, 40, orderCodec);
        Codec.assertLawful(99999i64, 40, outCodec);

        // Verify generated samples strictly obey qty in [1..20], email format, and tier enum
        let generated = Codec.samples(77i64, 25, orderCodec);
        assertEq(expected = 25, List.length(generated));
        List.forEach(item -> {
            let CreateOrderInput.CreateOrderInput(r) = item;
            assertTrue(r#qty >= 1 and r#qty <= 20);
            assertTrue(String.contains({substr = "@"}, r#email));
            assertTrue(r#tier == "standard" or r#tier == "express")
        }, generated);

        // 2. Unified Form + HTML + Redirect Endpoints in ContractRouter (SSR/HTMX without route drift!)
        let homeEp = Endpoint.get("/shop")
            |> Endpoint.summary("Render SSR shop page")
            |> Endpoint.htmlResponse(Status.ok());

        let submitFormEp = Endpoint.post("/shop/orders")
            |> Endpoint.summary("Submit HTML order form")
            |> Endpoint.formBody(orderCodec)
            |> Endpoint.seeOtherResponse;

        let ssrRouter = ContractRouter.empty()
            |> ContractRouter.implement(homeEp, _ ->
                View.page("Coffee Shop", View.h1Text("Welcome to Weft Roasters"))
            )
            |> ContractRouter.implement(submitFormEp, inp -> {
                let CreateOrderInput.CreateOrderInput(r) = inp;
                "/shop/receipt?tier=${r#tier}&qty=${r#qty}"
            });

        let ssrApp: App[{}] = ContractRouter.toApp(ssrRouter)
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;

        // Valid HTML SSR GET
        let homeRes = Endpoint.testCall(homeEp, (), ssrApp);
        TestAssert.ok(homeRes);
        TestAssert.contentTypeContains("text/html", homeRes);
        TestAssert.bodyContains("Welcome to Weft Roasters", homeRes);

        // Valid application/x-www-form-urlencoded POST -> 303 See Other
        let formInput = CreateOrderInput.CreateOrderInput({
            email = "grace@weft.dev",
            qty   = 5,
            tier  = "express",
            note  = Some("Whole bean")
        });
        match Endpoint.testCallDecoded(submitFormEp, formInput, ssrApp) {
            case Ok(loc) => assertEq(expected = "/shop/receipt?tier=express&qty=5", loc)
            case Err(e)  => Assert.fail("Expected valid 303 redirect: ${e}")
        };

        // Generative fuzzing works seamlessly across HTML + Form + Redirect endpoints too!
        let fuzzSum = ContractRouter.assertContracts(
            ContractRouter.defaultFuzzConfig() |> ContractRouter.withFuzzSamples(12),
            ssrApp,
            ssrRouter
        );
        assertTrue(ContractRouter.fuzzPassed(fuzzSum));

        // OpenAPI 3.1 reflects text/html and application/x-www-form-urlencoded
        let oa = Json.encode(OpenApi.toJson(ContractRouter.toOpenApi("SSR Shop", "1.0.0", ssrRouter)));
        assertTrue(String.contains({substr = "application/x-www-form-urlencoded"}, oa));
        assertTrue(String.contains({substr = "text/html"}, oa))
    }

}
