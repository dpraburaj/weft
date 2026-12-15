mod TestHello {
    use Assert.{assertEq, assertTrue}
    use Logger.Severity
    use weft::Weft.HtmlDoc
    use weft::Weft.Json
    use weft::Weft.Spec
    use weft::Weft.SpecUi
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    ///
    /// Real E2E tests that double as the living specification for Hello World:
    /// 100% pure (zero IO), deterministic clocks, captured logs, and 100% route coverage.
    ///
    @Test
    def testHelloWorldE2eJourneysAsSpec(): Unit \ Assert = {
        let app = HelloApp.buildApp();

        let (jGreet, logs) = run {
            Spec.journeyUnder("Core Endpoints", "Health and personalized greetings", "Health check and loud greeting with deterministic timing logs", () -> {
                Spec.tag("smoke");
                region rc {
                    let client = TestSession.make(rc);
                    Spec.whenStep("Client checks GET /health", client, () -> {
                        let r = TestSession.get("/health", app, client);
                        TestAssert.ok(r);
                        TestAssert.jsonField("status", Json.str("ok"), r)
                    });
                    Spec.whenStep("Client requests GET /hello/Flix?loud=true", client, () -> {
                        let r = TestSession.get("/hello/Flix?loud=true", app, client);
                        TestAssert.ok(r);
                        TestAssert.header("X-Response-Time", "5ms", r);
                        assertEq(
                            expected = Json.obj(("message", Json.str("HELLO, FLIX!")) :: ("loud", Json.bool(true)) :: Nil),
                            TestAssert.json(r)
                        )
                    })
                }
            })
        } with TestEffects.runCollectingLogger
          with TestEffects.runSteppingClock(1000i64, 5i64);

        assertEq(
            expected =
                (Severity.Info, "GET /health -> 200 OK (15ms)") ::
                (Severity.Info, "GET /hello/Flix -> 200 OK (15ms)") ::
                Nil,
            logs
        );

        let jEcho = run {
            Spec.journeyUnder("Core Endpoints", "Echo validates input and returns text length", "Valid text returns 201 and whitespace-only text returns 400", () -> {
                region rc {
                    let client = TestSession.make(rc);
                    Spec.whenStep("POST /echo with non-empty text", client, () -> {
                        let ok = TestSession.postJson("/echo", Json.obj(("text", Json.str("algebraic effects")) :: Nil), app, client);
                        TestAssert.created(ok);
                        assertEq(
                            expected = Json.obj(("echo", Json.str("algebraic effects")) :: ("length", Json.int(17)) :: Nil),
                            TestAssert.json(ok)
                        )
                    });
                    Spec.whenStep("POST /echo with whitespace-only text is rejected", client, () -> {
                        let bad = TestSession.postJson("/echo", Json.obj(("text", Json.str("   ")) :: Nil), app, client);
                        TestAssert.badRequest(bad);
                        TestAssert.bodyContains("must not be empty", bad)
                    })
                }
            })
        } with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64);

        let jTheme = run {
            Spec.journeyUnder("Core Endpoints", "Ambient theme cookie & response header", "Selecting dark theme sets X-Theme header and Set-Cookie", () -> {
                region rc {
                    let client = TestSession.make(rc);
                    Spec.whenStep("GET /theme/dark sets header and cookie", client, () -> {
                        let r = TestSession.get("/theme/dark", app, client);
                        TestAssert.ok(r);
                        TestAssert.header("X-Theme", "dark", r);
                        let _ = TestAssert.headerPresent("Set-Cookie", r);
                        ()
                    })
                }
            })
        } with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64);

        let rep = Spec.report("Hello World API", "1.0.0", jGreet :: jEcho :: jTheme :: Nil)
            |> Spec.withRouteCoverage(HelloApp.endpointSpecs());

        Spec.assertAll(rep);
        Spec.assertFullCoverage(rep);
        assertEq(expected = 100, Spec.coveragePercent(rep));

        let html = HtmlDoc.toHtmlString(
            SpecUi.make("Hello World API", "1.0.0")
                |> SpecUi.withEndpoints(HelloApp.endpointSpecs())
                |> SpecUi.withReport(rep)
                |> SpecUi.renderHtml
        );
        assertTrue(String.contains({substr = "Hello World API"}, html));
        assertTrue(String.contains({substr = "3/3 journeys passing"}, html));
        assertTrue(String.contains({substr = "100% route coverage"}, html))
    }

}
