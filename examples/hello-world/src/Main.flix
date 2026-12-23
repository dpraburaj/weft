mod HelloApp {
    use Time.Clock
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JBool, JObject, JString}
    use Util.Json.ToJson
    use weft::Weft.App
    use weft::Weft.Codec
    use weft::Weft.Cookie
    use weft::Weft.Endpoint
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.HttpError
    use weft::Weft.IntoResponse
    use weft::Weft.IntoResponse.WithStatus
    use weft::Weft.Middleware
    use weft::Weft.OpenApi
    use weft::Weft.Req
    use weft::Weft.Res
    use weft::Weft.Router
    use weft::Weft.Status

    ///
    /// GET /hello/:name?loud=true
    ///
    def greet(): Json \ {Req, HttpError} = {
        let name = Req.requireParam("name");
        let loud = Req.queryParam("loud") == Some("true");
        let raw = "Hello, ${name}!";
        let message = if (loud) String.toUpperCase(raw) else raw;
        JObject(Map#{
            "message" => JString(message),
            "loud"    => JBool(loud)
        })
    }

    ///
    /// POST /echo  {"text": "..."}
    ///
    def echo(): WithStatus[Json] \ {Req, HttpError} = {
        let body = Req.jsonBody();
        let text = HttpError.fromResult(Status.badRequest(), FromJson.decodeAtKey("text", body)) |> String.trim;
        HttpError.ensure(not String.isEmpty(text), Status.badRequest(), "Field 'text' must not be empty");
        IntoResponse.withStatus(
            Status.created(),
            JObject(Map#{
                "echo"   => JString(text),
                "length" => ToJson.toJson(String.length(text))
            })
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
        JObject(Map#{"theme" => JString(mode)})
    }

    ///
    /// Optional OpenAPI / route-coverage metadata for this service.
    ///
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

    ///
    /// Builds the HTTP application with effect row `{Logger, Clock}` (no `IO`!).
    ///
    pub def buildApp(): App[{Logger, Clock}] =
        Router.empty()
            |> Router.get("/health", () -> JObject(Map#{"status" => JString("ok")}))
            |> Router.get("/hello/:name", greet)
            |> Router.post("/echo", echo)
            |> Router.get("/theme/:mode", setTheme)
            |> Router.toApp
            |> Middleware.errorJson
            |> Middleware.timingHeader
            |> Middleware.requestLogger

}

def main(): Unit \ IO = {
    use Time.Clock;
    use weft::Weft.App;
    use weft::Weft.BehaviorUi;
    use weft::Weft.Server;
    use weft::Weft.ServerConfig;

    let app = HelloApp.buildApp();
    let baseIoApp: App[IO] = req ->
        run {
            app(req)
        } with Logger.runWithIO
          with Clock.runWithIO;
    let portal = BehaviorUi.make("Hello World API", "1.0.0")
        |> BehaviorUi.withEndpoints(HelloApp.endpointSpecs());
    let ioApp = BehaviorUi.serve(portal, baseIoApp);

    println("Starting Weft Hello World server on http://127.0.0.1:8080");
    println("  Behaviors: http://127.0.0.1:8080/_behaviors  ·  API Docs: http://127.0.0.1:8080/_docs/swagger");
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
