mod HelloApp {
    use Time.Clock
    use weft::Weft.App
    use weft::Weft.Codec
    use weft::Weft.Cookie
    use weft::Weft.Endpoint
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.HttpError
    use weft::Weft.Json
    use weft::Weft.Middleware
    use weft::Weft.OpenApi
    use weft::Weft.Req
    use weft::Weft.Res
    use weft::Weft.Router
    use weft::Weft.Spec
    use weft::Weft.Spec.SpecReport
    use weft::Weft.SpecUi
    use weft::Weft.Status
    use weft::Weft.TestEffects
    use weft::Weft.WithStatus

    ///
    /// GET /hello/:name?loud=true
    ///
    def greet(): Json \ {Req, HttpError} = {
        let name = Req.requireParam("name");
        let loud = Req.queryParam("loud") == Some("true");
        let raw = "Hello, ${name}!";
        let message = if (loud) String.toUpperCase(raw) else raw;
        Json.obj(
            ("message", Json.str(message)) ::
            ("loud", Json.bool(loud)) ::
            Nil
        )
    }

    ///
    /// POST /echo  {"text": "..."}
    ///
    def echo(): WithStatus[Json] \ {Req, HttpError} = {
        let body = Req.jsonBody();
        let text = Json.requireNonEmptyString("text", body);
        WithStatus.WithStatus(
            Status.created(),
            Json.obj(
                ("echo", Json.str(text)) ::
                ("length", Json.int(String.length(text))) ::
                Nil
            )
        )
    }

    ///
    /// GET /theme/:mode — demonstrates ambient response headers & cookies via `Res`.
    ///
    def setTheme(): Json \ {Req, Res, HttpError} = {
        let mode = Req.requireParam("mode");
        HttpError.ensure(
            mode == "light" or mode == "dark",
            Status.badRequest(),
            "Theme must be 'light' or 'dark'"
        );
        Res.setCookie(Cookie.make("theme", mode) |> Cookie.withMaxAge(86400));
        Res.setHeader("X-Theme", mode);
        Json.obj(("theme", Json.str(mode)) :: Nil)
    }

    // --- Endpoint Contracts & Living Specification (`Weft.Endpoint`, `Weft.Spec`, `Weft.SpecUi`) ---

