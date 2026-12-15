mod TestHello {
    use Assert.assertEq
    use Logger.Severity
    use weft::Weft.Json
    use weft::Weft.Spec
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestEffects

    @Test
    def testGreetingAndDeterministicLogging(): Unit \ Assert = {
        let app = HelloApp.buildApp();

        // 100% pure test: zero IO, deterministic stepping clock, captured logs!
        let (res, logs) = run {
            TestClient.get("/hello/Flix?loud=true", app)
        } with TestEffects.runCollectingLogger
          with TestEffects.runSteppingClock(1000i64, 5i64);

        TestAssert.ok(res);
        TestAssert.header("X-Response-Time", "5ms", res);
        assertEq(
            expected = Json.obj(("message", Json.str("HELLO, FLIX!")) :: ("loud", Json.bool(true)) :: Nil),
            TestAssert.json(res)
        );
        assertEq(expected = (Severity.Info, "GET /hello/Flix -> 200 OK (15ms)") :: Nil, logs)
    }

    @Test
    def testEchoAndValidationErrors(): Unit \ Assert = {
        let app = HelloApp.buildApp();

        let (okRes, badRes) = run {
            let ok = TestClient.postJson("/echo", Json.obj(("text", Json.str("algebraic effects")) :: Nil), app);
            let bad = TestClient.postJson("/echo", Json.obj(("text", Json.str("   ")) :: Nil), app);
            (ok, bad)
        } with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64);

        TestAssert.created(okRes);
        assertEq(
            expected = Json.obj(("echo", Json.str("algebraic effects")) :: ("length", Json.int(17)) :: Nil),
            TestAssert.json(okRes)
        );

        TestAssert.badRequest(badRes);
        TestAssert.bodyContains("must not be empty", badRes)
    }

    @Test
    def testAmbientThemeCookie(): Unit \ Assert = {
        let app = HelloApp.buildApp();

        let res = run {
            TestClient.get("/theme/dark", app)
        } with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64);

        TestAssert.ok(res);
        TestAssert.header("X-Theme", "dark", res);
        let _ = TestAssert.headerPresent("Set-Cookie", res);
        ()
    }

    @Test
    def testExecutableSpecAndSpecUi(): Unit \ Assert = {
        let report = HelloApp.runLiveSpecsPure();
        Spec.assertAll(report);
        Spec.assertFullCoverage(report);
        assertEq(expected = 100, Spec.coveragePercent(report));

        let app = HelloApp.buildApp();
        let specsPage = run {
            TestClient.get("/_specs", app)
        } with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64);
        TestAssert.ok(specsPage);
        TestAssert.bodyContains("Hello World API", specsPage);
        TestAssert.bodyContains("5/5 scenarios passing", specsPage)
    }

}
