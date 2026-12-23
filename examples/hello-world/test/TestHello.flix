mod TestHello {
    use Logger.Severity
    use Util.Json.Json.{JBool, JObject, JString}
    use Util.Json.ToJson
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    @Test
    def testHealthEndpointReportsOkStatus(): Unit \ {IO, Assert} = {
        let baseApp = HelloApp.buildApp();
        let (_, logs) = run {
            Behavior.recordPure("System", "API Client", "Health endpoint reports OK status", baseApp, app -> region rc {
                let client = TestSession.make(rc);
                Behavior.action("Request GET /health", () -> {
                    let rHealth = TestSession.get("/health", app, client);
                    TestAssert.ok(rHealth);
                    TestAssert.jsonPathEq("status", JString("ok"), rHealth)
                })
            })
        } with TestEffects.runCollectingLogger
          with TestEffects.runSteppingClock(1000i64, 5i64);

        TestAssert.eq(
            "Request log entry",
            (Severity.Info, "GET /health -> 200 OK (15ms)") :: Nil,
            logs
        )
    }

    @Test
    def testGreetingPersonalizesMessageAndSupportsLoudMode(): Unit \ {IO, Assert} = {
        let baseApp = HelloApp.buildApp();
        let (_, logs) = run {
            Behavior.recordPure("Greeting", "API Client", "Greeting endpoint personalizes message and supports loud mode", baseApp, app -> region rc {
                let client = TestSession.make(rc);
                Behavior.action("Request default greeting for Flix", () -> {
                    let rNormal = TestSession.get("/hello/Flix", app, client);
                    TestAssert.ok(rNormal);
                    TestAssert.header("X-Response-Time", "5ms", rNormal);
                    TestAssert.jsonPathEq("message", JString("Hello, Flix!"), rNormal);
                    TestAssert.jsonPathEq("loud", JBool(false), rNormal)
                });
                Behavior.action("Request loud uppercase greeting with ?loud=true", () -> {
                    let rLoud = TestSession.get("/hello/Flix?loud=true", app, client);
                    TestAssert.ok(rLoud);
                    TestAssert.header("X-Response-Time", "5ms", rLoud);
                    TestAssert.jsonPathEq("message", JString("HELLO, FLIX!"), rLoud);
                    TestAssert.jsonPathEq("loud", JBool(true), rLoud)
                })
            })
        } with TestEffects.runCollectingLogger
          with TestEffects.runSteppingClock(1000i64, 5i64);

        TestAssert.eq(
            "Deterministic request logs",
            (Severity.Info, "GET /hello/Flix -> 200 OK (15ms)") ::
            (Severity.Info, "GET /hello/Flix -> 200 OK (15ms)") ::
            Nil,
            logs
        )
    }

    @Test
    def testEchoReturnsSubmittedTextAndCharacterLength(): Unit \ {IO, Assert} = {
        let baseApp = HelloApp.buildApp();
        run {
            Behavior.recordPure("Utility", "API Client", "Echo endpoint returns submitted text and character length", baseApp, app -> region rc {
                let client = TestSession.make(rc);
                Behavior.action("Submit valid text payload to POST /echo", () -> {
                    let res = TestSession.postJson("/echo", JObject(Map#{"text" => JString("algebraic effects")}), app, client);
                    TestAssert.created(res);
                    TestAssert.jsonPathEq("echo", JString("algebraic effects"), res);
                    TestAssert.jsonPathEq("length", ToJson.toJson(17), res)
                })
            })
        } with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64)
    }

    @Test
    def testEchoRejectsBlankTextWithBadRequest(): Unit \ {IO, Assert} = {
        let baseApp = HelloApp.buildApp();
        run {
            Behavior.recordPure("Utility", "API Client", "Echo endpoint rejects blank text with 400 Bad Request", baseApp, app -> region rc {
                let client = TestSession.make(rc);
                Behavior.action("Submit whitespace-only text to POST /echo", () -> {
                    let res = TestSession.postJson("/echo", JObject(Map#{"text" => JString("   ")}), app, client);
                    TestAssert.badRequest(res);
                    TestAssert.bodyContains("must not be empty", res)
                })
            })
        } with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64)
    }

    @Test
    def testSelectingThemeSetsHeaderAndCookie(): Unit \ {IO, Assert} = {
        let baseApp = HelloApp.buildApp();
        run {
            Behavior.recordPure("Preferences", "API Client", "Selecting dark theme sets X-Theme header and persistent cookie", baseApp, app -> region rc {
                let client = TestSession.make(rc);
                Behavior.action("Select dark theme via GET /theme/dark", () -> {
                    let res = TestSession.get("/theme/dark", app, client);
                    TestAssert.ok(res);
                    TestAssert.jsonPathEq("theme", JString("dark"), res);
                    TestAssert.header("X-Theme", "dark", res);
                    let _ = TestAssert.headerPresent("Set-Cookie", res);
                    ()
                })
            })
        } with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64)
    }

    @Test
    def testUnsupportedThemeModeIsRejectedWithBadRequest(): Unit \ {IO, Assert} = {
        let baseApp = HelloApp.buildApp();
        run {
            Behavior.recordPure("Preferences", "API Client", "Unsupported theme mode is rejected with 400 Bad Request", baseApp, app -> region rc {
                let client = TestSession.make(rc);
                Behavior.action("Request unsupported theme name GET /theme/neon", () -> {
                    let res = TestSession.get("/theme/neon", app, client);
                    TestAssert.badRequest(res);
                    TestAssert.bodyContains("light", res)
                })
            })
        } with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64)
    }
}