    pub def endpointSpecs(): List[EndpointMeta] = {
        let echoReqCodec = Codec.obj("EchoRequest", text -> text)
            |> Codec.reqFieldDoc("text", "Non-empty text to echo", s -> s, Codec.nonEmptyString())
            |> Codec.finish;
        let echoResCodec = Codec.obj("EchoResponse", echoVal -> len -> (echoVal, len))
            |> Codec.reqField("echo",   p -> fst(p), Codec.nonEmptyString())
            |> Codec.reqField("length", p -> snd(p), Codec.int32() |> Codec.positiveInt)
            |> Codec.finish;
        let healthEp = Endpoint.get("/health")
            |> Endpoint.summary("Health check")
            |> Endpoint.tag("System")
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("HealthStatus"));
        let greetEp = Endpoint.get("/hello/:name")
            |> Endpoint.summary("Greet a caller by name")
            |> Endpoint.tag("Greeting")
            |> Endpoint.pathParam("name", OpenApi.stringSchema(), "Name to greet")
            |> Endpoint.queryParam("loud", OpenApi.booleanSchema(), false, "Uppercase the greeting when true")
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("Greeting"));
        let echoEp = Endpoint.post("/echo")
            |> Endpoint.summary("Echo non-empty text with its character length")
            |> Endpoint.tag("Utility")
            |> Endpoint.jsonBody(echoReqCodec)
            |> Endpoint.jsonResponse(Status.created(), echoResCodec)
            |> Endpoint.invariant("Blank or whitespace-only text is rejected with 400 Bad Request");
        let themeEp = Endpoint.get("/theme/:mode")
            |> Endpoint.summary("Persist UI theme preference cookie")
            |> Endpoint.tag("Preferences")
            |> Endpoint.pathParam("mode", OpenApi.enumSchema("light" :: "dark" :: Nil), "Theme mode")
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("ThemePreference"))
            |> Endpoint.errorResponse(Status.badRequest(), "Unsupported theme mode")
            |> Endpoint.invariant("Sets both X-Theme header and a persistent 'theme' cookie for 'light' or 'dark'");
        Endpoint.meta(healthEp) :: Endpoint.meta(greetEp) :: Endpoint.meta(echoEp) :: Endpoint.meta(themeEp) :: Nil
    }

    pub def buildSpec(): Spec =
        Spec.suite("Hello World API",
            Spec.featureDesc(
                "Core Endpoints",
                "Greeting, text echoing, health checks, and ambient cookie preferences",
                Spec.rule("Callers can check service health and request personalized greetings",
                    Spec.scenario("Health endpoint reports ok", () -> {
                        let _ = Spec.whenGet("/health");
                        Spec.thenStatus(200);
                        Spec.thenJsonField("status", Json.str("ok"))
                    }) ::
                    Spec.scenario("Loud greeting uppercases the message", () -> {
                        let _ = Spec.whenGet("/hello/Flix?loud=true");
                        Spec.thenStatus(200);
                        Spec.thenJsonField("message", Json.str("HELLO, FLIX!"));
                        Spec.thenJsonField("loud", Json.bool(true))
                    }) ::
                    Nil
                ) ::
                Spec.rule("Echo validates input and returns text length",
                    Spec.scenario("Non-empty payload returns 201 with length", () -> {
                        let _ = Spec.whenPostJson("/echo", Json.obj(("text", Json.str("algebraic effects")) :: Nil));
                        Spec.thenStatus(201);
                        Spec.thenJsonField("echo", Json.str("algebraic effects"));
                        Spec.thenJsonField("length", Json.int(17))
                    }) ::
                    Spec.scenario("Whitespace-only text is rejected", () -> {
                        let _ = Spec.whenPostJson("/echo", Json.obj(("text", Json.str("   ")) :: Nil));
                        Spec.thenStatus(400);
                        Spec.thenBodyContains("must not be empty")
                    }) ::
                    Nil
                ) ::
                Spec.rule("Theme endpoint sets ambient response headers and cookies",
                    Spec.scenario("Selecting dark theme sets X-Theme header", () -> {
                        let _ = Spec.whenGet("/theme/dark");
                        Spec.thenStatus(200);
                        Spec.thenHeader("X-Theme", "dark");
                        Spec.thenJsonField("theme", Json.str("dark"))
                    }) ::
                    Nil
                ) ::
                Nil
            ) :: Nil
        )
            |> Spec.withVersion("1.0.0")
            |> Spec.withDescription("Living specification for the Weft Hello World starter service.")
            |> Spec.withEndpoints(endpointSpecs())

    def coreApp(): App[{Logger, Clock}] =
        Router.empty()
            |> Router.get("/health", () -> Json.obj(("status", Json.str("ok")) :: Nil))
            |> Router.get("/hello/:name", greet)
            |> Router.post("/echo", echo)
            |> Router.get("/theme/:mode", setTheme)
            |> Router.toApp
            |> Middleware.errorJson
            |> Middleware.timingHeader
            |> Middleware.requestLogger

    pub def runLiveSpecsPure(): SpecReport = {
        let app = coreApp();
        Spec.executeIsolated(
            execOne ->
                run { execOne() }
                    with TestEffects.runSilentLogger
                    with TestEffects.runFixedClock(1000i64),
            app,
            buildSpec()
        )
    }

    ///
    /// Builds the HTTP application with effect row `{Logger, Clock}` (no `IO`!),
    /// including the live editorial Spec UI at `/_specs`.
    ///
    pub def buildApp(): App[{Logger, Clock}] = {
        let portal = SpecUi.make("Hello World API", "1.0.0")
            |> SpecUi.withDescription("Executable specification & OpenAPI reference for Hello World")
            |> SpecUi.withEndpoints(endpointSpecs())
            |> SpecUi.withLiveRunner(runLiveSpecsPure);

        Router.empty()
            |> Router.get("/health", () -> Json.obj(("status", Json.str("ok")) :: Nil))
            |> Router.get("/hello/:name", greet)
            |> Router.post("/echo", echo)
            |> Router.get("/theme/:mode", setTheme)
            |> Router.merge(SpecUi.mountAt("/_specs", portal))
            |> Router.toApp
            |> Middleware.errorJson
            |> Middleware.timingHeader
            |> Middleware.requestLogger
    }

}

def main(): Unit \ IO = {
    use Time.Clock;
    use weft::Weft.App;
    use weft::Weft.Server;
    use weft::Weft.ServerConfig;

    let app = HelloApp.buildApp();
    let ioApp: App[IO] = req ->
        run {
            app(req)
        } with Logger.runWithIO
          with Clock.runWithIO;

    println("Starting Weft Hello World server on http://127.0.0.1:8080");
    println("  Living Specs UI: http://127.0.0.1:8080/_specs");
    println("  Swagger UI:      http://127.0.0.1:8080/_specs/swagger");
    println("Try:");
    println("  curl http://127.0.0.1:8080/health");
    println("  curl 'http://127.0.0.1:8080/hello/Flix?loud=true'");
    println("  curl -X POST http://127.0.0.1:8080/echo -H 'Content-Type: application/json' -d '{\"text\":\"hi weft\"}'");
    println("  curl -i http://127.0.0.1:8080/theme/dark");

    match Server.serve(ServerConfig.local(8080), ioApp) {
        case Ok(())   => ()
        case Err(msg) => println("Server error: ${msg}")
    }
}
