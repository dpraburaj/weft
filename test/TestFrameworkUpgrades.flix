mod TestFrameworkUpgrades {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Weft.App
    use Weft.Codec
    use Weft.Db
    use Weft.Db.Sqlite
    use Weft.DbError
    use Weft.Endpoint
    use Weft.FormView
    use Weft.Htmx
    use Weft.HttpError
    use Util.Json
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use Weft.Layer
    use Weft.Middleware
    use Weft.OpenApi
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Behavior
    use Weft.BehaviorUi
    use Weft.Sql.Dialect
    use Weft.Sql.Insert
    use Weft.Sql.Table
    use Weft.Sql.TableCodec
    use Weft.Status
    use Weft.TestClient
    use Weft.TestSession
    use Weft.Url
    use Weft.ValidationError
    use Weft.View

    // --- 14 distinct algebraic effects to stress-test `Layer.provide` past Flix's 11-var unification ceiling ---

    eff E01 { def v01(): Int32 }
    eff E02 { def v02(): Int32 }
    eff E03 { def v03(): Int32 }
    eff E04 { def v04(): Int32 }
    eff E05 { def v05(): Int32 }
    eff E06 { def v06(): Int32 }
    eff E07 { def v07(): Int32 }
    eff E08 { def v08(): Int32 }
    eff E09 { def v09(): Int32 }
    eff E10 { def v10(): Int32 }
    eff E11 { def v11(): Int32 }
    eff E12 { def v12(): Int32 }
    eff E13 { def v13(): Int32 }
    eff E14 { def v14(): Int32 }

    def runE01(f: Unit -> a \ ef): a \ (ef - E01) = run { f() } with handler E01 { def v01(k) = k(1) }
    def runE02(f: Unit -> a \ ef): a \ (ef - E02) = run { f() } with handler E02 { def v02(k) = k(2) }
    def runE03(f: Unit -> a \ ef): a \ (ef - E03) = run { f() } with handler E03 { def v03(k) = k(3) }
    def runE04(f: Unit -> a \ ef): a \ (ef - E04) = run { f() } with handler E04 { def v04(k) = k(4) }
    def runE05(f: Unit -> a \ ef): a \ (ef - E05) = run { f() } with handler E05 { def v05(k) = k(5) }
    def runE06(f: Unit -> a \ ef): a \ (ef - E06) = run { f() } with handler E06 { def v06(k) = k(6) }
    def runE07(f: Unit -> a \ ef): a \ (ef - E07) = run { f() } with handler E07 { def v07(k) = k(7) }
    def runE08(f: Unit -> a \ ef): a \ (ef - E08) = run { f() } with handler E08 { def v08(k) = k(8) }
    def runE09(f: Unit -> a \ ef): a \ (ef - E09) = run { f() } with handler E09 { def v09(k) = k(9) }
    def runE10(f: Unit -> a \ ef): a \ (ef - E10) = run { f() } with handler E10 { def v10(k) = k(10) }
    def runE11(f: Unit -> a \ ef): a \ (ef - E11) = run { f() } with handler E11 { def v11(k) = k(11) }
    def runE12(f: Unit -> a \ ef): a \ (ef - E12) = run { f() } with handler E12 { def v12(k) = k(12) }
    def runE13(f: Unit -> a \ ef): a \ (ef - E13) = run { f() } with handler E13 { def v13(k) = k(13) }
    def runE14(f: Unit -> a \ ef): a \ (ef - E14) = run { f() } with handler E14 { def v14(k) = k(14) }

    // =========================================================================
    // 1. Effect-Layer Wiring (`Weft.Layer`)
    // =========================================================================

    @Test
    def testLayerProvideDischarges14StackedEffectsCleanly(): Unit \ Assert = {
        let deepApp: App[{E01, E02, E03, E04, E05, E06, E07, E08, E09, E10, E11, E12, E13, E14}] = _req -> {
            let sum = E01.v01() + E02.v02() + E03.v03() + E04.v04() + E05.v05() + E06.v06() + E07.v07() +
                      E08.v08() + E09.v09() + E10.v10() + E11.v11() + E12.v12() + E13.v13() + E14.v14();
            Response.text("${sum}")
        };
        let pureApp: App[{}] = deepApp
            |> Layer.provide(runE01)
            |> Layer.provide(runE02)
            |> Layer.provide(runE03)
            |> Layer.provide(runE04)
            |> Layer.provide(runE05)
            |> Layer.provide(runE06)
            |> Layer.provide(runE07)
            |> Layer.provide(runE08)
            |> Layer.provide(runE09)
            |> Layer.provide(runE10)
            |> Layer.provide(runE11)
            |> Layer.provide(runE12)
            |> Layer.provide(runE13)
            |> Layer.provide(runE14);

        let res = TestClient.get("/sum", pureApp);
        assertEq(expected = Status.ok(), Response.status(res));
        assertEq(expected = "105", Response.body(res))
    }

    @Test
    def testComposableLayerValuesAndProvideThunk(): Unit \ Assert = {
        let app: App[{E01, E02, E03}] = _req -> Response.text("${E01.v01() + E02.v02() + E03.v03()}");
        let pureApp: App[{}] = app
            |> Layer.provide(runE01)
            |> Layer.provide(runE02)
            |> Layer.provide(runE03);
        let res = TestClient.get("/", pureApp);
        assertEq(expected = "6", Response.body(res));

        let routedApp: App[{}] = Router.empty()
            |> Router.get("/sum", () -> Response.text("${E01.v01() + E02.v02()}"))
            |> Router.withMiddleware(Layer.provideHandler(runE01))
            |> Router.withMiddleware(Layer.provideHandler(runE02))
            |> Router.toApp
            |> Middleware.errorJson;
        let routedRes = TestClient.get("/sum", routedApp);
        assertEq(expected = "3", Response.body(routedRes));

        let thunkVal = (() -> E01.v01() + E02.v02())
            |> Layer.provideThunk(runE01)
            |> Layer.provideThunk(runE02)
            |> Layer.execThunk;
        assertEq(expected = 3, thunkVal)
    }

    // =========================================================================
    // 2. Unified `Router` Metadata (`Router.implement`, `routeSpec`, `scope`, `toOpenApi`)
    // =========================================================================

    type alias ItemDto = { id = Int64, name = String }

    def itemCodec(): Codec[ItemDto] =
        Codec.obj("ItemDto", id -> name -> { id = id, name = name })
            |> Codec.reqField("id", x -> x#id, Codec.int64())
            |> Codec.reqField("name", x -> x#name, Codec.nonEmptyString())
            |> Codec.finish

    def getItemEp(): Endpoint[Int64, ItemDto] =
        Endpoint.get("/items/:id")
            |> Endpoint.summary("Fetch item by ID")
            |> Endpoint.pathCodec("id", Codec.int64() |> Codec.minInt64(1i64), "Item ID")
            |> Endpoint.jsonResponse(Status.ok(), itemCodec())
            |> Endpoint.errorResponse(Status.notFound(), "Item not found")

    @Test
    def testUnifiedRouterMetadataScopeAndCoverage(): Unit \ Assert = {
        let v1 = Router.empty()
            |> Router.implement(getItemEp(), id ->
                if (id == 7i64) { id = 7i64, name = "Coffee Grinder" }
                else HttpError.notFound("Missing")
            )
            |> Router.get("/ping", () -> "pong");

        let router = Router.empty() |> Router.scope("/api/v1", v1);
        let metas = Router.endpoints(router);
        assertEq(expected = 2, List.length(metas));

        let oaJson = Json.toCompactString(OpenApi.toJson(Router.toOpenApi("Shop API", "1.0.0", router)));
        assertTrue(String.contains({substr = "/api/v1/items/{id}"}, oaJson));
        assertTrue(String.contains({substr = "/api/v1/ping"}, oaJson));

        let app: App[{}] = router
            |> Router.toApp
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;

        let okRes = app(Request.get("/api/v1/items/7"));
        let missRes = app(Request.get("/api/v1/items/99"));
        let pingRes = app(Request.get("/api/v1/ping"));
        assertEq(expected = Status.ok(), Response.status(okRes));
        assertEq(expected = Status.notFound(), Response.status(missRes));
        assertEq(expected = "pong", Response.body(pingRes));

        let sampleRec = {
            id = "catalog-fetches-existing-item",
            area = "Catalog",
            persona = "API Client",
            title = "Fetches existing item and rejects unknown item",
            pureRan = true, purePassed = true, pureMs = 2i64,
            realRan = false, realPassed = false, realMs = 0i64,
            steps =
                Behavior.step("GET", "/api/v1/items/7", 200, 1i64) ::
                Behavior.step("GET", "/api/v1/items/99", 404, 1i64) ::
                Behavior.step("GET", "/api/v1/ping", 200, 0i64) :: Nil,
            updatedAtMs = 1700000000000i64
        };
        let ui = BehaviorUi.make("Unified Router", "1.0.0") |> BehaviorUi.withRouter(router);
        let uiHtml = View.render(BehaviorUi.renderPage(ui, sampleRec :: Nil, "", "", ""));
        assertTrue(String.contains({substr = "Fetches existing item"}, uiHtml));
        assertTrue(String.contains({substr = "/_docs/swagger"}, uiHtml))
    }

    // =========================================================================
    // 3. Typed Path/Query Parameter Codecs & Compile-Time Reverse URLs
    // =========================================================================

    type alias SearchQuery = { q = String, limit = Int32 }

    def searchQueryCodec(): Codec[SearchQuery] =
        Codec.obj("SearchQuery", q -> limit -> { q = q, limit = limit })
            |> Codec.reqField("q", x -> x#q, Codec.nonEmptyString())
            |> Codec.reqField("limit", x -> x#limit, Codec.int32() |> Codec.minInt(1) |> Codec.maxInt(50))
            |> Codec.finish

    def orgMemberEp(): Endpoint[(String, Int64), Response] =
        Endpoint.get("/orgs/:org/members/:memberId")
            |> Endpoint.pathCodec2(
                "org", Codec.nonEmptyString(), "Org slug",
                "memberId", Codec.int64() |> Codec.minInt64(1i64), "Member ID"
            )
            |> Endpoint.rawResponse(Status.ok())

    def searchEp(): Endpoint[SearchQuery, Response] =
        Endpoint.get("/search")
            |> Endpoint.queryCodec(searchQueryCodec())
            |> Endpoint.rawResponse(Status.ok())

    type alias UpdateNoteInput = { title = String }

    def updateNoteInputCodec(): Codec[UpdateNoteInput] =
        Codec.obj("UpdateNoteInput", title -> { title = title })
            |> Codec.reqField("title", x -> x#title, Codec.nonEmptyString())
            |> Codec.finish

    def updateNoteEp(): Endpoint[(Int64, UpdateNoteInput), Response] =
        Endpoint.put("/notes/:id")
            |> Endpoint.pathCodec("id", Codec.int64() |> Codec.minInt64(1i64), "Note ID")
            |> Endpoint.withJsonBody(updateNoteInputCodec())
            |> Endpoint.rawResponse(Status.ok())

    @Test
    def testTypedPathQueryCodecsAndReverseUrlBuilders(): Unit \ Assert = {
        // 1. Reverse URL generation
        assertEq(expected = "/items/42", Endpoint.url(getItemEp(), 42i64));
        assertEq(expected = "/orgs/weft-hq/members/9", Endpoint.url(orgMemberEp(), ("weft-hq", 9i64)));
        let searchUrl = Endpoint.url(searchEp(), { q = "espresso beans", limit = 10 });
        assertTrue(String.contains({substr = "/search?"}, searchUrl));
        assertTrue(String.contains({substr = "limit=10"}, searchUrl));

        // 2. Typed decoding & automatic 400/422 validation on invalid path/query/body
        let router = Router.empty()
            |> Router.implement(orgMemberEp(), match (org, memberId) ->
                Response.encodeJson(JObject(Map#{"org" => JString(org), "memberId" => ToJson.toJson(memberId)}))
            )
            |> Router.implement(searchEp(), sq ->
                Response.encodeJson(JObject(Map#{"q" => JString(sq#q), "limit" => ToJson.toJson(sq#limit)}))
            )
            |> Router.implement(updateNoteEp(), match (noteId, body) ->
                Response.encodeJson(JObject(Map#{"id" => ToJson.toJson(noteId), "title" => JString(body#title)}))
            );

        let app: App[{}] = router
            |> Router.toApp
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;

        let okMember = TestClient.get(Endpoint.url(orgMemberEp(), ("acme", 12i64)), app);
        assertEq(expected = Status.ok(), Response.status(okMember));
        assertTrue(String.contains({substr = "\"memberId\":12"}, Response.body(okMember)));

        // memberId = 0 violates minInt64(1) -> 400 Bad Request (invalid path parameter)
        let badMember = TestClient.get("/orgs/acme/members/0", app);
        assertEq(expected = Status.badRequest(), Response.status(badMember));

        let okSearch = TestClient.get("/search?q=pour+over&limit=20", app);
        assertEq(expected = Status.ok(), Response.status(okSearch));
        assertTrue(String.contains({substr = "\"limit\":20"}, Response.body(okSearch)));

        // limit = 999 violates maxInt(50) -> 422 Unprocessable Entity
        let badSearch = TestClient.get("/search?q=coffee&limit=999", app);
        assertEq(expected = Status.unprocessableEntity(), Response.status(badSearch));

        // Combined path + JSON body `(Int64, UpdateNoteInput)`
        let okUpdate = TestClient.putJson(
            "/notes/5",
            JObject(Map#{"title" => JString("Updated")}),
            app
        );
        assertEq(expected = Status.ok(), Response.status(okUpdate));
        assertTrue(String.contains({substr = "\"id\":5"}, Response.body(okUpdate)))
    }

    // =========================================================================
    // 4. `Weft.Sql.TableCodec` + Live SQLite Schema Drift Verification
    // =========================================================================

    type alias ProductRow = {
        id         = Int64,
        sku        = String,
        priceCents = Int32,
        subtitle   = Option[String]
    }

    def productsCodec(): TableCodec[ProductRow] =
        TableCodec.make("products", id -> sku -> priceCents -> subtitle -> {
            id = id, sku = sku, priceCents = priceCents, subtitle = subtitle
        })
            |> TableCodec.id64("id", p -> p#id)
            |> TableCodec.textField("sku", p -> p#sku)
            |> TableCodec.intField("price_cents", p -> p#priceCents)
            |> TableCodec.nullableTextField("subtitle", p -> p#subtitle)
            |> TableCodec.finish

    type alias DriftedProductRow = {
        id          = Int64,
        sku         = String,
        priceAsText = String,
        missingCol  = String
    }

    def driftedProductsCodec(): TableCodec[DriftedProductRow] =
        TableCodec.make("products", id -> sku -> priceAsText -> missingCol -> {
            id = id, sku = sku, priceAsText = priceAsText, missingCol = missingCol
        })
            |> TableCodec.id64("id", p -> p#id)
            |> TableCodec.textField("sku", p -> p#sku)
            |> TableCodec.textField("price_cents", p -> p#priceAsText) // WRONG TYPE (TEXT vs INTEGER)
            |> TableCodec.textField("missing_col", p -> p#missingCol)  // MISSING COLUMN
            |> TableCodec.finish

    @Test
    def testTableCodecDdlInsertDecodeAndSqliteDriftDetection(): Unit \ {Assert, IO} = {
        let tc = productsCodec();
        let tbl = TableCodec.toTable(tc);

        match Sqlite.open(Sqlite.inMemoryConfig()) {
            case Err(msg) => Assert.fail("SQLite open failed: ${msg}")
            case Ok(db) =>
                let res = run {
                    let _ = Db.executeSql(TableCodec.createTableSql(Dialect.sqlite(), tc));
                    let newId = TableCodec.insertRow(tc, {
                        id = 0i64,
                        sku = "ETH-YIRG-250",
                        priceCents = 1850,
                        subtitle = Some("Floral & citrus")
                    }) |> Insert.insertAndGetId;
                    let rows = Table.all(tbl);
                    let validCheck = TableCodec.verify(tc);
                    let driftCheck = TableCodec.verify(driftedProductsCodec());
                    (newId, rows, validCheck, driftCheck)
                } with Sqlite.runWith(db)
                  with DbError.runToResult;
                Sqlite.close(db);

                match res {
                    case Err((_, msg)) => Assert.fail("TableCodec SQLite test failed: ${msg}")
                    case Ok((newId, rows, validCheck, driftCheck)) =>
                        assertEq(expected = 1i64, newId);
                        assertEq(expected = 1, List.length(rows));
                        match List.head(rows) {
                            case None => Assert.fail("Expected 1 product row")
                            case Some(r) =>
                                assertEq(expected = "ETH-YIRG-250", r#sku);
                                assertEq(expected = 1850, r#priceCents);
                                assertEq(expected = Some("Floral & citrus"), r#subtitle)
                        };
                        assertEq(expected = Ok(()), validCheck);
                        match driftCheck {
                            case Ok(()) => Assert.fail("Expected drift detection to report mismatches")
                            case Err(errs) =>
                                assertEq(expected = 2, List.length(errs));
                                let joined = String.intercalate(" | ", errs);
                                assertTrue(String.contains({substr = "price_cents"}, joined));
                                assertTrue(String.contains({substr = "missing_col"}, joined))
                        }
                }
        }
    }

    // =========================================================================
    // 5. `Weft.Htmx` Progressive Enhancement, Response Headers & OOB Swaps
    // =========================================================================

    @Test
    def testHtmxProgressiveEnhancementAndOobViews(): Unit \ Assert = {
        let router = Router.empty()
            |> Router.get("/cart", () ->
                Htmx.pageOrFragment(
                    () -> View.page("Cart", View.pText("Full Cart Page")),
                    () -> View.frag(Vector#{
                        View.div(Vector#{ View.id("cart-items"), View.text("2 items") }),
                        Htmx.oob("span", "nav-badge", View.text("2"))
                    })
                )
            )
            |> Router.post("/cart/add", () ->
                Htmx.fragmentOrRedirect(
                    View.span(Vector#{ View.hxPost("/cart/add"), View.hxTarget("#cart"), View.text("Added!") }),
                    "/cart"
                ) |> Htmx.withTrigger("cart:updated")
            );
        let app: App[{}] = Router.toApp(router) |> Middleware.errorJson;

        // Standard browser navigation receives full <!DOCTYPE html> document and 303 redirect
        let fullGet = TestClient.get("/cart", app);
        assertTrue(String.contains({substr = "<!DOCTYPE html>"}, Response.body(fullGet)));
        assertTrue(String.contains({substr = "Full Cart Page"}, Response.body(fullGet)));

        let stdPost = TestClient.postForm("/cart/add", Nil, app);
        assertEq(expected = Status.seeOther(), Response.status(stdPost));
        assertEq(expected = Some("/cart"), Response.header("Location", stdPost));

        // HTMX partial request receives fragment + OOB swap + HX-Trigger header
        let hxGetReq = Request.get("/cart") |> Request.withHeader("HX-Request", "true");
        let hxGetRes = TestClient.send(hxGetReq, app);
        assertFalse(String.contains({substr = "<!DOCTYPE html>"}, Response.body(hxGetRes)));
        assertTrue(String.contains({substr = "hx-swap-oob=\"true\""}, Response.body(hxGetRes)));

        // Boosted navigation still receives full page
        let boostedReq = Request.get("/cart")
            |> Request.withHeader("HX-Request", "true")
            |> Request.withHeader("HX-Boosted", "true");
        let boostedRes = TestClient.send(boostedReq, app);
        assertTrue(String.contains({substr = "<!DOCTYPE html>"}, Response.body(boostedRes)));

        let hxPostReq = Request.post("/cart/add")
            |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
            |> Request.withBody(Url.encodeQuery(Nil))
            |> Request.withHeader("HX-Request", "true");
        let hxPostRes = TestClient.send(hxPostReq, app);
        assertEq(expected = Status.ok(), Response.status(hxPostRes));
        assertEq(expected = Some("cart:updated"), Response.header("HX-Trigger", hxPostRes));
        assertTrue(String.contains({substr = "hx-post=\"/cart/add\""}, Response.body(hxPostRes)));

        let csrfBodyHtml = View.render(View.body(Vector#{ Htmx.csrfHeadersAttr("tok_123") }));
        assertTrue(String.contains({substr = "hx-headers="}, csrfBodyHtml));
        assertTrue(String.contains({substr = "X-CSRF-Token"}, csrfBodyHtml))
    }

    // =========================================================================
    // 6. `Weft.FormView` Codec-Driven HTML Forms, Constraints & Error Rendering
    // =========================================================================

    type alias SignupForm = {
        email    = String,
        age      = Int32,
        plan     = String,
        agreeTos = Bool
    }

    def signupCodec(): Codec[SignupForm] =
        Codec.obj("SignupForm", email -> age -> plan -> agreeTos -> {
            email = email, age = age, plan = plan, agreeTos = agreeTos
        })
            |> Codec.reqFieldDoc("email", "Work email address", x -> x#email, Codec.email())
            |> Codec.reqField("age", x -> x#age, Codec.int32() |> Codec.minInt(18) |> Codec.maxInt(120))
            |> Codec.reqField("plan", x -> x#plan, Codec.oneOf("starter" :: "pro" :: "enterprise" :: Nil))
            |> Codec.reqField("agreeTos", x -> x#agreeTos, Codec.bool())
            |> Codec.finish

    @Test
    def testFormViewDerivesHtmlConstraintsValuesAndValidationErrorsFromCodec(): Unit \ Assert = {
        let codec = signupCodec();
        let badSubmission = Map#{
            "email"    => "not-an-email",
            "age"      => "15",
            "plan"     => "pro",
            "agreeTos" => "true"
        };

        let errs = match Codec.decodeFormMap(codec, badSubmission) {
            case Ok(_)  => ValidationError.empty()
            case Err(e) => e
        };
        assertFalse(ValidationError.isEmpty(errs));

        let fv = FormView.fromMap(codec, badSubmission, errs)
            |> FormView.withCsrf("csrf_secret_99");
        let html = View.render(View.form(Vector#{
            FormView.errorSummary(fv),
            FormView.autoFields(fv)
        }));

        // CSRF hidden input
        assertTrue(String.contains({substr = "name=\"_csrf\""}, html));
        assertTrue(String.contains({substr = "value=\"csrf_secret_99\""}, html));
        // Preserves submitted values & selects 'pro'
        assertTrue(String.contains({substr = "type=\"email\""}, html));
        assertTrue(String.contains({substr = "value=\"not-an-email\""}, html));
        assertTrue(String.contains({substr = "min=\"18\""}, html));
        assertTrue(String.contains({substr = "max=\"120\""}, html));
        assertTrue(String.contains({substr = "<option value=\"pro\" selected>pro</option>"}, html));
        assertTrue(String.contains({substr = "type=\"checkbox\""}, html));
        assertTrue(String.contains({substr = "checked"}, html));
        // Help text & accessible inline validation errors
        assertTrue(String.contains({substr = "Work email address"}, html));
        assertTrue(String.contains({substr = "aria-invalid=\"true\""}, html));
        assertTrue(String.contains({substr = "role=\"alert\""}, html));

        // Pre-populating from a valid typed domain record (`FormView.fromValue`)
        let editFv = FormView.fromValue(
            codec,
            { email = "ada@weft.dev", age = 32, plan = "enterprise", agreeTos = true },
            ValidationError.empty()
        );
        let editHtml = View.render(FormView.autoFields(editFv));
        assertTrue(String.contains({substr = "value=\"ada@weft.dev\""}, editHtml));
        assertTrue(String.contains({substr = "<option value=\"enterprise\" selected>enterprise</option>"}, editHtml));
        assertFalse(String.contains({substr = "aria-invalid"}, editHtml))
    }

}
