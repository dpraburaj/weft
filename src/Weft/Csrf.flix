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
            fieldName  = String,
            headerName = String,
            sessionKey = String
        })
    }

    ///
    /// Sensible defaults: form field `"_csrf"`, header `"X-CSRF-Token"`,
    /// and session key `"_weft_csrf_token"`.
    ///
    pub def defaultConfig(): Config =
        Config.Config({
            fieldName  = "_csrf",
            headerName = "X-CSRF-Token",
            sessionKey = "_weft_csrf_token"
        })

    pub def fieldName(cfg: Config): String  = let Config.Config(r) = cfg; r#fieldName
    pub def headerName(cfg: Config): String = let Config.Config(r) = cfg; r#headerName
    pub def sessionKey(cfg: Config): String = let Config.Config(r) = cfg; r#sessionKey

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
            let expected = Session.get(sessionKey(cfg))
                |> HttpError.unwrapOr(Weft.Status.forbidden(), "Missing CSRF token in session");
            let submitted = extractSubmittedToken(cfg, req)
                |> HttpError.unwrapOr(Weft.Status.forbidden(), "Missing CSRF token in request");
            if (not String.isEmpty(expected) and Crypto.constantTimeEq(expected, submitted))
                ()
            else
                HttpError.forbidden("Invalid CSRF token")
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
