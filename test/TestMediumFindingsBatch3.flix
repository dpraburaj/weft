mod TestMediumFindingsBatch3 {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Weft.App
    use Weft.Behavior
    use Weft.BehaviorUi
    use Weft.Body
    use Weft.Cookie
    use Weft.Db
    use Weft.Db.Sqlite
    use Weft.DbError
    use Util.Json.Json.JObject
    use Weft.Middleware
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Row
    use Weft.Sql.Col
    use Weft.Sql.Delete
    use Weft.Sql.Expr
    use Weft.Sql.Func
    use Weft.Sql.Query
    use Weft.Sql.Update
    use Weft.SqlValue
    use Weft.Status
    use Weft.TestSession
    use Weft.Validate
    use Weft.ValidationError
    use Weft.View

    @Test
    def testSqlExecuteSafeTautologyColNoneAndCountExistsSubqueries(): Unit \ {Assert, IO} = {
        // 1. Col.eq / Col.neq with None emit IS NULL / IS NOT NULL
        let noteCol = Col.nullableText("note");
        assertEq(expected = ("note IS NULL", Nil), Expr.toSql(Col.eq(noteCol, None)));
        assertEq(expected = ("note IS NOT NULL", Nil), Expr.toSql(Col.neq(noteCol, None)));
        assertEq(expected = ("note = ?", SqlValue.text("hi") :: Nil), Expr.toSql(Col.eq(noteCol, Some("hi"))));

        // 2. Expr.isTautology catches empty allOf(Nil), 1=1, TRUE, nested parens
        assertTrue(Expr.isTautology(Expr.allOf(Nil)));
        assertTrue(Expr.isTautology(Expr.raw("(1 = 1)", Nil)));
        assertTrue(Expr.isTautology(Expr.raw("TRUE", Nil)));
        assertTrue(Expr.isTautology(Expr.and_(Expr.allOf(Nil), Expr.raw("true", Nil))));
        assertFalse(Expr.isTautology(Expr.eq("id", 1)));

        // 3. Live SQLite verification of executeSafe, Col.eq(None), toCountSql, toExistsSql
        match Sqlite.open(Sqlite.inMemoryConfig()) {
            case Err(e) => Assert.fail(e)
            case Ok(db) =>
                let res = DbError.runToResult(() -> Sqlite.runWith(db, () -> {
                    let _ = Db.execute("CREATE TABLE items (id INTEGER PRIMARY KEY, note TEXT)", Nil);
                    let _ = Db.execute("INSERT INTO items (id, note) VALUES (1, NULL), (2, 'kept')", Nil);

                    // Update.executeSafe & Delete.executeSafe MUST reject Expr.allOf(Nil)
                    let badUpd = DbError.runToResult(() ->
                        Update.table("items")
                            |> Update.set("note", "wiped")
                            |> Update.filter(Expr.allOf(Nil))
                            |> Update.executeSafe
                    );
                    assertTrue(Result.isErr(badUpd));

                    let badDel = DbError.runToResult(() ->
                        Delete.table("items")
                            |> Delete.filter(Expr.raw("(1 = 1)", Nil))
                            |> Delete.executeSafe
                    );
                    assertTrue(Result.isErr(badDel));

                    // Col.eq(noteCol, None) finds row 1 (note IS NULL)
                    let nullIds = Query.table("items")
                        |> Query.columns("id" :: Nil)
                        |> Query.filter(Col.eq(noteCol, None))
                        |> Query.fetchAllWith(Row.requireInt("id"));
                    assertEq(expected = 1 :: Nil, nullIds);

                    // Query.toExistsSql respects LIMIT 0 and OFFSET past end of table
                    let limitZeroExists = Query.table("items") |> Query.limit(0) |> Query.exists;
                    assertFalse(limitZeroExists);
                    let pastOffsetExists = Query.table("items") |> Query.orderByAsc("id") |> Query.offset(10) |> Query.exists;
                    assertFalse(pastOffsetExists);
                    let validOffsetExists = Query.table("items") |> Query.orderByAsc("id") |> Query.offset(1) |> Query.exists;
                    assertTrue(validOffsetExists);

                    // Query.toCountSql wraps aggregate projection in subquery (returns 1 aggregate row, not 2 table rows)
                    let aggCount = Query.table("items")
                        |> Query.selectCols(Func.countAll() :: Nil)
                        |> Query.count;
                    assertEq(expected = 1i64, aggCount)
                }));
                Sqlite.close(db);
                assertTrue(Result.isOk(res))
        }
    }

    @Test
    def testValidateNumericSentinelNoSpuriousRangeError(): Unit \ Assert = {
        // Missing integer piped to minInt produces ONLY 1 error (no spurious "Must be at least 18")
        match Validate.toResult(() -> Validate.requireInt("age", None) |> Validate.minInt("age", 18)) {
            case Ok(_) => Assert.fail("Expected validation error")
            case Err(errs) =>
                assertEq(expected = 1, ValidationError.count(errs));
                assertEq(expected = "This field is required" :: Nil, ValidationError.forField("age", errs))
        };

        // Invalid integer string piped to minInt produces ONLY parse error
        match Validate.toResult(() -> Validate.requireInt("age", Some("abc")) |> Validate.minInt("age", 18)) {
            case Ok(_) => Assert.fail("Expected validation error")
            case Err(errs) =>
                assertEq(expected = 1, ValidationError.count(errs));
                assertEq(expected = "Must be a valid integer" :: Nil, ValidationError.forField("age", errs))
        };

        // Explicit valid "0" STILL triggers minInt("age", 18)
        match Validate.toResult(() -> Validate.requireInt("age", Some("0")) |> Validate.minInt("age", 18)) {
            case Ok(_) => Assert.fail("Expected minInt error for explicit 0")
            case Err(errs) =>
                assertEq(expected = 1, ValidationError.count(errs));
                assertEq(expected = "Must be at least 18" :: Nil, ValidationError.forField("age", errs))
        };

        // Missing JSON int64 piped to positiveInt64 produces ONLY 1 error
        match Validate.toResult(() -> Validate.jsonInt64("price", JObject(Map.empty())) |> Validate.positiveInt64("price")) {
            case Ok(_) => Assert.fail("Expected validation error")
            case Err(errs) =>
                assertEq(expected = 1, ValidationError.count(errs));
                assertEq(expected = "This field is required" :: Nil, ValidationError.forField("price", errs))
        }
    }

    @Test
    def testViewInlineScriptAndBehaviorMarkdownAndUiJsonPairs(): Unit \ Assert = {
        // 1. View.inlineScript & View.script preserve JS operators while neutralizing </script and <!--
        let inlineJs = View.render(View.inlineScript("if (a < b && c) { const s = \"</SCRIPT><!--\"; }"));
        assertTrue(String.contains({substr = "if (a < b && c)"}, inlineJs));
        assertFalse(String.contains({substr = "&lt;"}, inlineJs));
        assertFalse(String.contains({substr = "&amp;&amp;"}, inlineJs));
        assertFalse(String.contains({substr = "</SCRIPT>"}, inlineJs));
        assertTrue(String.contains({substr = "<\\/script>"}, inlineJs));
        assertTrue(String.contains({substr = "<\\!--"}, inlineJs));

        let elemJs = View.render(View.script(Vector#{ View.text("if (x < 10 && y > 0) {}") }));
        assertEq(expected = "<script>if (x < 10 && y > 0) {}</script>", elemJs);

        // 2. Behavior.renderMarkdown escapes raw HTML tags in assertions and titles
        let rec = {
            id = "xss-check",
            area = "Security",
            persona = "Guest",
            title = "Rejects <script>alert(1)</script> input",
            pureRan = true, purePassed = true, pureMs = 2i64,
            realRan = false, realPassed = false, realMs = 0i64,
            steps = {
                stage = "Submit payload",
                method = "POST", path = "/search", status = 200, durationMs = 2i64,
                reqBody = "{\"query\":\"dac\",\"sort\":\"price\",\"limit\":20,\"price\":19.99}",
                resContentType = "application/json", resLocation = "", resBody = "{}",
                assertions = "Response does not contain \"<img src=x>\"" :: Nil
            } :: Nil,
            updatedAtMs = 0i64
        };
        let md = Behavior.renderMarkdown("Demo", rec :: Nil);
        assertFalse(String.contains({substr = "<img src=x>"}, md));
        assertTrue(String.contains({substr = "&lt;img src=x&gt;"}, md));
        assertFalse(String.contains({substr = "<script>"}, md));
        assertTrue(String.contains({substr = "&lt;script&gt;"}, md));

        // 3. BehaviorUi.renderPage preserves sibling fields alongside non-GraphQL "query" and renders floats
        let ui = BehaviorUi.make("Demo", "1.0.0");
        let html = View.render(BehaviorUi.renderPage(ui, rec :: Nil, "", "", ""));
        assertTrue(String.contains({substr = "dac"}, html));
        assertTrue(String.contains({substr = "sort"}, html));
        assertTrue(String.contains({substr = "19.99"}, html))
    }

    @Test
    def testTestSessionRelativeRedirectsCrossOrigin307AndFragmentQuery(): Unit \ Assert = {
        let app: App[{}] = Router.empty()
            |> Router.get("/search", () -> {
                let p = Option.getWithDefault("1", Req.queryParam("page"));
                let q = Option.getWithDefault("", Req.queryParam("q"));
                if (p == "1" and q == "redir") Response.seeOther("?page=2")
                else Response.text("search:q=${q};page=${p}")
            })
            |> Router.get("/checkout/pay", () -> Response.seeOther("confirm"))
            |> Router.get("/checkout/confirm", () -> Response.seeOther("../done"))
            |> Router.get("/done", () -> Response.text("all-done"))
            |> Router.post("/step1", () ->
                Response.makeBody(Status.temporaryRedirect(), Weft.Headers.singleton("Location", "/step2"), Body.empty())
                    |> Response.withCookie(Cookie.make("hop_cookie", "fresh-val"))
            )
            |> Router.post("/step2", () ->
                Response.text("step2:${Req.body()}:c=${Option.getWithDefault("none", Req.cookie("hop_cookie"))}")
            )
            |> Router.post("/cross307", () ->
                Response.makeBody(Status.temporaryRedirect(), Weft.Headers.singleton("Location", "https://other.example/dest"), Body.empty())
            )
            |> Router.post("/dest", () ->
                Response.text("host=${Option.getWithDefault("", Req.header("Host"))};auth=${Option.getWithDefault("none", Req.header("Authorization"))};body=${Req.body()}")
            )
            |> Router.toApp
            |> Middleware.errorText;

        region rc {
            let s = TestSession.make(rc)
                |> TestSession.withHost("app.example")
                |> TestSession.withFollowRedirects(true);

            // 1. appendQuery inserts query BEFORE #fragment
            let rFrag = TestSession.getQuery("/search#top", ("q", "beans") :: Nil, app, s);
            assertEq(expected = "search:q=beans;page=1", Response.body(rFrag));

            // 2. Relative query redirect (?page=2 from /search -> /search?page=2)
            let rRelQ = TestSession.get("/search?q=redir", app, s);
            assertEq(expected = "search:q=;page=2", Response.body(rRelQ));
            assertEq(expected = Some("/search?page=2"), TestSession.lastUrl(s));

            // 3. Relative sibling & parent path redirects (/checkout/pay -> /checkout/confirm -> /done)
            let rRelP = TestSession.get("/checkout/pay", app, s);
            assertEq(expected = "all-done", Response.body(rRelP));
            assertEq(expected = Some("/done"), TestSession.lastUrl(s));

            // 4. 307 preserves POST + body AND uses newly absorbed cookie instead of stale Cookie header
            TestSession.setCookie("hop_cookie", "old-val", s);
            let r307 = TestSession.postText("/step1", "payload-1", app, s);
            assertEq(expected = "step2:payload-1:c=fresh-val", Response.body(r307));

            // 5. followOnce on 307 ALSO preserves POST method & body
            let _ = TestSession.withFollowRedirects(false, s);
            let r307Raw = TestSession.postText("/step1", "payload-2", app, s);
            assertEq(expected = Status.temporaryRedirect(), Response.status(r307Raw));
            let rFollowed = TestSession.followOnce(r307Raw, app, s);
            assertEq(expected = "step2:payload-2:c=fresh-val", Response.body(rFollowed));

            // 6. Cross-origin 307 strips Authorization header
            let _ = TestSession.withFollowRedirects(true, s);
            let rCross = TestSession.send(
                Request.post("/cross307")
                    |> Request.withHeader("Authorization", "Bearer top-secret")
                    |> Request.withBody("body-x"),
                app,
                s
            );
            assertEq(expected = "host=other.example;auth=none;body=body-x", Response.body(rCross))
        }
    }

}
