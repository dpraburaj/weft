mod TestHighFindingsBatch4 {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Weft.App
    use Weft.Codec
    use Weft.ContractFuzz
    use Weft.Endpoint
    use Weft.FormView
    use Weft.Htmx
    use Util.Json
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use Weft.Method
    use Weft.Middleware
    use Weft.OpenApi
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Status
    use Weft.TestClient
    use Weft.Url
    use Weft.ValidationError
    use Weft.View

    @Test
    def testJsonRejectsNonFiniteParseAndEncodesNonFiniteAsNull(): Unit \ Assert = {
        let posOverflow: Result[_, Float64] = Json.decode("1e999999");
        let negOverflow: Result[_, Float64] = Json.decode("-1e999999");
        assertTrue(Result.isErr(posOverflow));
        assertTrue(Result.isErr(negOverflow));
        assertEq(expected = "null", Json.toCompactString(ToJson.toJson(Float64.nan())));
        assertEq(expected = "null", Json.toCompactString(ToJson.toJson(Float64.positiveInfinity())));
        assertEq(expected = "null", Json.toCompactString(ToJson.toJson(Float64.negativeInfinity())));
        assertEq(expected = "1.5", Json.toCompactString(ToJson.toJson(1.5f64)))
    }

    type alias AuditRecord = {
        id        = String,
        createdAt = String,
        deletedAt = Option[String],
        score     = Int32,
        tags      = List[String]
    }

    def auditRecordCodec(): Codec[AuditRecord] =
        Codec.obj("AuditRecord", id -> createdAt -> deletedAt -> score -> tags -> {
            id = id, createdAt = createdAt, deletedAt = deletedAt, score = score, tags = tags
        })
            |> Codec.objDescription("Audit event payload")
            |> Codec.reqFieldDoc("id", "Event UUID", r -> r#id, Codec.uuid())
            |> Codec.reqField("createdAt", r -> r#createdAt, Codec.dateTime())
            |> Codec.reqField("deletedAt", r -> r#deletedAt, Codec.nullable(Codec.dateTime()))
            |> Codec.reqField("score", r -> r#score, Codec.int32() |> Codec.minInt(0) |> Codec.maxInt(100))
            |> Codec.reqField("tags", r -> r#tags, Codec.list(Codec.string() |> Codec.minLength(2) |> Codec.maxLength(16)) |> Codec.nonEmptyList)
            |> Codec.finish

    @Test
    def testCodecUuidDateTimeNullableReqFieldAndOpenApiConstraints(): Unit \ Assert = {
        // Strict UUID validation
        assertTrue(Result.isOk(Codec.decode(Codec.uuid(), JString("550e8400-e29b-41d4-a716-446655440000"))));
        assertTrue(Result.isErr(Codec.decode(Codec.uuid(), JString("------------------------------------"))));
        assertTrue(Result.isErr(Codec.decode(Codec.uuid(), JString("zzzzzzzz-zzzz-zzzz-zzzz-zzzzzzzzzzzz"))));
        assertTrue(Result.isErr(Codec.decode(Codec.uuid(), JString("550e8400e29b-41d4-a716-4466554400000"))));

        // Strict ISO-8601 / RFC 3339 date-time validation
        assertTrue(Result.isOk(Codec.decode(Codec.dateTime(), JString("2026-01-15T10:30:00Z"))));
        assertTrue(Result.isOk(Codec.decode(Codec.dateTime(), JString("2026-02-28T23:59:59.250+05:30"))));
        assertTrue(Result.isOk(Codec.decode(Codec.dateTime(), JString("2024-02-29T00:00:00Z"))));
        assertTrue(Result.isErr(Codec.decode(Codec.dateTime(), JString("hello"))));
        assertTrue(Result.isErr(Codec.decode(Codec.dateTime(), JString("2026-02-30T10:00:00Z"))));
        assertTrue(Result.isErr(Codec.decode(Codec.dateTime(), JString("2025-02-29T00:00:00Z"))));
        assertTrue(Result.isErr(Codec.decode(Codec.dateTime(), JString("2026-01-15T25:00:00Z"))));

        // reqField with Codec.nullable(...) accepts explicit JSON null and satisfies full Codec lawfulness
        let codec = auditRecordCodec();
        let recWithNull: AuditRecord = {
            id        = "550e8400-e29b-41d4-a716-446655440000",
            createdAt = "2026-01-15T10:30:00Z",
            deletedAt = None,
            score     = 50,
            tags      = "sec" :: "prod" :: Nil
        };
        let encoded = Codec.encode(codec, recWithNull);
        match Codec.decode(codec, encoded) {
            case Ok(decoded) =>
                assertEq(expected = None, decoded#deletedAt);
                assertEq(expected = 50, decoded#score)
            case Err(e) => Assert.fail("Expected reqField(nullable) to decode null cleanly: ${e}")
        };
        ContractFuzz.assertCodecLawful(42i64, 25, codec);

        // OpenAPI JSON schema preserves constraints & field/object descriptions
        let oaStr = Json.toCompactString(OpenApi.schemaToJson(Codec.schema(codec)));
        assertTrue(String.contains({substr = "\"description\":\"Audit event payload\""}, oaStr));
        assertTrue(String.contains({substr = "\"description\":\"Event UUID\""}, oaStr));
        assertTrue(String.contains({substr = "\"minimum\":0"}, oaStr));
        assertTrue(String.contains({substr = "\"maximum\":100"}, oaStr));
        assertTrue(String.contains({substr = "\"minLength\":2"}, oaStr));
        assertTrue(String.contains({substr = "\"maxLength\":16"}, oaStr));
        assertTrue(String.contains({substr = "\"minItems\":1"}, oaStr))
    }

    type alias PrefsForm = {
        agree       = Bool,
        backupEmail = Option[String],
        tags        = List[String]
    }

    def prefsFormCodec(): Codec[PrefsForm] =
        Codec.obj("PrefsForm", agree -> backupEmail -> tags -> {
            agree = agree, backupEmail = backupEmail, tags = tags
        })
            |> Codec.reqField("agree", p -> p#agree, Codec.bool())
            |> Codec.optField("backupEmail", p -> p#backupEmail, Codec.email())
            |> Codec.reqField("tags", p -> p#tags, Codec.list(Codec.nonEmptyString()) |> Codec.nonEmptyList)
            |> Codec.finish

    @Test
    def testCodecFormMultiValueListsAndValidInvalidFormExamples(): Unit \ Assert = {
        let codec = prefsFormCodec();

        // Multi-value list round-trip through application/x-www-form-urlencoded
        let original: PrefsForm = {
            agree       = true,
            backupEmail = Some("ops@weft.dev"),
            tags        = "alpha" :: "beta" :: "gamma" :: Nil
        };
        let encoded = Codec.encodeFormString(codec, original);
        match Codec.decodeFormMultiMap(codec, Url.parseQueryAll(encoded)) {
            case Err(e) => Assert.fail("Expected multi-value form round-trip to succeed: ${e}")
            case Ok(decoded) =>
                assertEq(expected = true, decoded#agree);
                assertEq(expected = Some("ops@weft.dev"), decoded#backupEmail);
                assertEq(expected = "alpha" :: "beta" :: "gamma" :: Nil, decoded#tags)
        };

        // Checkbox hidden-input pair: unchecked sends agree=false, checked sends agree=false&agree=true
        match Codec.decodeFormMultiMap(codec, Url.parseQueryAll("agree=false&tags=one")) {
            case Err(e)      => Assert.fail("Unchecked checkbox form failed: ${e}")
            case Ok(decoded) => assertEq(expected = false, decoded#agree)
        };
        match Codec.decodeFormMultiMap(codec, Url.parseQueryAll("agree=false&agree=true&tags=one")) {
            case Err(e)      => Assert.fail("Checked checkbox form failed: ${e}")
            case Ok(decoded) => assertEq(expected = true, decoded#agree)
        };

        // Every invalidFormExamples entry must GENUINELY fail form decoding (no false agree=yes!)
        let badForms = Codec.invalidFormExamples(codec);
        assertTrue(List.length(badForms) >= 3);
        assertTrue(List.exists(match (lbl, _) -> String.contains({substr = "invalid form boolean"}, lbl), badForms));
        List.forEach(match (lbl, rawForm) -> {
            match Codec.decodeFormMultiMap(codec, Url.parseQueryAll(rawForm)) {
                case Err(_) => ()
                case Ok(_)  => Assert.fail("invalidFormExamples produced a VALID form payload [${lbl}]: ${rawForm}")
            }
        }, badForms)
    }

    @Test
    def testEndpointUrlEncodingDefaultNoContentAndErrorUpsert(): Unit \ Assert = {
        // RFC 3986 path segment encoding (%20, %2F, %2B, %3F)
        assertEq(expected = "a%2Fb%20c%2Bd%3Fe%3D1", Url.encodePathSegment("a/b c+d?e=1"));
        assertEq(
            expected = "/orgs/a%2Fb/files/hello%20world",
            Endpoint.resolvePath("/orgs/:org/files/:name", ("org", "a/b") :: ("name", "hello world") :: Nil)
        );

        // Bare Endpoint.delete (no explicit .noContentResponse) declares 204 matching encodeResponse
        let delEp = Endpoint.delete("/items/:id");
        assertEq(expected = Status.noContent(), Endpoint.metaResponseStatus(Endpoint.meta(delEp)));
        let router = Router.empty() |> Router.implement(delEp, _ -> ());
        let app: App[{}] = Router.toApp(router) |> Middleware.validationErrorJson |> Middleware.errorJson;
        let res = Endpoint.testCallWithParams(delEp, ("id", "9") :: Nil, (), app);
        assertEq(expected = Status.noContent(), Response.status(res));
        assertEq(expected = Ok(()), Endpoint.decodeResponse(delEp, res));

        // Explicit errorJsonResponse overrides automatic 422 entry added by jsonBody
        let errCodec = Codec.obj("CustomErr", msg -> msg)
            |> Codec.reqField("msg", s -> s, Codec.string())
            |> Codec.finish;
        let ep = Endpoint.post("/orders")
            |> Endpoint.jsonBody(Codec.obj("Order", x -> x) |> Codec.reqField("x", s -> s, Codec.nonEmptyString()) |> Codec.finish)
            |> Endpoint.errorJsonResponse(Status.unprocessableEntity(), "Custom order validation error", errCodec);
        let errs422 = Endpoint.metaErrors(Endpoint.meta(ep))
            |> List.filter(e -> Status.code(Endpoint.errorStatus(e)) == 422);
        assertEq(expected = 1, List.length(errs422));
        match List.head(errs422) {
            case None    => Assert.fail("Missing 422 error entry")
            case Some(e) =>
                assertEq(expected = "Custom order validation error", Endpoint.errorDescription(e));
                assertTrue(Option.nonEmpty(Endpoint.errorSchema(e)))
        }
    }

    @Test
    def testOpenApiSwaggerUiXssSafeAndContractFuzzStrictValidSamples(): Unit \ Assert = {
        // XSS attempt via specUrl cannot break out of <script>
        let html = View.render(OpenApi.swaggerUiHtml("Docs", "/openapi.json\"</script><script>alert(1)</script>"));
        assertFalse(String.contains({substr = "</script><script>alert(1)"}, html));
        assertTrue(String.contains({substr = "data-spec-url=\"/openapi.json&quot;&lt;/script&gt;&lt;script&gt;alert(1)&lt;/script&gt;\""}, html));

        // ContractFuzz catches wrong 2xx (200 vs declared 201) and undeclared 404!
        let ep201 = Endpoint.post("/widgets")
            |> Endpoint.jsonBody(Codec.obj("W", n -> n) |> Codec.reqField("name", s -> s, Codec.nonEmptyString()) |> Codec.finish)
            |> Endpoint.jsonResponse(Status.created(), Codec.obj("WOut", n -> n) |> Codec.reqField("name", s -> s, Codec.nonEmptyString()) |> Codec.finish);
        let wrongStatusApp: App[{}] = req ->
            if (String.contains({substr = "malformed"}, Request.body(req)) or String.contains({substr = "\"name\":\"\""}, Request.body(req)))
                Response.text("") |> Response.withStatus(Status.unprocessableEntity())
            else
                Response.encodeJson(JObject(Map#{"name" => JString("ok")})); // returns 200 instead of 201!

        let sumWrong2xx = ContractFuzz.fuzzEndpointsWith(
            ContractFuzz.defaultConfig() |> ContractFuzz.withSamples(2),
            wrongStatusApp,
            Endpoint.meta(ep201) :: Nil
        );
        assertFalse(ContractFuzz.passed(sumWrong2xx));
        let joined2xx = String.intercalate("\n", ContractFuzz.failures(sumWrong2xx));
        assertTrue(String.contains({substr = "expected HTTP 201, got unexpected success/redirect HTTP 200"}, joined2xx));

        // Miswired app returning undeclared 404 fails valid sample check
        let epGet = Endpoint.get("/health-check") |> Endpoint.textResponse(Status.ok());
        let app404: App[{}] = _ -> Response.text("nope") |> Response.withStatus(Status.notFound());
        let sum404 = ContractFuzz.fuzzEndpointsWith(
            ContractFuzz.defaultConfig() |> ContractFuzz.withSamples(1),
            app404,
            Endpoint.meta(epGet) :: Nil
        );
        assertFalse(ContractFuzz.passed(sum404));
        let joined404 = String.intercalate("\n", ContractFuzz.failures(sum404));
        assertTrue(String.contains({substr = "undeclared HTTP 404"}, joined404))
    }

    @Test
    def testViewTagAttrUrlAndInlineStyleSanitization(): Unit \ Assert = {
        // Tag name injection neutralized
        let badEl = View.el("div onclick=alert(1)", Vector#{ View.text("hi") });
        assertEq(expected = "<div>hi</div>", View.render(badEl));
        let badElText = View.elText("span><script>alert(1)</script", "safe");
        assertEq(expected = "<div>safe</div>", View.render(badElText));

        // Attribute name injection dropped
        let badAttr = View.div(Vector#{
            View.attr("title onmouseover=alert(1)", "x"),
            View.boolAttr("x><script>", true),
            View.id("ok-id"),
            View.text("hello")
        });
        assertEq(expected = "<div id=\"ok-id\">hello</div>", View.render(badAttr));

        // Dangerous URI schemes neutralized across link/href/img/hxGet, safe URLs preserved
        assertEq(expected = "<a href=\"about:blank\">click</a>", View.render(View.link("  \tJaVaScRiPt:alert(1)", "click")));
        assertEq(expected = "<a href=\"about:blank\">vb</a>", View.render(View.link("vbscript:msgbox(1)", "vb")));
        assertEq(expected = "<img src=\"about:blank\" alt=\"x\">", View.render(View.img("data:text/html,<script>alert(1)</script>", "x")));
        assertEq(expected = "<img src=\"about:blank\" alt=\"svg\">", View.render(View.img("data:image/svg+xml;base64,PHN2Zz4=", "svg")));
        assertEq(expected = "<button hx-get=\"about:blank\">go</button>", View.render(View.button(Vector#{ View.hxGet("javascript:evil()"), View.text("go") })));

        assertEq(expected = "<a href=\"/items/42?a=1\">ok</a>", View.render(View.link("/items/42?a=1", "ok")));
        assertEq(expected = "<a href=\"https://weft.dev/docs\">docs</a>", View.render(View.link("https://weft.dev/docs", "docs")));
        assertEq(expected = "<img src=\"data:image/png;base64,AAAA\" alt=\"ok\">", View.render(View.img("data:image/png;base64,AAAA", "ok")));

        // Inline <style> breakout neutralized case-insensitively
        let cssView = View.inlineStyle("body{color:red}</STYLE><script>alert(1)</script>");
        let renderedCss = View.render(cssView);
        assertFalse(String.contains({substr = "</STYLE><script>"}, renderedCss));
        assertTrue(String.contains({substr = "<\\/STYLE>"}, renderedCss))
    }

    type alias ProfileForm = {
        email       = String,
        website     = Option[String],
        backupEmail = Option[String],
        newsletter  = Bool
    }

    def profileFormCodec(): Codec[ProfileForm] =
        Codec.obj("ProfileForm", email -> website -> backupEmail -> newsletter -> {
            email = email, website = website, backupEmail = backupEmail, newsletter = newsletter
        })
            |> Codec.reqField("email", p -> p#email, Codec.email())
            |> Codec.optField("website", p -> p#website, Codec.httpUrl())
            |> Codec.optField("backupEmail", p -> p#backupEmail, Codec.email())
            |> Codec.reqField("newsletter", p -> p#newsletter, Codec.bool())
            |> Codec.finish

    @Test
    def testHtmxVaryHeaderAndFormViewOptionalConstraintsAndCheckbox(): Unit \ Assert = {
        // Htmx progressive helpers always emit Vary: HX-Request
        let router = Router.empty()
            |> Router.get("/page", () -> Htmx.pageOrFragment(() -> View.page("P", View.pText("full")), () -> View.pText("frag")))
            |> Router.post("/act", () -> Htmx.fragmentOrRedirect(View.pText("ok"), "/done"))
            |> Router.post("/go", () -> Htmx.redirectOrSeeOther("/next"));
        let app: App[{}] = Router.toApp(router) |> Middleware.errorJson;

        assertEq(expected = Some("HX-Request"), Response.header("Vary", TestClient.get("/page", app)));
        assertEq(expected = Some("HX-Request"), Response.header("Vary", TestClient.send(Request.get("/page") |> Request.withHeader("HX-Request", "true"), app)));
        assertEq(expected = Some("HX-Request"), Response.header("Vary", TestClient.postForm("/act", Nil, app)));
        assertEq(expected = Some("HX-Request"), Response.header("Vary", TestClient.postForm("/go", Nil, app)));

        // FormView: optional email/httpUrl fields must NOT get required or minlength="1"
        let fv = FormView.empty(profileFormCodec());
        let emailHtml = View.render(FormView.autoField("email", fv));
        let webHtml = View.render(FormView.autoField("website", fv));
        let backupHtml = View.render(FormView.autoField("backupEmail", fv));
        let checkHtml = View.render(FormView.autoField("newsletter", fv));

        assertTrue(String.contains({substr = " required"}, emailHtml));
        assertFalse(String.contains({substr = " required"}, webHtml));
        assertFalse(String.contains({substr = "minlength=\"1\""}, webHtml));
        assertFalse(String.contains({substr = " required"}, backupHtml));
        assertFalse(String.contains({substr = "minlength=\"1\""}, backupHtml));

        // Checkbox emits preceding hidden input with value="false"
        assertTrue(String.contains({substr = "<input type=\"hidden\" name=\"newsletter\" value=\"false\">"}, checkHtml));
        assertTrue(String.contains({substr = "<input type=\"checkbox\" id=\"field-newsletter\" name=\"newsletter\" value=\"true\">"}, checkHtml))
    }

}
