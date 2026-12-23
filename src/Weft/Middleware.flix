pub mod Weft.Middleware {
    use Time.Clock
    use Util.Json
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use Weft.Accept
    use Weft.App
    use Weft.DbError
    use Weft.Handler
    use Weft.HttpError
    use Weft.MailError
    use Weft.Random
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Status
    use Weft.StorageError
    use Weft.Tracing
    use Weft.ValidationError
    use Weft.ValidationError.ValidationErrors

    // --- Error & Effect-Translation Middleware ---

    /// Discharges `HttpError` by rendering structured JSON error payloads.
    pub def errorJson(app: App[ef]): App[ef - HttpError] = req ->
        run { app(req) } with HttpError.runAsJson

    /// Discharges `HttpError` by rendering plain-text error payloads.
    pub def errorText(app: App[ef]): App[ef - HttpError] = req ->
        run { app(req) } with HttpError.runAsText

    /// Discharges `HttpError` by rendering HTML error pages.
    pub def errorHtml(app: App[ef]): App[ef - HttpError] = req ->
        run { app(req) } with HttpError.runAsHtml

    /// Discharges `HttpError` using a custom `(Status, String) -> Response` renderer.
    pub def errorWith(render: (Status, String) -> Response \ ef2, app: App[ef1]): App[(ef1 - HttpError) + ef2] = req ->
        run { app(req) } with HttpError.runWith(render)

    ///
    /// Discharges `HttpError` using HTTP `Accept` content negotiation:
    /// renders HTML error pages for browser requests (`Accept.prefersHtml`) and
    /// structured JSON error payloads for API clients.
    ///
    pub def errorNegotiated(app: App[ef]): App[ef - HttpError] = req ->
        if (Accept.prefersHtml(req))
            run { app(req) } with HttpError.runAsHtml
        else
            run { app(req) } with HttpError.runAsJson

    ///
    /// Like `errorNegotiated`, using custom HTML and JSON error renderers.
    ///
    pub def errorNegotiatedWith(
        renderHtml: (Status, String) -> Response \ ef2,
        renderJson: (Status, String) -> Response \ ef2,
        app: App[ef1]
    ): App[(ef1 - HttpError) + ef2] = req ->
        if (Accept.prefersHtml(req))
            run { app(req) } with HttpError.runWith(renderHtml)
        else
            run { app(req) } with HttpError.runWith(renderJson)

    /// Route-level error middleware discharging `HttpError` as JSON on a sub-router.
    pub def routeErrorJson(h: Handler[ef]): Handler[ef - HttpError] = () ->
        run { h() } with HttpError.runAsJson

    /// Route-level error middleware discharging `HttpError` as HTML on a sub-router.
    pub def routeErrorHtml(h: Handler[ef]): Handler[ef - HttpError] = () ->
        run { h() } with HttpError.runAsHtml

    /// Route-level error middleware discharging `HttpError` with a custom renderer.
    pub def routeErrorWith(
        render: (Status, String) -> Response \ ef2,
        h: Handler[ef1]
    ): Handler[(ef1 - HttpError) + ef2] = () ->
        run { h() } with HttpError.runWith(render)

    /// Discharges `ValidationError` by rendering structured `422 Unprocessable Entity` JSON.
    pub def validationErrorJson(app: App[ef]): App[ef - ValidationError] = req ->
        run { app(req) } with ValidationError.runAsJson

    /// Route-level middleware discharging `ValidationError` as `422` JSON on a sub-router.
    pub def routeValidationErrorJson(h: Handler[ef]): Handler[ef - ValidationError] = () ->
        run { h() } with ValidationError.runAsJson

    /// Discharges `ValidationError` with a custom `ValidationErrors -> Response` renderer.
    pub def validationErrorWith(
        render: ValidationErrors -> Response \ ef2,
        app: App[ef1]
    ): App[(ef1 - ValidationError) + ef2] = req ->
        run { app(req) } with ValidationError.runWith(render)

    /// Translates `DbError` into `HttpError` (`ConstraintViolation` -> `409`, other -> `500`).
    pub def dbErrorToHttp(app: App[ef]): App[(ef - DbError) + HttpError] = req ->
        run { app(req) } with DbError.runToHttpError

    /// Production-safe `DbError` middleware: logs full DB details via `Logger` and redacts responses.
    pub def dbErrorToHttpSafe(app: App[ef]): App[(ef - DbError) + {HttpError, Logger}] = req ->
        run { app(req) } with DbError.runToHttpErrorSafe

    /// Translates `StorageError` into `HttpError` (`404`/`400`/`403`/`500`).
    pub def storageErrorToHttp(app: App[ef]): App[(ef - StorageError) + HttpError] = req ->
        run { app(req) } with StorageError.runToHttpError

    /// Translates `MailError` into `502 Bad Gateway` via `HttpError`.
    pub def mailErrorToHttp(app: App[ef]): App[(ef - MailError) + HttpError] = req ->
        run { app(req) } with MailError.runToHttpError

    /// Discharges Flix's `Abort` effect, converting any abort into a `500 Internal Server Error` JSON response.
    pub def recoverAbort(app: App[ef]): App[ef - Abort] = req ->
        match Abort.runWithResult(() -> app(req)) {
            case Ok(res)  => res
            case Err(msg) => HttpError.renderJson(Status.internalServerError(), RichString.toString(msg))
        }

    ///
    /// Discharges `Abort`, logging the reason via `Logger` and returning a redacted
    /// `Accept`-negotiated `500 Internal Server Error` response (HTML for browsers, JSON for APIs).
    ///
    pub def recoverAbortNegotiated(app: App[ef]): App[(ef - Abort) + Logger] = req ->
        match Abort.runWithResult(() -> app(req)) {
            case Ok(res) => res
            case Err(msg) =>
                Logger.fatal("Request aborted on ${Request.method(req)} ${Request.path(req)}: ${RichString.toString(msg)}");
                if (Accept.prefersHtml(req))
                    HttpError.renderHtml(Status.internalServerError(), "An unexpected error occurred.")
                else
                    HttpError.renderJson(Status.internalServerError(), "Internal Server Error")
        }

    // --- Body Size Caps ---

    /// Route middleware rejecting bodies exceeding `maxBytes` with `413 Payload Too Large`.
    pub def limitBodySize(maxBytes: Int32, h: Handler[ef]): Handler[ef + {Req, HttpError}] = () -> {
        let len = Req.bodyLength();
        if (len > maxBytes)
            HttpError.payloadTooLarge("Request body size (${len} bytes) exceeds limit of ${maxBytes} bytes")
        else
            checked_ecast(h())
    }

    /// App-level middleware rejecting bodies exceeding `maxBytes` with `413 Payload Too Large`.
    pub def maxBodySize(maxBytes: Int32, app: App[ef]): App[ef + HttpError] = req -> {
        let len = Request.bodyLength(req);
        if (len > maxBytes)
            HttpError.payloadTooLarge("Request body size (${len} bytes) exceeds limit of ${maxBytes} bytes")
        else
            checked_ecast(app(req))
    }

    // --- Cross-Cutting HTTP Pipeline Middleware ---

    /// Logs every handled request along with status and elapsed milliseconds via `Logger` & `Clock`.
    pub def requestLogger(app: App[ef]): App[ef + {Logger, Clock}] = req -> {
        let startMs = Clock.now();
        let res = app(req);
        let elapsedMs = Clock.now() - startMs;
        let st = Response.status(res);
        let msg = "${Request.method(req)} ${Request.path(req)} -> ${st} (${elapsedMs}ms)";
        if (Status.isServerError(st))
            Logger.fatal(msg)
        else if (Status.isClientError(st))
            Logger.warn(msg)
        else
            Logger.info(msg);
        res
    }

    ///
    /// Emits a structured RFC 8259 JSON log entry for every HTTP request via `Logger`,
    /// correlating `X-Request-Id`, `remote_addr`, and W3C `traceparent` when present.
    ///
    pub def requestLoggerJson(app: App[ef]): App[ef + {Logger, Clock}] =
        requestLoggerJsonWith((_, _) -> Nil, app)

    ///
    /// Like `requestLoggerJson`, allowing callers to attach custom structured JSON fields.
    ///
    pub def requestLoggerJsonWith(
        extraFields: (Request, Response) -> List[(String, Json)] \ ef2,
        app: App[ef1]
    ): App[ef1 + ef2 + {Logger, Clock}] = req -> {
        let startMs = Clock.now();
        let res = app(req);
        let endMs = Clock.now();
        let elapsedMs = Int64.max(0i64, endMs - startMs);
        let st = Response.status(res);
        let levelStr =
            if (Status.isServerError(st)) "error"
            else if (Status.isClientError(st)) "warn"
            else "info";
        let reqIdOpt = match Request.header("X-Request-Id", req) {
            case Some(rid) => Some(rid)
            case None      => Response.header("X-Request-Id", res)
        };
        let traceCtxOpt = match Request.header("traceparent", req) {
            case Some(tp) => Tracing.parseTraceparent(tp)
            case None     => Option.flatMap(Tracing.parseTraceparent, Response.header("traceparent", res))
        };
        let baseFields =
            ("ts",             ToJson.toJson(endMs)) ::
            ("level",          JString(levelStr)) ::
            ("event",          JString("http.request")) ::
            ("method",         JString("${Request.method(req)}")) ::
            ("path",           JString(Request.path(req))) ::
            ("status",         ToJson.toJson(Status.code(st))) ::
            ("duration_ms",    ToJson.toJson(elapsedMs)) ::
            ("response_bytes", ToJson.toJson(Response.bodyLength(res))) ::
            Nil;
        let withRid = match reqIdOpt {
            case Some(rid) => ("request_id", JString(rid)) :: baseFields
            case None      => baseFields
        };
        let withPeer = match Request.remoteAddr(req) {
            case Some(ip) => ("remote_addr", JString(ip)) :: withRid
            case None     => withRid
        };
        let withTrace = match traceCtxOpt {
            case Some(ctx) =>
                ("trace_id", JString(Tracing.traceId(ctx))) ::
                ("span_id",  JString(Tracing.spanId(ctx))) ::
                withPeer
            case None => withPeer
        };
        let encoded = Json.toCompactString(JObject(List.toMap(List.append(withTrace, extraFields(req, res)))));
        if (Status.isServerError(st))
            Logger.fatal(encoded)
        else if (Status.isClientError(st))
            Logger.warn(encoded)
        else
            Logger.info(encoded);
        res
    }

    /// Measures request duration using `Clock` and injects `X-Response-Time: <N>ms`.
    pub def timingHeader(app: App[ef]): App[ef + Clock] = req -> {
        let startMs = Clock.now();
        let res = app(req);
        Response.withHeader("X-Response-Time", "${Clock.now() - startMs}ms", res)
    }

    /// Attaches defensive HTTP security headers (`X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`).
    pub def securityHeaders(app: App[ef]): App[ef] = req ->
        app(req)
            |> Response.withHeader("X-Content-Type-Options", "nosniff")
            |> Response.withHeader("X-Frame-Options", "DENY")
            |> Response.withHeader("Referrer-Policy", "strict-origin-when-cross-origin")

    ///
    /// Attaches hardened production security headers including optional HSTS, optional CSP,
    /// and a restrictive `Permissions-Policy`.
    ///
    pub def securityHeadersWith(
        hstsMaxAgeSecs: Option[Int32],
        csp: Option[String],
        app: App[ef]
    ): App[ef] = req -> {
        let r0 = securityHeaders(app)(req)
            |> Response.withHeader("Permissions-Policy", "geolocation=(), microphone=(), camera=()");
        let r1 = match hstsMaxAgeSecs {
            case Some(secs) if secs > 0 =>
                Response.withHeader("Strict-Transport-Security", "max-age=${secs}; includeSubDomains", r0)
            case _ => r0
        };
        match csp {
            case Some(policy) if not String.isEmpty(String.trim(policy)) =>
                Response.withHeader("Content-Security-Policy", policy, r1)
            case _ => r1
        }
    }

    ///
    /// Propagates a safe inbound `X-Request-Id` header (or generates a fresh 16-byte random ID)
    /// onto both the incoming `Request` and outgoing `Response`.
    ///
    pub def requestId(app: App[ef]): App[ef + Random] = req -> {
        let rid = match Request.header("X-Request-Id", req) {
            case Some(existing) if isValidRequestId(existing) => String.trim(existing)
            case _                                            => Random.tokenBase64Url(16)
        };
        let reqWithId = Request.withHeader("X-Request-Id", rid, req);
        app(reqWithId) |> Response.withHeader("X-Request-Id", rid)
    }

    def isValidRequestId(raw: String): Bool = {
        let s = String.trim(raw);
        let len = String.length(s);
        if (len == 0 or len > 128)
            false
        else {
            def loop(i: Int32): Bool =
                if (i >= len) true
                else {
                    let c = String.charAt(i, s);
                    if (Char.isLetterOrDigit(c) or c == '-' or c == '_' or c == '.')
                        loop(i + 1)
                    else
                        false
                };
            loop(0)
        }
    }

    /// Sets a static response header on every response.
    pub def addResponseHeader(name: String, value: String, app: App[ef]): App[ef] = req ->
        app(req) |> Response.withHeader(name, value)

}
