pub mod Weft.Cors {
    use Weft.App
    use Weft.Body
    use Weft.Cors.Config
    use Weft.Headers
    use Weft.Method
    use Weft.Request
    use Weft.Response
    use Weft.Status

    ///
    /// Configuration for Cross-Origin Resource Sharing (`Cors.middleware`).
    ///
    pub enum Config {
        case Config({
            allowOrigins     = List[String],
            allowMethods     = List[String],
            allowHeaders     = List[String],
            exposeHeaders    = List[String],
            allowCredentials = Bool,
            maxAgeSeconds    = Option[Int32]
        })
    }

    ///
    /// A permissive CORS configuration (`Access-Control-Allow-Origin: *`, credentials disabled)
    /// suitable for local development and public unauthenticated APIs.
    ///
    pub def permissive(): Config =
        Config.Config({
            allowOrigins     = "*" :: Nil,
            allowMethods     = "GET" :: "POST" :: "PUT" :: "PATCH" :: "DELETE" :: "OPTIONS" :: Nil,
            allowHeaders     = "Content-Type" :: "Authorization" :: "X-Requested-With" :: Nil,
            exposeHeaders    = Nil,
            allowCredentials = false,
            maxAgeSeconds    = Some(86400)
        })

    ///
    /// Creates a production CORS configuration restricted to an explicit origin allowlist
    /// (e.g. `"https://app.example.com" :: "https://admin.example.com" :: Nil`).
    ///
    pub def origins(allowed: List[String]): Config =
        permissive() |> withOrigins(allowed)

    pub def withOrigin(origin: String, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ allowOrigins = origin :: Nil | r })

    pub def withOrigins(allowed: List[String], cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ allowOrigins = allowed | r })

    pub def withMethods(ms: List[String], cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ allowMethods = ms | r })

    pub def withHeaders(hs: List[String], cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ allowHeaders = hs | r })

    pub def withExposeHeaders(hs: List[String], cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ exposeHeaders = hs | r })

    pub def withCredentials(flag: Bool, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ allowCredentials = flag | r })

    pub def withMaxAgeSeconds(secs: Int32, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ maxAgeSeconds = Some(Int32.max(0, secs)) | r })

    ///
    /// Handles CORS preflight `OPTIONS` requests and attaches RFC/Fetch-compliant CORS headers.
    ///
    /// - Wildcard (`"*"`) emits `Access-Control-Allow-Origin: *` and never combines `*` with
    ///   `Access-Control-Allow-Credentials: true` (per Fetch specification).
    /// - Explicit origin allowlists (`Cors.origins(...)` / `withOrigin`) reflect only matching
    ///   `Origin` headers and emit `Vary: Origin` to prevent cache poisoning.
    /// - Preflight `OPTIONS` requests validate `Access-Control-Request-Method` and
    ///   `Access-Control-Request-Headers` against `allowMethods` and `allowHeaders`, returning
    ///   `403 Forbidden` (without `Access-Control-Allow-*` headers) when disallowed.
    ///
    pub def middleware(cfg: Config, app: App[ef]): App[ef] = req -> {
        let Config.Config(c) = cfg;
        let isWildcard = List.exists(o -> o == "*", c#allowOrigins);
        let reqOriginOpt = Request.header("Origin", req);
        let matchedOriginOpt = if (isWildcard) {
            Some("*")
        } else {
            match reqOriginOpt {
                case Some(origin) =>
                    if (List.exists(allowed -> allowed == origin, c#allowOrigins))
                        Some(origin)
                    else
                        None
                case None =>
                    None
            }
        };

        def applyCors(res) = {
            let base = if (not isWildcard) Response.appendVary("Origin", res) else res;
            match matchedOriginOpt {
                case None => base
                case Some(allowVal) =>
                    let r1 = base
                        |> Response.withHeader("Access-Control-Allow-Origin", allowVal)
                        |> Response.withHeader("Access-Control-Allow-Methods", String.intercalate(", ", c#allowMethods))
                        |> Response.withHeader("Access-Control-Allow-Headers", String.intercalate(", ", c#allowHeaders));
                    let r2 = if (List.isEmpty(c#exposeHeaders)) r1
                        else Response.withHeader("Access-Control-Expose-Headers", String.intercalate(", ", c#exposeHeaders), r1);
                    let r3 = if (c#allowCredentials and allowVal != "*")
                        Response.withHeader("Access-Control-Allow-Credentials", "true", r2)
                        else r2;
                    match c#maxAgeSeconds {
                        case Some(secs) => Response.withHeader("Access-Control-Max-Age", "${secs}", r3)
                        case None       => r3
                    }
            }
        };

        let reqMethodOpt = Request.header("Access-Control-Request-Method", req);
        // True CORS preflight requires OPTIONS + Origin + Access-Control-Request-Method
        // (wildcard configs also respond to bare OPTIONS without Origin for public APIs).
        let isCorsPreflight =
            Request.method(req) == Method.Options and (
                (Option.nonEmpty(reqOriginOpt) and Option.nonEmpty(reqMethodOpt)) or
                (isWildcard and Option.isEmpty(reqOriginOpt) and Option.isEmpty(reqMethodOpt))
            );
        if (isCorsPreflight) {
            let allowAllMethods = List.exists(m -> String.trim(m) == "*", c#allowMethods);
            let methodAllowed = match reqMethodOpt {
                case None => true
                case Some(reqMeth) =>
                    let upperReq = String.toUpperCase(String.trim(reqMeth));
                    allowAllMethods or List.exists(m -> String.toUpperCase(String.trim(m)) == upperReq, c#allowMethods)
            };
            let allowAllHeaders = List.exists(h -> String.trim(h) == "*", c#allowHeaders);
            let rawReqHdrLines = Headers.getAll("Access-Control-Request-Headers", Request.headers(req));
            let headersAllowed =
                if (List.isEmpty(rawReqHdrLines) or allowAllHeaders)
                    true
                else {
                    let reqHdrs = rawReqHdrLines
                        |> List.flatMap(raw -> String.splitOn({substr = ","}, raw))
                        |> List.map(h -> String.toLowerCase(String.trim(h)))
                        |> List.filter(h -> not String.isEmpty(h));
                    List.forAll(rh ->
                        List.exists(ah -> String.toLowerCase(String.trim(ah)) == rh, c#allowHeaders),
                        reqHdrs
                    )
                };
            let withPreflightVary = r -> {
                let r1 = if (not isWildcard) Response.appendVary("Origin", r) else r;
                r1
                    |> Response.appendVary("Access-Control-Request-Method")
                    |> Response.appendVary("Access-Control-Request-Headers")
            };
            if (Option.isEmpty(matchedOriginOpt) or not methodAllowed or not headersAllowed)
                Response.makeBody(Status.forbidden(), Headers.empty(), Body.empty()) |> withPreflightVary
            else
                applyCors(Response.noContent()) |> withPreflightVary
        } else {
            applyCors(app(req))
        }
    }

}
