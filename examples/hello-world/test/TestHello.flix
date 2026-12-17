mod TestHello {
    use Assert.assertEq
    use Logger.Severity
    use weft::Weft.Behavior
    use weft::Weft.Json
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    @Test
    def testHealthAndPersonalizedGreetingWithDeterministicLogs(): Unit \ {IO, Assert} = {
        let baseApp = HelloApp.buildApp();
        let (_, logs) = run {
            Behavior.recordPure("Core Endpoints", "API Client", "Health check and loud personalized greeting with timing logs", baseApp, app -> region rc {
                let client = TestSession.make(rc);
                let rHealth = TestSession.get("/health", app, client);
                TestAssert.ok(rHealth);
                TestAssert.jsonField("status", Json.str("ok"), rHealth);

                let rGreet = TestSession.get("/hello/Flix?loud=true", app, client);
                TestAssert.ok(rGreet);
                TestAssert.header("X-Response-Time", "5ms", rGreet);
                assertEq(
                    expected = Json.obj(("message", Json.str("HELLO, FLIX!")) :: ("loud", Json.bool(true)) :: Nil),
                    TestAssert.json(rGreet)
                )
            })
        } with TestEffects.runCollectingLogger
          with TestEffects.runSteppingClock(1000i64, 5i64);

        assertEq(
            expected =
                (Severity.Info, "GET /health -> 200 OK (15ms)") ::
                (Severity.Info, "GET /hello/Flix -> 200 OK (15ms)") ::
                Nil,
            logs
        )
    }

    @Test
    def testEchoValidatesInputAndReturnsCharacterLength(): Unit \ {IO, Assert} = {
        let baseApp = HelloApp.buildApp();
        run {
            Behavior.recordPure("Core Endpoints", "API Client", "Echo accepts non-empty text and rejects blank strings", baseApp, app -> region rc {
                let client = TestSession.make(rc);
                let ok = TestSession.postJson("/echo", Json.obj(("text", Json.str("algebraic effects")) :: Nil), app, client);
                TestAssert.created(ok);
                assertEq(
                    expected = Json.obj(("echo", Json.str("algebraic effects")) :: ("length", Json.int(17)) :: Nil),
                    TestAssert.json(ok)
                );

                let bad = TestSession.postJson("/echo", Json.obj(("text", Json.str("   ")) :: Nil), app, client);
                TestAssert.badRequest(bad);
                TestAssert.bodyContains("must not be empty", bad)
            })
        } with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64)
    }

    @Test
    def testSelectingThemeSetsHeaderAndCookie(): Unit \ {IO, Assert} = {
        let baseApp = HelloApp.buildApp();
        run {
            Behavior.recordPure("Preferences", "API Client", "Selecting dark theme sets X-Theme header and cookie", baseApp, app -> region rc {
                let client = TestSession.make(rc);
                let r = TestSession.get("/theme/dark", app, client);
                TestAssert.ok(r);
                TestAssert.header("X-Theme", "dark", r);
                let _ = TestAssert.headerPresent("Set-Cookie", r);
                ()
            })
        } with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64)
    }
}
