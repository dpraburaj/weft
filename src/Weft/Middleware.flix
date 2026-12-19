pub mod Weft.Middleware {
    use Weft.Accept
    use Weft.App
    use Weft.Auth
    use Weft.Body
    use Weft.Cache
    use Weft.Compression
    use Weft.CompressionConfig
    use Weft.CorsConfig
    use Weft.Csrf
    use Weft.CsrfConfig
    use Weft.DbError
    use Weft.Handler
    use Weft.HtmlDoc
    use Weft.HttpClient
    use Weft.HttpError
    use Weft.Json
    use Weft.Jwt
    use Weft.Jwt.JwtClaims
    use Weft.Jwt.JwtValidation
    use Weft.MailError
    use Weft.Method
    use Weft.Metrics
    use Weft.OptionalAuth
    use Weft.Principal
    use Weft.Random
    use Weft.RateLimitConfig
    use Weft.RateLimitDecision
    use Weft.RateLimiter
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Session
    use Weft.SessionConfig
    use Weft.SessionStore
    use Weft.Span
    use Weft.Status
    use Weft.StorageError
    use Weft.TraceContext
    use Weft.Tracing
    use Weft.ValidationError
    use Weft.ValidationErrors
    use Weft.View
    use Time.Clock

    import java.util.Objects
    import java.lang.Throwable

    def rethrow(ex: Throwable): a =
        unsafe IO { throw ex }

    // --- Effect-Discharging App Middleware ---

    ///
    /// Discharges or translates effect(s) on `app` using any standard handler runner
    /// `(Unit -> Response \ ef1) -> Response \ ef2` (alias for `Weft.Layer.provide`).
    ///
    pub def provide(
        runner: (Unit -> Response \ ef1) -> Response \ ef2,
        app: App[ef1]
    ): App[ef2] =
        Weft.Layer.provide(runner, app)

    ///
    /// Discharges `HttpError` by rendering structured JSON error payloads.
    ///
    pub def errorJson(app: App[ef]): App[ef - HttpError] = req ->
        run {
            app(req)
        } with HttpError.runAsJson

    ///
    /// Discharges `HttpError` by rendering plain-text error payloads.
    ///
    pub def errorText(app: App[ef]): App[ef - HttpError] = req ->
        run {
            app(req)
        } with HttpError.runAsText

    ///
    /// Discharges `HttpError` by rendering HTML error pages.
    ///
    pub def errorHtml(app: App[ef]): App[ef - HttpError] = req ->
        run {
            app(req)
        } with HttpError.runAsHtml

    ///
    /// Discharges `HttpError` using a custom `(Status, String) -> Response` renderer.
    ///
    pub def errorWith(render: (Status, String) -> Response \ ef2, app: App[ef1]): App[(ef1 - HttpError) + ef2] = req ->
        run {
            app(req)
        } with HttpError.runWith(render)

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
    /// Like `errorNegotiated`, using custom HTML and JSON error renderers (e.g. a branded
    /// storefront error page for browsers and structured JSON for APIs).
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

    ///
    /// Route-level error middleware discharging `HttpError` as JSON on a specific sub-router
    /// (e.g. `/api/*` always returns JSON errors while storefront routes return HTML).
    ///
    pub def routeErrorJson(h: Handler[ef]): Handler[ef - HttpError] = () ->
        run { h() } with HttpError.runAsJson

    ///
    /// Route-level error middleware discharging `HttpError` as HTML on a specific sub-router.
    ///
    pub def routeErrorHtml(h: Handler[ef]): Handler[ef - HttpError] = () ->
        run { h() } with HttpError.runAsHtml

    ///
    /// Route-level error middleware discharging `HttpError` with a custom renderer.
    ///
    pub def routeErrorWith(
        render: (Status, String) -> Response \ ef2,
        h: Handler[ef1]
    ): Handler[(ef1 - HttpError) + ef2] = () ->
        run { h() } with HttpError.runWith(render)

    ///
    /// Discharges `ValidationError` by rendering structured `422 Unprocessable Entity` JSON
    /// responses containing `"errors": { "<field>": [...] }`.
    ///
    pub def validationErrorJson(app: App[ef]): App[ef - ValidationError] = req ->
        run {
            app(req)
        } with ValidationError.runAsJson

    ///
    /// Discharges `ValidationError` with a custom `ValidationErrors -> Response` renderer.
    ///
    pub def validationErrorWith(
        render: ValidationErrors -> Response \ ef2,
        app: App[ef1]
    ): App[(ef1 - ValidationError) + ef2] = req ->
        run {
            app(req)
        } with ValidationError.runWith(render)

    ///
    /// Discharges `DbError` by translating database errors into `HttpError`:
    /// - `ConstraintViolation` -> `409 Conflict`
    /// - other database failures -> `500 Internal Server Error`
    ///
    /// Place before `Middleware.errorJson` (or `Middleware.errorText`) so database
    /// failures are formatted identically to all other HTTP errors.
    ///
    pub def dbErrorToHttp(app: App[ef]): App[(ef - DbError) + HttpError] = req ->
        run {
            app(req)
        } with DbError.runToHttpError

    ///
    /// Production-safe `DbError` middleware: logs full DB details via `Logger` and returns
    /// redacted `409` / `500` `HttpError` responses without leaking internal SQL/schema messages.
    ///
    pub def dbErrorToHttpSafe(app: App[ef]): App[(ef - DbError) + {HttpError, Logger}] = req ->
        run {
            app(req)
        } with DbError.runToHttpErrorSafe

    ///
    /// Discharges `StorageError` by translating storage failures into `HttpError`
    /// (`NotFound` -> `404`, `InvalidPath` -> `400`, `PermissionDenied` -> `403`, `IoError` -> `500`).
    ///
    pub def storageErrorToHttp(app: App[ef]): App[(ef - StorageError) + HttpError] = req ->
        run {
            app(req)
        } with StorageError.runToHttpError

    ///
    /// Discharges `MailError` by translating mail delivery failures into `502 Bad Gateway` via `HttpError`.
    ///
    pub def mailErrorToHttp(app: App[ef]): App[(ef - MailError) + HttpError] = req ->
        run {
            app(req)
        } with MailError.runToHttpError

    ///
    /// Discharges Flix's standard `Abort` effect, converting any abort into a
    /// `500 Internal Server Error` JSON response.
    ///
    pub def recoverAbort(app: App[ef]): App[ef - Abort] = req ->
        match Abort.runWithResult(() -> app(req)) {
            case Ok(res)  => res
            case Err(msg) =>
                let payload = Json.obj(
                    ("status", Json.int(500)) ::
                    ("reason", Json.str("Internal Server Error")) ::
                    ("error",  Json.str(RichString.toString(msg))) ::
                    Nil
                );
                Json.toResponseWithStatus(Status.internalServerError(), payload)
        }

    ///
    /// Discharges Flix's standard `Abort` effect, logging the abort reason via `Logger`
    /// and returning an `Accept`-negotiated redacted `500 Internal Server Error` response
    /// (HTML for browsers, JSON for API clients).
    ///
    pub def recoverAbortNegotiated(app: App[ef]): App[(ef - Abort) + Logger] = req ->
        match Abort.runWithResult(() -> app(req)) {
            case Ok(res) => res
            case Err(msg) =>
                Logger.fatal("Request aborted on ${Request.method(req)} ${Request.path(req)}: ${RichString.toString(msg)}");
                if (Accept.prefersHtml(req)) {
                    let doc = View.page(
                        "500 Internal Server Error",
                        View.main_(Vector#{
                            View.h1Text("500 Internal Server Error"),
                            View.pText("An unexpected error occurred.")
                        })
                    );
                    HtmlDoc.toResponseWithStatus(Status.internalServerError(), doc)
                } else {
                    let payload = Json.obj(
                        ("status", Json.int(500)) ::
                        ("reason", Json.str("Internal Server Error")) ::
                        ("error",  Json.str("Internal Server Error")) ::
                        Nil
                    );
                    Json.toResponseWithStatus(Status.internalServerError(), payload)
                }
        }

    // --- Effect-Discharging Route Middleware (for `Router.withMiddleware`) ---

    ///
    /// Route middleware that discharges the `Auth` effect by verifying a Bearer token
    /// from `Req`. Raises `401 Unauthorized` via `HttpError` if missing or invalid.
    ///
    /// Use with `Router.withMiddleware(Middleware.bearerAuth(verify))` to protect an
    /// entire sub-router while keeping public routes completely auth-free.
    ///
    pub def bearerAuth(
        verify: String -> Option[Principal] \ ef2,
        h: Handler[ef1]
    ): Handler[(ef1 - Auth) + {Req, HttpError} + ef2] = () ->
        Auth.runWithBearer(verify, h)

    ///
    /// Route middleware discharging `Auth` by verifying an HS256 Bearer JWT against `secret`
    /// and `validation` (using `Clock`), mapping verified claims to a `Principal` via `toPrincipal`.
    ///
    pub def jwtHs256Auth(
        secret: String,
        validation: JwtValidation,
        toPrincipal: JwtClaims -> Option[Principal] \ ef2,
        h: Handler[ef1]
    ): Handler[(ef1 - Auth) + {Req, HttpError, Clock} + ef2] = () ->
        Auth.runWithBearer(token ->
            match Jwt.verifyHs256(secret, validation, token) {
                case Ok(claims) => toPrincipal(claims)
                case Err(_)     => None
            },
            h
        )

    ///
    /// Route middleware discharging `Auth` by verifying a `RS256` / `EdDSA` Bearer JWT
    /// against a cached remote JWKS URL (via `HttpClient` + `Cache` + `Clock`).
    ///
    pub def jwksAuth(
        jwksUrl: String,
        cacheTtlMs: Int64,
        validation: JwtValidation,
        toPrincipal: JwtClaims -> Option[Principal] \ ef2,
        h: Handler[ef1]
    ): Handler[(ef1 - Auth) + {Req, HttpError, HttpClient, Cache, Clock} + ef2] = () ->
        Auth.runWithBearer(token ->
            match Jwt.verifyWithJwksUrl(jwksUrl, cacheTtlMs, validation, token) {
                case Ok(claims) => toPrincipal(claims)
                case Err(_)     => None
            },
            h
        )

    ///
    /// Route middleware that discharges `Auth` from the active `Session`, resolving
    /// the stored user ID via `loadUser` or raising `401 Unauthorized`.
    ///
    pub def sessionAuth(
        loadUser: String -> Option[Principal] \ ef2,
        h: Handler[ef1]
    ): Handler[(ef1 - Auth) + {Session, HttpError} + ef2] = () ->
        Auth.runWithSession(loadUser, h)

    ///
    /// SSR route middleware that discharges `Auth` from the active `Session`, redirecting
    /// unauthenticated users with `303 See Other` to `loginUrl` (instead of raising `401`).
    ///
    pub def sessionAuthOrRedirect(
        loginUrl: String,
        loadUser: String -> Option[Principal] \ ef2,
        h: Handler[ef1]
    ): Handler[(ef1 - Auth) + Session + ef2] = () -> {
        let pOpt = match Session.get(Auth.sessionUserIdKey()) {
            case Some(uid) => loadUser(uid)
            case None      => None
        };
        match pOpt {
            case Some(p) => Auth.runWithPrincipal(p, h)
            case None    => Response.seeOther(loginUrl)
        }
    }

    ///
    /// Route middleware that discharges `OptionalAuth` from the active `Session`
    /// without failing for anonymous visitors.
    ///
    pub def optionalSessionAuth(
        loadUser: String -> Option[Principal] \ ef2,
        h: Handler[ef1]
    ): Handler[(ef1 - OptionalAuth) + Session + ef2] = () ->
        OptionalAuth.runWithSession(loadUser, h)

    ///
    /// Route middleware that discharges `OptionalAuth` from a Bearer token in `Req`
    /// (missing or invalid tokens resolve to `None`).
    ///
    pub def optionalBearerAuth(
        verify: String -> Option[Principal] \ ef2,
        h: Handler[ef1]
    ): Handler[(ef1 - OptionalAuth) + Req + ef2] = () ->
        OptionalAuth.runWithBearer(verify, h)

    ///
    /// Route middleware that enforces CSRF synchronizer-token verification against `Session`
    /// for unsafe HTTP methods (`POST`, `PUT`, `PATCH`, `DELETE`).
    /// Use on SSR sub-routers while keeping webhook/Bearer-API sub-routers CSRF-free.
    ///
    pub def csrf(cfg: CsrfConfig, h: Handler[ef]): Handler[ef + {Req, Session, HttpError}] = () -> {
        Csrf.verify(cfg);
        checked_ecast(h())
    }

    ///
    /// App-level middleware enforcing CSRF synchronizer-token verification against `Session`.
    /// Place before `errorJson`/`errorHtml` and inside `Middleware.session`.
    ///
    pub def csrfApp(cfg: CsrfConfig, app: App[ef]): App[ef + {Session, HttpError}] = req -> {
        Csrf.verifyRequest(cfg, req);
        checked_ecast(app(req))
    }

    ///
    /// App-level middleware discharging the `Session` effect using signed cookies and
    /// `SessionStore`. Place AFTER `errorJson`/`errorHtml` so flashes and session updates
    /// persist across redirects and error responses.
    ///
    pub def session(
        cfg: SessionConfig,
        app: App[ef]
    ): App[(ef - Session) + {SessionStore, Random, Clock}] =
        Session.middleware(cfg, app)

    ///
    /// Route middleware that guards a route or sub-router by requiring a specific role.
    ///
    pub def requireRole(role: String, h: Handler[ef]): Handler[ef + {Auth, HttpError}] = () -> {
        Auth.requireRole(role);
        checked_ecast(h())
    }

    ///
    /// Route middleware that rejects requests whose body exceeds `maxBytes` with
    /// `413 Payload Too Large` via `HttpError`. Useful for tightening or customizing
    /// per-subrouter body caps (e.g. 1 MiB for JSON routes, 20 MiB for uploads).
    ///
    pub def limitBodySize(maxBytes: Int32, h: Handler[ef]): Handler[ef + {Req, HttpError}] = () -> {
        let len = Req.bodyLength();
        if (len > maxBytes)
            HttpError.payloadTooLarge("Request body size (${len} bytes) exceeds limit of ${maxBytes} bytes")
        else
            checked_ecast(h())
    }

    ///
    /// App-level middleware that rejects requests whose body exceeds `maxBytes` with
    /// `413 Payload Too Large` via `HttpError`. Place before `errorJson`/`errorHtml`.
    ///
    pub def maxBodySize(maxBytes: Int32, app: App[ef]): App[ef + HttpError] = req -> {
        let len = Request.bodyLength(req);
        if (len > maxBytes)
            HttpError.payloadTooLarge("Request body size (${len} bytes) exceeds limit of ${maxBytes} bytes")
        else
            checked_ecast(app(req))
    }

    // --- Cross-Cutting HTTP Middleware (Effectful via Flix stdlib `Logger` & `Clock`) ---

    ///
    /// Logs every handled request along with status and elapsed milliseconds using
    /// Flix's standard `Logger` and `Clock` effects.
    ///
    pub def requestLogger(app: App[ef]): App[ef + {Logger, Clock}] = req -> {
        let startMs = Clock.now();
        let res = app(req);
        let elapsedMs = Clock.now() - startMs;
        let m = Request.method(req);
        let p = Request.path(req);
        let st = Response.status(res);
        let msg = "${m} ${p} -> ${st} (${elapsedMs}ms)";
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
    /// automatically correlating `X-Request-Id`, `remote_addr`, and W3C `traceparent`
    /// (`trace_id` / `span_id`) when present on either the request or response.
    ///
    pub def requestLoggerJson(app: App[ef]): App[ef + {Logger, Clock}] =
        requestLoggerJsonWith((_, _) -> Nil, app)

    ///
    /// Like `requestLoggerJson`, allowing callers to attach custom structured JSON fields
    /// derived from `(req, res)` (e.g. `user_agent`, `tenant_id`).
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
            case Some(tp) => TraceContext.parseTraceparent(tp)
            case None     => Option.flatMap(TraceContext.parseTraceparent, Response.header("traceparent", res))
        };
        let baseFields =
            ("ts",             Json.int64(endMs)) ::
            ("level",          Json.str(levelStr)) ::
            ("event",          Json.str("http.request")) ::
            ("method",         Json.str("${Request.method(req)}")) ::
            ("path",           Json.str(Request.path(req))) ::
            ("status",         Json.int(Status.code(st))) ::
            ("duration_ms",    Json.int64(elapsedMs)) ::
            ("response_bytes", Json.int(Response.bodyLength(res))) ::
            Nil;
        let withRid = match reqIdOpt {
            case Some(rid) => ("request_id", Json.str(rid)) :: baseFields
            case None      => baseFields
        };
        let withPeer = match Request.remoteAddr(req) {
            case Some(ip) => ("remote_addr", Json.str(ip)) :: withRid
            case None     => withRid
        };
        let withTrace = match traceCtxOpt {
            case Some(ctx) =>
                ("trace_id", Json.str(TraceContext.traceId(ctx))) ::
                ("span_id",  Json.str(TraceContext.spanId(ctx))) ::
                withPeer
            case None => withPeer
        };
        let extras = extraFields(req, res);
        let encoded = Json.encode(Json.obj(List.append(withTrace, extras)));
        if (Status.isServerError(st))
            Logger.fatal(encoded)
        else if (Status.isClientError(st))
            Logger.warn(encoded)
        else
            Logger.info(encoded);
        res
    }

    ///
    /// Records Prometheus HTTP RED metrics via `Weft.Metrics`:
    /// - `weft_http_requests_in_flight` (gauge)
    /// - `weft_http_requests_total{method,status,status_class}` (counter)
    /// - `weft_http_request_duration_seconds{method,status_class}` (histogram)
    ///
    /// Uses bounded low-cardinality labels (`method`, `status`, `status_class`) by default
    /// to prevent metric cardinality explosion from dynamic URL parameters.
    ///
    /// Place *outside* `errorJson`/`errorHtml`/`recoverAbort` so effect aborts are converted
    /// to HTTP responses before exiting `metrics`; unhandled JVM `Throwable`s still decrement
    /// `weft_http_requests_in_flight` and record a `500`/`5xx` sample before rethrowing.
    ///
    pub def metrics(app: App[ef]): App[ef + {Metrics, Clock}] = req -> {
        let m = "${Request.method(req)}";
        Metrics.incGauge("weft_http_requests_in_flight", Nil);
        let startMs = Clock.now();
        let res = try {
            app(req)
        } catch {
            case ex: Throwable =>
                let elapsedSec = Int64.toFloat64(Int64.max(0i64, Clock.now() - startMs)) / 1000.0;
                Metrics.decGauge("weft_http_requests_in_flight", Nil);
                Metrics.inc("weft_http_requests_total",
                    ("method", m) :: ("status", "500") :: ("status_class", "5xx") :: Nil);
                Metrics.observe("weft_http_request_duration_seconds",
                    ("method", m) :: ("status_class", "5xx") :: Nil, elapsedSec);
                rethrow(ex)
        };
        let elapsedSec = Int64.toFloat64(Int64.max(0i64, Clock.now() - startMs)) / 1000.0;
        Metrics.decGauge("weft_http_requests_in_flight", Nil);
        let code = Status.code(Response.status(res));
        let statusClass = "${code / 100}xx";
        Metrics.inc("weft_http_requests_total",
            ("method", m) :: ("status", "${code}") :: ("status_class", statusClass) :: Nil);
        Metrics.observe("weft_http_request_duration_seconds",
            ("method", m) :: ("status_class", statusClass) :: Nil, elapsedSec);
        res
    }

    ///
    /// Like `metrics`, additionally attaching a normalized `route` label produced by
    /// `normalizePath` (e.g. collapsing numeric/UUID IDs into `:id` to keep cardinality bounded).
    ///
    /// Place *outside* `errorJson`/`errorHtml`/`recoverAbort`; unhandled JVM `Throwable`s still
    /// decrement `weft_http_requests_in_flight` and record a `500`/`5xx` sample before rethrowing.
    ///
    pub def metricsWithPathLabel(
        normalizePath: String -> String \ ef2,
        app: App[ef1]
    ): App[ef1 + ef2 + {Metrics, Clock}] = req -> {
        let m = "${Request.method(req)}";
        let routeLbl = normalizePath(Request.path(req));
        Metrics.incGauge("weft_http_requests_in_flight", Nil);
        let startMs = Clock.now();
        let res = try {
            app(req)
        } catch {
            case ex: Throwable =>
                let elapsedSec = Int64.toFloat64(Int64.max(0i64, Clock.now() - startMs)) / 1000.0;
                Metrics.decGauge("weft_http_requests_in_flight", Nil);
                Metrics.inc("weft_http_requests_total",
                    ("method", m) :: ("route", routeLbl) :: ("status", "500") :: ("status_class", "5xx") :: Nil);
                Metrics.observe("weft_http_request_duration_seconds",
                    ("method", m) :: ("route", routeLbl) :: ("status_class", "5xx") :: Nil, elapsedSec);
                rethrow(ex)
        };
        let elapsedSec = Int64.toFloat64(Int64.max(0i64, Clock.now() - startMs)) / 1000.0;
        Metrics.decGauge("weft_http_requests_in_flight", Nil);
        let code = Status.code(Response.status(res));
        let statusClass = "${code / 100}xx";
        Metrics.inc("weft_http_requests_total",
            ("method", m) :: ("route", routeLbl) :: ("status", "${code}") :: ("status_class", statusClass) :: Nil);
        Metrics.observe("weft_http_request_duration_seconds",
            ("method", m) :: ("route", routeLbl) :: ("status_class", statusClass) :: Nil, elapsedSec);
        res
    }

    ///
    /// Distributed tracing middleware implementing W3C Trace Context (`traceparent`):
    /// - Extracts an inbound `traceparent` header (creating a child span) or generates a
    ///   fresh root trace context via `Random`.
    /// - Propagates the active `traceparent` header on both the incoming `Request` (visible
    ///   to handlers and `requestLoggerJson`) and outgoing `Response`.
    /// - Installs the active `TraceContext` via `Tracing.withContext` so nested `Tracing.inSpan`
    ///   and outbound `Tracing.injectClientRequest` calls link cleanly to the HTTP server span.
    ///
    /// Place *outside* `errorJson`/`errorHtml`/`recoverAbort`; unhandled JVM `Throwable`s still
    /// emit an error server span (`statusOk = false`) before rethrowing.
    ///
    pub def tracing(app: App[ef]): App[ef + {Tracing, Random, Clock}] = req -> {
        let inboundParentOpt = Option.flatMap(TraceContext.parseTraceparent, Request.header("traceparent", req));
        let (spanCtx, parentSpanId) = match inboundParentOpt {
            case Some(parent) => (TraceContext.newChild(parent), Some(TraceContext.spanId(parent)))
            case None         => (TraceContext.newRoot(), None)
        };
        let tp = TraceContext.toTraceparent(spanCtx);
        let tracedReq = Request.withHeader("traceparent", tp, req);
        let methodStr = "${Request.method(req)}";
        let pathStr = Request.path(req);
        let startMs = Clock.now();
        let res = try {
            Tracing.withContext(spanCtx, () -> app(tracedReq))
        } catch {
            case ex: Throwable =>
                let endMs = Clock.now();
                let errMsg = unsafe IO {
                    let rawMsg = ex.getMessage();
                    let cls = ex.getClass().getSimpleName();
                    if (Objects.isNull(rawMsg)) cls else "${cls}: ${rawMsg}"
                };
                let errBaseAttrs =
                    ("http.method", methodStr) ::
                    ("http.target", pathStr) ::
                    ("http.status_code", "500") ::
                    Nil;
                let errAttrs = match Request.header("X-Request-Id", tracedReq) {
                    case Some(rid) => ("request.id", rid) :: errBaseAttrs
                    case None      => errBaseAttrs
                };
                let errSpan = Span.make(
                    "HTTP ${methodStr} ${pathStr}",
                    "server",
                    TraceContext.traceId(spanCtx),
                    TraceContext.spanId(spanCtx),
                    parentSpanId,
                    startMs,
                    endMs,
                    false,
                    Some(errMsg),
                    List.toMap(errAttrs)
                );
                Tracing.recordSpan(errSpan);
                rethrow(ex)
        };
        let endMs = Clock.now();
        let st = Response.status(res);
        let code = Status.code(st);
        let baseAttrs =
            ("http.method", methodStr) ::
            ("http.target", pathStr) ::
            ("http.status_code", "${code}") ::
            Nil;
        let attrsWithRid = match Request.header("X-Request-Id", tracedReq) {
            case Some(rid) => ("request.id", rid) :: baseAttrs
            case None      => baseAttrs
        };
        let isOk = not Status.isServerError(st);
        let errOpt = if (isOk) None else Some("HTTP ${st}");
        let span = Span.make(
            "HTTP ${methodStr} ${pathStr}",
            "server",
            TraceContext.traceId(spanCtx),
            TraceContext.spanId(spanCtx),
            parentSpanId,
            startMs,
            endMs,
            isOk,
            errOpt,
            List.toMap(attrsWithRid)
        );
        Tracing.recordSpan(span);
        Response.withHeader("traceparent", tp, res)
    }

    ///
    /// Measures request duration using Flix's `Clock` effect and injects an
    /// `X-Response-Time: <N>ms` header on the response.
    ///
    pub def timingHeader(app: App[ef]): App[ef + Clock] = req -> {
        let startMs = Clock.now();
        let res = app(req);
        let elapsedMs = Clock.now() - startMs;
        Response.withHeader("X-Response-Time", "${elapsedMs}ms", res)
    }

    ///
    /// Handles CORS preflight `OPTIONS` requests and attaches RFC/Fetch-compliant CORS response headers.
    ///
    /// - Wildcard (`"*"`) emits `Access-Control-Allow-Origin: *` and never combines `*` with
    ///   `Access-Control-Allow-Credentials: true` (per Fetch specification).
    /// - Explicit origin allowlists (`CorsConfig.origins(...)` / `withOrigin`) reflect only
    ///   matching `Origin` headers and emit `Vary: Origin` to prevent cache poisoning.
    /// - Preflight `OPTIONS` requests validate `Access-Control-Request-Method` and
    ///   `Access-Control-Request-Headers` against `allowMethods` and `allowHeaders`, returning
    ///   `403 Forbidden` (without `Access-Control-Allow-*` headers) when disallowed.
    ///
    pub def cors(cfg: CorsConfig, app: App[ef]): App[ef] = req -> {
        let CorsConfig.CorsConfig(c) = cfg;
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
            let base = if (not isWildcard) appendVary("Origin", res) else res;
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

        let isCorsPreflight = Request.method(req) == Method.Options and (isWildcard or Option.nonEmpty(reqOriginOpt));
        if (isCorsPreflight) {
            let allowAllMethods = List.exists(m -> String.trim(m) == "*", c#allowMethods);
            let methodAllowed = match Request.header("Access-Control-Request-Method", req) {
                case None => true
                case Some(reqMeth) =>
                    let upperReq = String.toUpperCase(String.trim(reqMeth));
                    allowAllMethods or List.exists(m -> String.toUpperCase(String.trim(m)) == upperReq, c#allowMethods)
            };
            let allowAllHeaders = List.exists(h -> String.trim(h) == "*", c#allowHeaders);
            let headersAllowed = match Request.header("Access-Control-Request-Headers", req) {
                case None => true
                case Some(rawHdrs) =>
                    if (allowAllHeaders)
                        true
                    else {
                        let reqHdrs = String.splitOn({substr = ","}, rawHdrs)
                            |> List.map(h -> String.toLowerCase(String.trim(h)))
                            |> List.filter(h -> not String.isEmpty(h));
                        List.forAll(rh ->
                            List.exists(ah -> String.toLowerCase(String.trim(ah)) == rh, c#allowHeaders),
                            reqHdrs
                        )
                    }
            };
            let withPreflightVary = r -> {
                let r1 = if (not isWildcard) appendVary("Origin", r) else r;
                r1
                    |> appendVary("Access-Control-Request-Method")
                    |> appendVary("Access-Control-Request-Headers")
            };
            if (Option.isEmpty(matchedOriginOpt) or not methodAllowed or not headersAllowed)
                Response.makeBody(Status.forbidden(), Weft.Headers.empty(), Body.empty()) |> withPreflightVary
            else
                applyCors(Response.noContent()) |> withPreflightVary
        } else {
            applyCors(app(req))
        }
    }

    ///
    /// Attaches common defensive HTTP security headers (`X-Content-Type-Options`,
    /// `X-Frame-Options`, `Referrer-Policy`).
    ///
    pub def securityHeaders(app: App[ef]): App[ef] = req ->
        app(req)
            |> Response.withHeader("X-Content-Type-Options", "nosniff")
            |> Response.withHeader("X-Frame-Options", "DENY")
            |> Response.withHeader("Referrer-Policy", "no-referrer")

    ///
    /// Attaches hardened production HTTP security headers including optional HSTS
    /// (`Strict-Transport-Security`), optional `Content-Security-Policy`, and a restrictive
    /// `Permissions-Policy`.
    ///
    pub def securityHeadersWith(
        hstsMaxAgeSecs: Option[Int32],
        csp: Option[String],
        app: App[ef]
    ): App[ef] = req -> {
        let r0 = app(req)
            |> Response.withHeader("X-Content-Type-Options", "nosniff")
            |> Response.withHeader("X-Frame-Options", "DENY")
            |> Response.withHeader("Referrer-Policy", "no-referrer")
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
    /// Propagates a safe inbound `X-Request-Id` header (or generates a fresh 16-byte random ID),
    /// attaching it to both the incoming `Request` (visible via `Req.header("X-Request-Id")`)
    /// and the outgoing `Response` for distributed tracing and log correlation.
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

    ///
    /// Sets a static response header on every response.
    ///
    pub def addResponseHeader(name: String, value: String, app: App[ef]): App[ef] = req ->
        app(req) |> Response.withHeader(name, value)

    // --- Response Compression Middleware (Gzip / Deflate) ---

    ///
    /// Compresses eligible responses (`>= 256` bytes, compressible `Content-Type`,
    /// non-streaming) using `gzip` or `deflate` based on the request's `Accept-Encoding` header.
    ///
    pub def compress(app: App[ef]): App[ef] =
        compressWith(CompressionConfig.default(), app)

    ///
    /// Like `compress`, using a custom `CompressionConfig`.
    ///
    /// - Preserves/appends `Vary: Accept-Encoding`.
    /// - Skips `HEAD`, `204`, `304`, streaming responses (`Body.Stream`), already-encoded
    ///   responses, non-compressible media types (PNG/JPEG/ZIP/SSE), and bodies smaller
    ///   than `CompressionConfig.minBytes(cfg)`.
    /// - Weakens strong `ETag` headers (`"..."` -> `W/"..."`) per RFC 9110 when transforming the body.
    ///
    pub def compressWith(cfg: CompressionConfig, app: App[ef]): App[ef] = req -> {
        let res = app(req);
        let code = Status.code(Response.status(res));
        let skipStatus = Request.method(req) == Method.Head or code == 204 or code == 304;
        let alreadyEncoded = Option.nonEmpty(Response.header("Content-Encoding", res));
        if (skipStatus or alreadyEncoded or Response.isStream(res))
            res
        else if (not Compression.isCompressibleContentType(Response.header("Content-Type", res)))
            res
        else {
            let minB = CompressionConfig.minBytes(cfg);
            if (not Body.meetsMinBytes(minB, Response.bodyValue(res)))
                res
            else {
                match Compression.negotiateEncoding(cfg, Request.header("Accept-Encoding", req)) {
                    case None =>
                        appendVaryAcceptEncoding(res)
                    case Some(enc) =>
                        let rawBytes = Response.bodyBytes(res);
                        let rawLen = Vector.length(rawBytes);
                        let compressed = if (enc == "gzip")
                            Compression.gzip(rawBytes)
                        else
                            Compression.deflate(rawBytes);
                        if (Vector.length(compressed) >= rawLen)
                            appendVaryAcceptEncoding(res)
                        else {
                            let r1 = res
                                |> Response.withBytes(compressed)
                                |> Response.withHeader("Content-Encoding", enc)
                                |> appendVaryAcceptEncoding;
                            match Response.header("ETag", r1) {
                                case Some(et) => Response.withHeader("ETag", Compression.weakenEtag(et), r1)
                                case None     => r1
                            }
                        }
                }
            }
        }
    }

    def appendVaryAcceptEncoding(res: Response): Response =
        appendVary("Accept-Encoding", res)

    def appendVary(headerToken: String, res: Response): Response =
        let lowerTarget = String.toLowerCase(headerToken);
        match Response.header("Vary", res) {
            case None =>
                Response.withHeader("Vary", headerToken, res)
            case Some(existing) =>
                let already = String.splitOn({substr = ","}, existing)
                    |> List.exists(tok -> {
                        let t = String.toLowerCase(String.trim(tok));
                        t == lowerTarget or t == "*"
                    });
                if (already) res else Response.withHeader("Vary", "${existing}, ${headerToken}", res)
        }

    // --- Rate Limiting / Throttling Middleware ---

    ///
    /// App-level rate-limiting middleware keyed safely by the direct peer socket IP
    /// (`Request.remoteAddr`, falling back to `"unknown"`).
    ///
    /// Does NOT blindly trust spoofable `X-Forwarded-For` / `X-Real-IP` headers.
    /// If running behind a reverse proxy (Nginx/Caddy/ALB), use `Middleware.throttleTrustedProxy`.
    ///
    /// Attaches `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and `X-RateLimit-Reset` to every
    /// response, and returns `429 Too Many Requests` with `Retry-After` when exceeded
    /// (content-negotiated HTML vs JSON via `Accept`).
    ///
    pub def throttle(cfg: RateLimitConfig, app: App[ef]): App[ef + {RateLimiter, Clock}] =
        throttleBy(cfg, defaultThrottleKey, app)

    ///
    /// App-level rate-limiting middleware for deployments behind known reverse proxies.
    /// Only inspects `X-Forwarded-For` / `X-Real-IP` when `Request.remoteAddr` matches an
    /// entry in `trustedProxies` (e.g. `"127.0.0.1" :: "10.0.0.1" :: Nil`); otherwise uses
    /// the direct socket peer IP to prevent header spoofing.
    ///
    pub def throttleTrustedProxy(
        trustedProxies: List[String],
        cfg: RateLimitConfig,
        app: App[ef]
    ): App[ef + {RateLimiter, Clock}] =
        throttleBy(cfg, req -> Option.getWithDefault("unknown", Request.clientIp(trustedProxies, req)), app)

    ///
    /// App-level rate-limiting middleware using a custom key extractor `keyFn`
    /// (e.g. per API key, per route + IP, or per tenant).
    ///
    pub def throttleBy(
        cfg: RateLimitConfig,
        keyFn: Request -> String \ ef2,
        app: App[ef1]
    ): App[ef1 + ef2 + {RateLimiter, Clock}] = req -> {
        let key = keyFn(req);
        let decision = RateLimiter.check(cfg, key);
        if (RateLimitDecision.isAllowed(decision)) {
            let res = app(req);
            RateLimitDecision.applyHeaders(decision, res)
        } else {
            tooManyRequestsResponse(req, decision)
        }
    }

    ///
    /// Route-level rate-limiting middleware for `Router.withMiddleware`.
    /// `keyFn` may use any active effects (such as `Req` or `Auth.userId()`).
    ///
    pub def throttleRoute(
        cfg: RateLimitConfig,
        keyFn: Unit -> String \ ef2,
        h: Handler[ef1]
    ): Handler[ef1 + ef2 + {Req, RateLimiter, Clock}] = () -> {
        let key = keyFn();
        let decision = RateLimiter.check(cfg, key);
        if (RateLimitDecision.isAllowed(decision)) {
            let res = checked_ecast(h());
            RateLimitDecision.applyHeaders(decision, res)
        } else {
            tooManyRequestsResponse(Req.request(), decision)
        }
    }

    def defaultThrottleKey(req: Request): String =
        Option.getWithDefault("unknown", Request.remoteAddr(req))

    def tooManyRequestsResponse(req: Request, decision: RateLimitDecision): Response = {
        let secs = RateLimitDecision.retryAfterSeconds(decision);
        let msg = "Too many requests. Please retry after ${secs}s.";
        let base = if (Accept.prefersHtml(req)) {
            let doc = View.page(
                "429 Too Many Requests",
                View.main_(Vector#{
                    View.h1Text("429 Too Many Requests"),
                    View.pText(msg)
                })
            );
            HtmlDoc.toResponseWithStatus(Status.tooManyRequests(), doc)
        } else {
            let payload = Json.obj(
                ("status",       Json.int(429)) ::
                ("reason",       Json.str("Too Many Requests")) ::
                ("error",        Json.str(msg)) ::
                ("retryAfterMs", Json.int64(RateLimitDecision.retryAfterMs(decision))) ::
                Nil
            );
            Json.toResponseWithStatus(Status.tooManyRequests(), payload)
        };
        RateLimitDecision.applyHeaders(decision, base)
    }

}
