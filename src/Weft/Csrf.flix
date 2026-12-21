pub mod Weft.Csrf {
    use Weft.App
    use Weft.Crypto
    use Weft.Csrf.Config
    use Weft.Handler
    use Weft.HttpError
    use Weft.Method
    use Weft.Multipart
    use Weft.Random
    use Weft.Req
    use Weft.Request
    use Weft.Session
    use Weft.View

    ///
    /// Configuration for synchronizer-token CSRF protection (`Weft.Csrf` & `Middleware.csrf`).
    ///
    pub enum Config {
        case Config({
            fieldName   = String,
            headerName  = String,
            sessionKey  = String,
            checkOrigin = Bool
        })
    }

    ///
    /// Sensible defaults: form field `"_csrf"`, header `"X-CSRF-Token"`,
    /// session key `"_weft_csrf_token"`, and `Origin`/`Sec-Fetch-Site` validation enabled.
    ///
    pub def defaultConfig(): Config =
        Config.Config({
            fieldName   = "_csrf",
            headerName  = "X-CSRF-Token",
            sessionKey  = "_weft_csrf_token",
            checkOrigin = true
        })

    pub def fieldName(cfg: Config): String  = let Config.Config(r) = cfg; r#fieldName
    pub def headerName(cfg: Config): String = let Config.Config(r) = cfg; r#headerName
    pub def sessionKey(cfg: Config): String = let Config.Config(r) = cfg; r#sessionKey
    pub def checkOrigin(cfg: Config): Bool  = let Config.Config(r) = cfg; r#checkOrigin

    pub def withFieldName(name: String, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ fieldName = name | r })

    pub def withHeaderName(name: String, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ headerName = name | r })

    pub def withSessionKey(key: String, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ sessionKey = key | r })

    ///
    /// Enables or disables `Origin` / `Sec-Fetch-Site` defense-in-depth verification on
    /// unsafe requests (enabled by default).
    ///
    pub def withCheckOrigin(flag: Bool, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ checkOrigin = flag | r })

    ///
    /// Returns the active session's CSRF token using `Csrf.defaultConfig()`,
    /// generating and storing a fresh 32-byte token in `Session` if none exists yet.
    ///
    pub def token(): String \ {Session, Random} =
        tokenWith(defaultConfig())

    ///
    /// Returns (or lazily generates and stores) the session's CSRF token using `cfg`.
    ///
    pub def tokenWith(cfg: Config): String \ {Session, Random} = {
        let key = sessionKey(cfg);
        match Session.get(key) {
            case Some(tok) if not String.isEmpty(tok) => tok
            case _ =>
                let fresh = Random.tokenBase64Url(32);
                Session.put(key, fresh);
                fresh
        }
    }

    ///
    /// Generates and stores a fresh CSRF token in `Session` (replacing any prior token),
    /// recommended on login or privilege escalation.
    ///
    pub def rotateToken(): String \ {Session, Random} =
        rotateTokenWith(defaultConfig())

    ///
    /// Like `rotateToken`, using a custom `Csrf.Config`.
    ///
    pub def rotateTokenWith(cfg: Config): String \ {Session, Random} = {
        let fresh = Random.tokenBase64Url(32);
        Session.put(sessionKey(cfg), fresh);
        fresh
    }

    ///
    /// Removes the stored CSRF token from `Session` so the next rendered form generates a fresh one.
    ///
    pub def clearToken(): Unit \ Session =
        clearTokenWith(defaultConfig())

    pub def clearTokenWith(cfg: Config): Unit \ Session =
        Session.remove(sessionKey(cfg))

    ///
    /// Returns `<input type="hidden" name="_csrf" value="...">` for use inside a `Weft.View.form`,
    /// reading (or generating) the active session's CSRF token.
    ///
    pub def hiddenInput(): View \ {Session, Random} =
        hiddenInputWith(defaultConfig())

    ///
    /// Like `hiddenInput`, using a custom `Csrf.Config`.
    ///
    pub def hiddenInputWith(cfg: Config): View \ {Session, Random} =
        hiddenInputForTokenWith(cfg, tokenWith(cfg))

    ///
    /// Pure variant of `hiddenInput` taking an already-fetched CSRF token string.
    ///
    pub def hiddenInputForToken(tok: String): View =
        hiddenInputForTokenWith(defaultConfig(), tok)

    ///
    /// Pure variant of `hiddenInputWith` taking an explicit `Csrf.Config` and CSRF token string.
    ///
    pub def hiddenInputForTokenWith(cfg: Config, tok: String): View =
        View.input(Vector#{
            View.type_("hidden"),
            View.name(fieldName(cfg)),
            View.value(tok)
        })

    ///
    /// Returns `<meta name="csrf-token" content="...">` for `<head>` (ideal for HTMX/JS),
    /// reading (or generating) the active session's CSRF token.
    ///
    pub def metaTag(): View \ {Session, Random} =
        metaTagWith(defaultConfig())

    ///
    /// Like `metaTag`, using a custom `Csrf.Config`.
    ///
    pub def metaTagWith(cfg: Config): View \ {Session, Random} =
        metaTagForToken(tokenWith(cfg))

    ///
    /// Pure variant of `metaTag` taking an already-fetched CSRF token string.
    ///
    pub def metaTagForToken(tok: String): View =
        View.meta("csrf-token", tok)

    ///
    /// Validates CSRF token for the current `Req` against `Session`.
    ///
    /// - Safe HTTP methods (`GET`, `HEAD`, `OPTIONS`, `TRACE`) are allowed without a token.
    /// - Unsafe methods (`POST`, `PUT`, `PATCH`, `DELETE`, ...) must present the session's
    ///   token via the configured header (`X-CSRF-Token`), URL-encoded form field (`_csrf`),
    ///   or `multipart/form-data` field (`_csrf`), verified in constant time.
    /// - Raises `403 Forbidden` via `HttpError` if missing or mismatched.
    ///
    pub def verify(cfg: Config): Unit \ {Req, Session, HttpError} =
        verifyRequest(cfg, Req.current())

    ///
    /// Validates CSRF token for an explicit `Request` against `Session`.
    ///
    pub def verifyRequest(cfg: Config, req: Request): Unit \ {Session, HttpError} =
        if (isSafeMethod(Request.method(req)))
            ()
        else {
            if (checkOrigin(cfg)) verifyOriginHeaders(req) else ();
            let expected = Session.get(sessionKey(cfg))
                |> HttpError.unwrapOr(Weft.Status.forbidden(), "Missing CSRF token in session");
            let submitted = extractSubmittedToken(cfg, req)
                |> HttpError.unwrapOr(Weft.Status.forbidden(), "Missing CSRF token in request");
            if (not String.isEmpty(expected) and Crypto.constantTimeEq(expected, submitted))
                ()
            else
                HttpError.forbidden("Invalid CSRF token")
        }

    def verifyOriginHeaders(req: Request): Unit \ HttpError = {
        let sfsOpt = Request.header("Sec-Fetch-Site", req)
            |> Option.map(s -> String.toLowerCase(String.trim(s)));
        match sfsOpt {
            case Some("cross-site") =>
                HttpError.forbidden("Cross-site request blocked by Sec-Fetch-Site")
            case _ => ()
        };
        match Request.header("Origin", req) {
            case None => ()
            case Some(rawOrigin) =>
                let trimmed = String.trim(rawOrigin);
                if (String.isEmpty(trimmed)) ()
                else if (String.toLowerCase(trimmed) == "null") {
                    // Browsers send `Origin: null` on same-origin form POSTs when a page uses
                    // `Referrer-Policy: no-referrer` or a privacy extension strips the origin.
                    // Allow it ONLY when the browser-enforced `Sec-Fetch-Site: same-origin`
                    // header proves it is not a cross-site or sandboxed-iframe request (the
                    // cryptographic session `_csrf` token is still strictly verified next).
                    if (sfsOpt == Some("same-origin")) ()
                    else HttpError.forbidden("Null Origin header rejected")
                }
                else
                    match Request.header("Host", req) {
                        case None => ()
                        case Some(rawHost) =>
                            let reqHost = normalizeHostPort(rawHost, None);
                            match parseOriginHostPort(trimmed) {
                                case Some(originHost) if originHost == reqHost => ()
                                case _ => HttpError.forbidden("Cross-origin request rejected")
                            }
                    }
        }
    }

    def parseOriginHostPort(origin: String): Option[String] = {
        let lower = String.toLowerCase(String.trim(origin));
        match String.stripPrefix({substr = "https://"}, lower) {
            case Some(rest) =>
                let auth = stripPathFromAuthority(rest);
                if (String.isEmpty(auth)) None else Some(normalizeHostPort(auth, Some("443")))
            case None =>
                match String.stripPrefix({substr = "http://"}, lower) {
                    case Some(rest) =>
                        let auth = stripPathFromAuthority(rest);
                        if (String.isEmpty(auth)) None else Some(normalizeHostPort(auth, Some("80")))
                    case None => None
                }
        }
    }

    def stripPathFromAuthority(s: String): String =
        match String.indexOfLeft({substr = "/"}, s) {
            case Some(i) => String.sliceLeft({end = i}, s)
            case None    => s
        }

    def normalizeHostPort(hostPort: String, defaultPortOpt: Option[String]): String = {
        let lower = String.toLowerCase(String.trim(hostPort));
        match defaultPortOpt {
            case Some(dp) =>
                let suffix = ":${dp}";
                if (String.endsWith({suffix = suffix}, lower))
                    String.dropRight(String.length(suffix), lower)
                else lower
            case None =>
                if (String.endsWith({suffix = ":443"}, lower)) String.dropRight(4, lower)
                else if (String.endsWith({suffix = ":80"}, lower)) String.dropRight(3, lower)
                else lower
        }
    }

    // --- HTTP Middleware ---

    ///
    /// Route middleware enforcing CSRF synchronizer-token verification against `Session`
    /// for unsafe HTTP methods (`POST`, `PUT`, `PATCH`, `DELETE`).
    ///
    pub def routeMiddleware(cfg: Config, h: Handler[ef]): Handler[ef + {Req, Session, HttpError}] = () -> {
        verify(cfg);
        checked_ecast(h())
    }

    ///
    /// Route middleware enforcing CSRF verification with `Csrf.defaultConfig()`.
    ///
    pub def protectRoute(h: Handler[ef]): Handler[ef + {Req, Session, HttpError}] =
        routeMiddleware(defaultConfig(), h)

    ///
    /// App-level middleware enforcing CSRF synchronizer-token verification against `Session`.
    /// Place before `Middleware.errorJson`/`errorHtml` and inside `Session.middleware`.
    ///
    pub def middleware(cfg: Config, app: App[ef]): App[ef + {Session, HttpError}] = req -> {
        verifyRequest(cfg, req);
        checked_ecast(app(req))
    }

    ///
    /// App-level middleware enforcing CSRF verification with `Csrf.defaultConfig()`.
    ///
    pub def protect(app: App[ef]): App[ef + {Session, HttpError}] =
        middleware(defaultConfig(), app)

    // --- Internal Helpers ---

    def isSafeMethod(m: Method): Bool = match m {
        case Method.Get             => true
        case Method.Head            => true
        case Method.Options         => true
        case Method.Custom("TRACE") => true
        case _                      => false
    }

    def extractSubmittedToken(cfg: Config, req: Request): Option[String] =
        match Request.header(headerName(cfg), req) {
            case Some(h) if not String.isEmpty(String.trim(h)) =>
                Some(String.trim(h))
            case _ =>
                let fName = fieldName(cfg);
                match Request.contentType(req) {
                    case Some("multipart/form-data") =>
                        match Multipart.parseRequest(req) {
                            case Ok(form) => Multipart.field(fName, form)
                            case Err(_)   => None
                        }
                    case Some("application/x-www-form-urlencoded") =>
                        Map.get(fName, Request.formParams(req))
                    case None =>
                        Map.get(fName, Request.formParams(req))
                    case _ =>
                        None
                }
        }

}
