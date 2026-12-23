mod TestTestingHelpers {
    use Assert.assertEq
    use Assert.assertTrue
    use Time.Clock
    use Weft.Csrf
    use Weft.Db
    use Weft.Db.Sqlite
    use Weft.DbError
    use Util.Json.FromJson
    use Util.Json.Json.{JArray, JObject, JString}
    use Weft.Middleware
    use Weft.Random
    use Weft.Req
    use Weft.Response
    use Weft.Router
    use Weft.Row
    use Weft.Session
    use Weft.SessionStore
    use Weft.Status
    use Weft.TestAssert
    use Weft.TestEffects
    use Weft.TestSession
    use Weft.View

    @Test
    def testTestAssertStatusHelpers(): Unit \ Assert = {
        let app = Router.empty()
            |> Router.get("/ok", () -> Response.text("ok"))
            |> Router.get("/created", () -> Response.created("made"))
            |> Router.get("/empty", () -> Response.noContent())
            |> Router.get("/400", () -> Response.text("bad") |> Response.withStatus(Status.badRequest()))
            |> Router.get("/401", () -> Response.text("unauth") |> Response.withStatus(Status.unauthorized()))
            |> Router.get("/403", () -> Response.text("forbid") |> Response.withStatus(Status.forbidden()))
            |> Router.get("/409", () -> Response.text("conflict") |> Response.withStatus(Status.conflict()))
            |> Router.get("/422", () -> Response.text("invalid") |> Response.withStatus(Status.unprocessableEntity()))
            |> Router.get("/429", () -> Response.text("slow") |> Response.withStatus(Status.tooManyRequests()))
            |> Router.toApp
            |> Middleware.errorJson;

        region rc {
            let s = TestSession.make(rc);
            let rOk = TestSession.get("/ok", app, s);
            TestAssert.ok(rOk);
            assertEq(expected = 200, Response.statusCode(rOk));
            assertTrue(String.contains({substr = "200 OK"}, "${rOk}"));
            TestAssert.created(TestSession.get("/created", app, s));
            TestAssert.bodyEq("made", TestSession.get("/created", app, s));
            TestAssert.noContent(TestSession.get("/empty", app, s));
            TestAssert.badRequest(TestSession.get("/400", app, s));
            TestAssert.unauthorized(TestSession.get("/401", app, s));
            TestAssert.forbidden(TestSession.get("/403", app, s));
            TestAssert.notFound(TestSession.get("/missing", app, s));
            TestAssert.conflict(TestSession.get("/409", app, s));
            TestAssert.unprocessable(TestSession.get("/422", app, s));
            TestAssert.tooManyRequests(TestSession.get("/429", app, s))
        }
    }

    @Test
    def testTestAssertRedirectBodyHeaderJsonAndFormHelpers(): Unit \ Assert = {
        let app = Router.empty()
            |> Router.get("/ok", () ->
                View.pageWithHead(
                    "Form",
                    Csrf.metaTagForToken("tok-123"),
                    View.form(Vector#{
                        View.input(Vector#{ View.type_("text"), View.name("email"), View.value("ada@weft.dev") }),
                        View.pText("Hello Weft")
                    })
                )
            )
            |> Router.get("/redir", () -> Response.seeOther("/orders/42"))
            |> Router.get("/hx-redir", () -> Response.ok("ok") |> Response.withHeader("HX-Redirect", "/done"))
            |> Router.get("/json", () ->
                JObject(Map#{"status" => JString("ok"), "items" => JArray(Vector#{JString("a"), JString("b")})})
            )
            |> Router.get("/tags", () -> JArray(Vector#{JString("x"), JString("y")}))
            |> Router.toApp
            |> Middleware.errorJson;

        region rc {
            let s = TestSession.make(rc);

            let rOk = TestSession.get("/ok", app, s);
            TestAssert.contentTypeContains("text/html", rOk);
            TestAssert.bodyContains("Hello Weft", rOk);
            TestAssert.bodyNotContains("Secret", rOk);
            assertEq(expected = "tok-123", TestAssert.csrfToken(rOk));
            TestAssert.inputValue("email", "ada@weft.dev", rOk);
            assertEq(expected = Some("ada@weft.dev"), TestSession.extractInputValue("email", rOk));

            let rRedir = TestSession.get("/redir", app, s);
            TestAssert.status(303, rRedir);
            assertEq(expected = Some("/orders/42"), Response.location(rRedir));
            TestAssert.redirectsTo("/orders/42", rRedir);
            assertEq(expected = "/orders/42", TestAssert.redirectsPrefix("/orders/", rRedir));

            let rHxRedir = TestSession.get("/hx-redir", app, s);
            TestAssert.hxRedirectsTo("/done", rHxRedir);
            assertEq(expected = "/done", TestAssert.headerPresent("HX-Redirect", rHxRedir));
            TestAssert.headerAbsent("X-Nonexistent", rHxRedir);

            let rJson = TestSession.getJson("/json", app, s);
            TestAssert.jsonField("status", JString("ok"), rJson);
            assertTrue(Result.isOk(FromJson.getAtKey("items", TestAssert.json(rJson))));

            let tags: List[String] = TestAssert.decodeJson(TestSession.getJson("/tags", app, s));
            assertEq(expected = "x" :: "y" :: Nil, tags)
        }
    }

    @Test
    def testTestSessionLastUrlQueryRemoteAddrWithoutHeaderAndReset(): Unit \ Assert = {
        let sessionCfg = Session.config("session-extra-secret");
        let app = Router.empty()
            |> Router.get("/search", () -> {
                let q = Option.getWithDefault("", Req.queryParam("q"));
                let page = Option.getWithDefault("1", Req.queryParam("page"));
                let hx = Option.getWithDefault("false", Req.header("HX-Request"));
                let ip = Option.getWithDefault("none", Req.remoteAddr());
                let auth = Option.getWithDefault("none", Req.header("Authorization"));
                Response.text("q=${q};page=${page};hx=${hx};ip=${ip};auth=${auth}")
            })
            |> Router.get("/go", () -> Response.seeOther("/search?q=beans&page=2"))
            |> Router.get("/csrf-page", () -> View.pageWithHead("C", Csrf.metaTag(), View.pText("hi")))
            |> Router.toApp
            |> Middleware.errorJson
            |> Session.middleware(sessionCfg);

        TestEffects.runStandard(1700000000000i64, 7i64, () ->
            run {
                region rc {
                    let browser = TestSession.make(rc)
                        |> TestSession.withRemoteAddr("203.0.113.9")
                        |> TestSession.withBearer("secret-tok");

                    assertEq(expected = None, TestSession.lastUrl(browser));
                    assertEq(expected = None, TestSession.lastResponse(browser));

                    let r1 = TestSession.getQuery("/search", ("q", "dark roast") :: ("page", "3") :: Nil, app, browser);
                    TestAssert.ok(r1);
                    TestAssert.bodyEq("q=dark roast;page=3;hx=false;ip=203.0.113.9;auth=Bearer secret-tok", r1);
                    assertEq(expected = Some("/search?q=dark+roast&page=3"), TestSession.lastUrl(browser));
                    assertEq(expected = Some(r1), TestSession.lastResponse(browser));

                    let r2 = TestSession.hxGetQuery("/search?sort=asc", ("q", "ethiopia") :: Nil, app, browser);
                    TestAssert.bodyEq("q=ethiopia;page=1;hx=true;ip=203.0.113.9;auth=Bearer secret-tok", r2);
                    assertEq(expected = Some("/search?sort=asc&q=ethiopia"), TestSession.lastUrl(browser));

                    let _ = TestSession.withoutHeader("Authorization", browser);
                    let r3 = TestSession.getFollowing("/go", app, browser);
                    TestAssert.bodyEq("q=beans;page=2;hx=false;ip=203.0.113.9;auth=none", r3);
                    assertEq(expected = Some("/search?q=beans&page=2"), TestSession.lastUrl(browser));

                    // Cache CSRF + cookie, then reset clears everything
                    let _ = TestSession.get("/csrf-page", app, browser);
                    assertTrue(Option.nonEmpty(TestSession.csrfToken(browser)));
                    assertTrue(Option.nonEmpty(TestSession.cookie("weft_session", browser)));

                    TestSession.reset(browser);
                    assertEq(expected = None, TestSession.csrfToken(browser));
                    assertEq(expected = None, TestSession.cookie("weft_session", browser));
                    assertEq(expected = None, TestSession.lastUrl(browser));
                    assertEq(expected = None, TestSession.lastResponse(browser));

                    let r4 = TestSession.get("/search", app, browser);
                    TestAssert.bodyEq("q=;page=1;hx=false;ip=none;auth=none", r4)
                }
            } with SessionStore.runPure
        )
    }

    @Test
    def testTestEffectsManualClockAdvanceRunStandardAndSqliteWithInMemory(): Unit \ {IO, Assert} = {
        // 1. Manual clock advance helpers
        region rc {
            let clockRef = Ref.fresh(rc, 1000i64);
            let (t0, t1, t2, t3) = run {
                let a = Clock.now();
                TestEffects.advanceMs(500i64, clockRef);
                let b = Clock.now();
                TestEffects.advanceSeconds(10i64, clockRef);
                let c = Clock.now();
                TestEffects.advanceMinutes(2i64, clockRef);
                let d = Clock.now();
                (a, b, c, d)
            } with TestEffects.runManualClock(clockRef);
            assertEq(expected = 1000i64, t0);
            assertEq(expected = 1500i64, t1);
            assertEq(expected = 11500i64, t2);
            assertEq(expected = 131500i64, t3)
        };

        // 2. TestEffects.runStandard discharges Logger + Clock + Random deterministically
        let (ts, tok1) = TestEffects.runStandard(50000i64, 42i64, () -> {
            Logger.info("discarded");
            (Clock.now(), Random.tokenHex(8))
        });
        let (_, tok2) = TestEffects.runStandard(50000i64, 42i64, () -> (Clock.now(), Random.tokenHex(8)));
        assertEq(expected = 50000i64, ts);
        assertEq(expected = tok1, tok2);

        // 3. Sqlite.withInMemory opens, runs, and closes cleanly
        let dbRes = Sqlite.withInMemory(db ->
            run {
                let _ = Db.execute("CREATE TABLE t (n INTEGER NOT NULL)", Nil);
                let _ = Db.execute("INSERT INTO t (n) VALUES (42)", Nil);
                Db.queryOneMap("SELECT n FROM t", Nil, Row.requireInt64("n"))
            } with Sqlite.runWith(db)
              with DbError.runToResult
        );
        assertEq(expected = Ok(Ok(Some(42i64))), dbRes)
    }

}
