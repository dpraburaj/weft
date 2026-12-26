pub mod Weft.Tracing {
    use Time.Clock
    use Util.Json
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use Weft.App
    use Weft.Db
    use Weft.DbError
    use Weft.HttpClient
    use Weft.HttpClient.ClientRequest
    use Weft.HttpError
    use Weft.Job
    use Weft.JobQueue
    use Weft.Random
    use Weft.Request
    use Weft.Response
    use Weft.Sql.Dialect
    use Weft.Status
    use Weft.Tracing
    use Weft.Tracing.Span
    use Weft.Tracing.TraceContext

    import java.util.Objects
    import java.lang.Throwable

    ///
    /// Algebraic effect for distributed tracing with W3C Trace Context propagation.
    ///
    /// Handlers:
    /// - `Tracing.runRecording` (100% pure region-scoped span capture for zero-IO tests)
    /// - `Tracing.runNoop` (zero-overhead no-op handler)
    /// - `Tracing.runLogging` (emits completed spans as structured JSON via `Logger`)
    /// - `Tracing.runWithExporter` (pluggable span exporter, e.g. OTLP over `HttpClient`)
    ///
    pub eff Tracing {
        def currentContext(): Option[TraceContext]
        def recordSpan(span: Span): Unit
    }

    // --- TraceContext ---

    ///
    /// Immutable W3C Trace Context (`traceparent`) carrying a 16-byte trace ID (32 lowercase hex),
    /// an 8-byte span ID (16 lowercase hex), and an 8-bit trace-flags field (2 lowercase hex,
    /// e.g. `"01"` for sampled).
    ///
    pub enum TraceContext {
        case TraceContext({
            traceId = String,
            spanId  = String,
            flags   = String
        })
    }

    instance Eq[TraceContext] {
        pub def eq(a: TraceContext, b: TraceContext): Bool =
            let TraceContext.TraceContext(x) = a;
            let TraceContext.TraceContext(y) = b;
            x#traceId == y#traceId and x#spanId == y#spanId and x#flags == y#flags
    }

    instance ToString[TraceContext] {
        pub def toString(ctx: TraceContext): String = toTraceparent(ctx)
    }

    ///
    /// Immutable completed distributed tracing span (OTLP-friendly model).
    ///
    pub enum Span {
        case Span({
            name         = String,
            kind         = String,
            traceId      = String,
            spanId       = String,
            parentSpanId = Option[String],
            startMs      = Int64,
            endMs        = Int64,
            statusOk     = Bool,
            errorMessage = Option[String],
            attributes   = Map[String, String]
        })
    }

    instance Eq[Span] {
        pub def eq(a: Span, b: Span): Bool =
            let Span.Span(x) = a;
            let Span.Span(y) = b;
            x#name == y#name and
            x#kind == y#kind and
            x#traceId == y#traceId and
            x#spanId == y#spanId and
            x#parentSpanId == y#parentSpanId and
            x#startMs == y#startMs and
            x#endMs == y#endMs and
            x#statusOk == y#statusOk and
            x#errorMessage == y#errorMessage and
            x#attributes == y#attributes
    }

    pub def traceId(ctx: TraceContext): String = let TraceContext.TraceContext(r) = ctx; r#traceId
    pub def spanId(ctx: TraceContext): String  = let TraceContext.TraceContext(r) = ctx; r#spanId
    pub def flags(ctx: TraceContext): String   = let TraceContext.TraceContext(r) = ctx; r#flags

    ///
    /// Returns `true` if the W3C sampled flag (bit 0) is set (`flags` ends with odd hex digit).
    ///
    pub def isSampled(ctx: TraceContext): Bool = {
        let f = flags(ctx);
        if (String.length(f) == 2)
            match hexDigitVal(String.charAt(1, f)) {
                case Some(n) => Int32.bitwiseAnd(n, 1) == 1
                case None    => false
            }
        else
            false
    }

    ///
    /// Creates a brand-new root `TraceContext` using `Random` (sampled `"01"` by default).
    ///
    pub def newRoot(): TraceContext \ Random =
        TraceContext.TraceContext({
            traceId = nonZeroHex(16),
            spanId  = nonZeroHex(8),
            flags   = "01"
        })

    ///
    /// Creates a child `TraceContext` sharing `parent`'s `traceId` and `flags` with a fresh `spanId`.
    ///
    pub def newChild(parent: TraceContext): TraceContext \ Random =
        TraceContext.TraceContext({
            traceId = traceId(parent),
            spanId  = nonZeroHex(8),
            flags   = flags(parent)
        })

    ///
    /// Serializes `ctx` into a W3C `traceparent` header value:
    /// `"00-<traceId>-<spanId>-<flags>"`.
    ///
    pub def toTraceparent(ctx: TraceContext): String =
        "00-${traceId(ctx)}-${spanId(ctx)}-${flags(ctx)}"

    ///
    /// Parses and validates a W3C `traceparent` header value per the W3C Trace Context Level 1 spec:
    /// - Rejects version `"ff"`, non-hex characters, wrong field lengths, and all-zero `traceId`/`spanId`.
    /// - Normalizes hex fields to lowercase.
    ///
    pub def parseTraceparent(raw: String): Option[TraceContext] = {
        let trimmed = String.toLowerCase(String.trim(raw));
        let parts = String.splitOn({substr = "-"}, trimmed);
        match parts {
            case ver :: tid :: sid :: flg :: extra =>
                let extraOk =
                    if (ver == "00") List.isEmpty(extra)
                    else not List.exists(String.isEmpty, extra);
                if (extraOk and
                    isValidHex(2, ver) and ver != "ff" and
                    isValidHex(32, tid) and not isAllZero(tid) and
                    isValidHex(16, sid) and not isAllZero(sid) and
                    isValidHex(2, flg))
                    Some(TraceContext.TraceContext({
                        traceId = tid,
                        spanId  = sid,
                        flags   = flg
                    }))
                else
                    None
            case _ =>
                None
        }
    }

    ///
    /// Attaches the W3C `traceparent` header for `ctx` to an outbound `ClientRequest` for
    /// distributed tracing propagation across microservices.
    ///
    pub def injectTraceContext(ctx: TraceContext, req: ClientRequest): ClientRequest =
        HttpClient.withHeader("traceparent", toTraceparent(ctx), req)

    def nonZeroHex(numBytes: Int32): String \ Random = {
        let candidate = Random.tokenHex(numBytes);
        if (isAllZero(candidate)) {
            let len = String.length(candidate);
            if (len > 0) String.sliceLeft({end = len - 1}, candidate) + "1" else "1"
        } else {
            candidate
        }
    }

    def isValidHex(expectedLen: Int32, s: String): Bool =
        if (String.length(s) != expectedLen)
            false
        else {
            def loop(i: Int32): Bool =
                if (i >= expectedLen) true
                else match hexDigitVal(String.charAt(i, s)) {
                    case Some(_) => loop(i + 1)
                    case None    => false
                };
            loop(0)
        }

    def isAllZero(s: String): Bool = {
        let len = String.length(s);
        def loop(i: Int32): Bool =
            if (i >= len) true
            else if (String.charAt(i, s) == '0') loop(i + 1)
            else false;
        loop(0)
    }

    def hexDigitVal(c: Char): Option[Int32] = {
        let cp = Char.toBmpCodePoint(c);
        if (cp >= 48 and cp <= 57) Some(cp - 48)
        else if (cp >= 97 and cp <= 102) Some(10 + cp - 97)
        else if (cp >= 65 and cp <= 70) Some(10 + cp - 65)
        else None
    }

    // --- Span Constructors, Accessors & Serialization ---

    pub def makeSpan(
        name: String,
        kind: String,
        traceId: String,
        spanId: String,
        parentSpanId: Option[String],
        startMs: Int64,
        endMs: Int64,
        statusOk: Bool,
        errorMessage: Option[String],
        attributes: Map[String, String]
    ): Span =
        Span.Span({
            name         = name,
            kind         = kind,
            traceId      = traceId,
            spanId       = spanId,
            parentSpanId = parentSpanId,
            startMs      = startMs,
            endMs        = endMs,
            statusOk     = statusOk,
            errorMessage = errorMessage,
            attributes   = attributes
        })

    pub def spanName(s: Span): String                   = let Span.Span(r) = s; r#name
    pub def spanKind(s: Span): String                   = let Span.Span(r) = s; r#kind
    pub def spanTraceId(s: Span): String                = let Span.Span(r) = s; r#traceId
    pub def spanSpanId(s: Span): String                 = let Span.Span(r) = s; r#spanId
    pub def spanParentSpanId(s: Span): Option[String]   = let Span.Span(r) = s; r#parentSpanId
    pub def spanStartMs(s: Span): Int64                 = let Span.Span(r) = s; r#startMs
    pub def spanEndMs(s: Span): Int64                   = let Span.Span(r) = s; r#endMs
    pub def spanDurationMs(s: Span): Int64              = Int64.max(0i64, spanEndMs(s) - spanStartMs(s))
    pub def spanStatusOk(s: Span): Bool                 = let Span.Span(r) = s; r#statusOk
    pub def spanErrorMessage(s: Span): Option[String]   = let Span.Span(r) = s; r#errorMessage
    pub def spanAttributes(s: Span): Map[String, String] = let Span.Span(r) = s; r#attributes

    ///
    /// Serializes a `Span` into a structured JSON object suitable for log exporters or
    /// JSON-based OTLP collectors.
    ///
    pub def spanToJson(s: Span): Json = {
        let Span.Span(r) = s;
        let attrsJson = ToJson.toJson(r#attributes);
        let base =
            ("event",       JString("trace.span")) ::
            ("name",        JString(r#name)) ::
            ("kind",        JString(r#kind)) ::
            ("trace_id",    JString(r#traceId)) ::
            ("span_id",     JString(r#spanId)) ::
            ("start_ms",    ToJson.toJson(r#startMs)) ::
            ("end_ms",      ToJson.toJson(r#endMs)) ::
            ("duration_ms", ToJson.toJson(spanDurationMs(s))) ::
            ("status",      JString(if (r#statusOk) "ok" else "error")) ::
            ("attributes",  attrsJson) ::
            Nil;
        let withParent = match r#parentSpanId {
            case Some(pid) => ("parent_span_id", JString(pid)) :: base
            case None      => base
        };
        let withErr = match r#errorMessage {
            case Some(msg) => ("error", JString(msg)) :: withParent
            case None      => withParent
        };
        JObject(List.toMap(withErr))
    }

    // --- Ergonomic Helpers ---

    ///
    /// Returns the active W3C `traceparent` header string if a trace context is currently active.
    ///
    pub def traceparent(): Option[String] \ Tracing =
        Option.map(toTraceparent, Tracing.currentContext())

    ///
    /// Injects the active W3C `traceparent` header into an outbound `ClientRequest` (if active).
    ///
    pub def injectClientRequest(req: ClientRequest): ClientRequest \ Tracing =
        match Tracing.currentContext() {
            case Some(ctx) => injectTraceContext(ctx, req)
            case None      => req
        }

    ///
    /// Runs `f` with `ctx` installed as the ambient `Tracing.currentContext()`, forwarding all
    /// `recordSpan` calls to the enclosing `Tracing` handler.
    ///
    pub def withContext(ctx: TraceContext, f: Unit -> a \ ef): a \ ef + Tracing =
        run {
            f()
        } with handler Tracing {
            def currentContext(k) = k(Some(ctx))
            def recordSpan(span, k) = {
                Tracing.recordSpan(span);
                k()
            }
        }

    def startChildSpan(): (TraceContext, Option[String], Int64) \ {Tracing, Clock, Random} = {
        let parentOpt = Tracing.currentContext();
        let (childCtx, parentSpanId) = match parentOpt {
            case Some(p) => (newChild(p), Some(spanId(p)))
            case None    => (newRoot(), None)
        };
        (childCtx, parentSpanId, Clock.now())
    }

    def finishSpan(
        name: String,
        kind: String,
        attributes: List[(String, String)],
        childCtx: TraceContext,
        parentSpanId: Option[String],
        startMs: Int64,
        statusOk: Bool,
        errorMessage: Option[String]
    ): Unit \ {Tracing, Clock} = {
        if (isSampled(childCtx)) {
            let endMs = Clock.now();
            let span = makeSpan(
                name,
                kind,
                traceId(childCtx),
                spanId(childCtx),
                parentSpanId,
                startMs,
                endMs,
                statusOk,
                errorMessage,
                List.toMap(attributes)
            );
            Tracing.recordSpan(span)
        } else ()
    }

    def rethrow(ex: Throwable): a =
        unsafe IO { throw ex }

    def throwableMessage(ex: Throwable): String =
        unsafe IO {
            let raw = ex.getMessage();
            let cls = ex.getClass().getSimpleName();
            if (Objects.isNull(raw)) cls else "${cls}: ${raw}"
        }

    def withSpanCore(
        name: String,
        kind: String,
        attributes: List[(String, String)],
        errorMsg: e -> String,
        f: Unit -> Result[e, a] \ ef
    ): Result[e, a] \ ef + {Tracing, Clock, Random} = {
        let (childCtx, parentSpanId, startMs) = startChildSpan();
        let outcome = try {
            withContext(childCtx, f)
        } catch {
            case ex: Throwable =>
                finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, false, Some(throwableMessage(ex)));
                rethrow(ex)
        };
        match outcome {
            case Ok(_)  => finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, true, None)
            case Err(e) => finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, false, Some(errorMsg(e)))
        };
        outcome
    }

    ///
    /// Executes `f` inside a new child span (or root span if none is active), measuring
    /// duration with `Clock.now()`, propagating the child `TraceContext`, and emitting
    /// the completed `Span` via `Tracing.recordSpan`.
    ///
    /// If `f` throws a JVM `Throwable`, records a failed span (`statusOk = false`) before rethrowing.
    ///
    pub def inSpan(
        name: String,
        kind: String,
        attributes: List[(String, String)],
        f: Unit -> a \ ef
    ): a \ ef + {Tracing, Clock, Random} =
        match withSpanCore(name, kind, attributes, (_: Unit) -> "", () -> Ok(f())) {
            case Ok(v)  => v
            case Err(_) => unreachable!()
        }

    ///
    /// Like `inSpan`, recording `statusOk = false` when `f` returns `Err(e)` or throws a JVM `Throwable`.
    ///
    pub def inSpanResult(
        name: String,
        kind: String,
        attributes: List[(String, String)],
        f: Unit -> Result[e, a] \ ef
    ): Result[e, a] \ ef + {Tracing, Clock, Random} with ToString[e] =
        withSpanCore(name, kind, attributes, e -> "${e}", f)

    ///
    /// Like `inSpan`, additionally recording a failed span (`statusOk = false`) if `f` aborts via `Abort`
    /// before re-aborting.
    ///
    pub def inSpanAbort(
        name: String,
        kind: String,
        attributes: List[(String, String)],
        f: Unit -> a \ ef
    ): a \ ef + {Tracing, Clock, Random, Abort} =
        match withSpanCore(
            name,
            kind,
            attributes,
            reason -> RichString.toString(reason),
            () -> run {
                Ok(f())
            } with handler Abort {
                def abort(reason, _k) = Err(reason)
            }
        ) {
            case Ok(v)       => v
            case Err(reason) => Abort.abort(reason)
        }

    ///
    /// Like `inSpan`, additionally recording a failed span (`statusOk = false`) if `f` raises `HttpError`
    /// before re-raising.
    ///
    pub def inSpanHttp(
        name: String,
        kind: String,
        attributes: List[(String, String)],
        f: Unit -> a \ ef
    ): a \ ef + {Tracing, Clock, Random, HttpError} =
        match withSpanCore(
            name,
            kind,
            attributes,
            match (st, msg) -> "HTTP ${st}: ${msg}",
            () -> run {
                Ok(f())
            } with handler HttpError {
                def raise(st, msg, _k) = Err((st, msg))
            }
        ) {
            case Ok(v)          => v
            case Err((st, msg)) => HttpError.raise(st, msg)
        }

    ///
    /// Like `inSpan`, additionally recording a failed span (`statusOk = false`) if `f` raises `DbError`
    /// before re-raising.
    ///
    pub def inSpanDb(
        name: String,
        kind: String,
        attributes: List[(String, String)],
        f: Unit -> a \ ef
    ): a \ ef + {Tracing, Clock, Random, DbError} =
        match withSpanCore(
            name,
            kind,
            attributes,
            match (errKind, msg) -> "${errKind}: ${msg}",
            () -> run {
                Ok(f())
            } with handler DbError {
                def raise(errKind, msg, _k) = Err((errKind, msg))
            }
        ) {
            case Ok(v)               => v
            case Err((errKind, msg)) => DbError.raise(errKind, msg)
        }

    // --- Handlers ---

    ///
    /// Zero-overhead no-op `Tracing` handler.
    ///
    pub def runNoop(f: Unit -> a \ ef): a \ (ef - Tracing) =
        run {
            f()
        } with handler Tracing {
            def currentContext(k)   = k(None)
            def recordSpan(_span, k) = k()
        }

    ///
    /// 100% pure region-scoped `Tracing` handler returning `(result, recordedSpansInOrder)`.
    /// Ideal for deterministic zero-IO tracing assertions in tests!
    ///
    pub def runRecording(f: Unit -> a \ ef): (a, List[Span]) \ (ef - Tracing) =
        region rc {
            let spansRef = Ref.fresh(rc, Nil);
            let res = run {
                f()
            } with handler Tracing {
                def currentContext(k) = k(None)
                def recordSpan(span, k) = {
                    Ref.transform(xs -> span :: xs, spansRef);
                    k()
                }
            };
            (res, List.reverse(Ref.get(spansRef)))
        }

    ///
    /// Production `Tracing` handler that logs every completed span as structured JSON via `Logger`.
    ///
    pub def runLogging(f: Unit -> a \ ef): a \ (ef - Tracing) + Logger =
        runWithExporter(span -> {
            let encoded = Json.toCompactString(spanToJson(span));
            if (spanStatusOk(span)) Logger.info(encoded) else Logger.warn(encoded)
        }, f)

    ///
    /// Generic `Tracing` handler forwarding every completed `Span` to a custom `exporter`
    /// (e.g. batching OTLP/HTTP export over `Weft.HttpClient`).
    ///
    pub def runWithExporter(
        exporter: Span -> Unit \ ef2,
        f: Unit -> a \ ef1
    ): a \ (ef1 - Tracing) + ef2 =
        run {
            f()
        } with handler Tracing {
            def currentContext(k) = k(None)
            def recordSpan(span, k) = {
                exporter(span);
                k()
            }
        }

    // --- HTTP W3C Trace Context Middleware ---

    ///
    /// Distributed tracing middleware implementing W3C Trace Context (`traceparent`):
    /// - Extracts an inbound `traceparent` header (creating a child span) or generates a
    ///   fresh root trace context via `Random`.
    /// - Propagates `traceparent` on both the incoming `Request` and outgoing `Response`.
    /// - Installs the active `TraceContext` via `Tracing.withContext` so nested `Tracing.inSpan`
    ///   and outbound `Tracing.injectClientRequest` calls link to the HTTP server span.
    ///
    pub def middleware(app: App[ef]): App[ef + {Tracing, Random, Clock}] = req -> {
        let inboundParentOpt = Option.flatMap(parseTraceparent, Request.header("traceparent", req));
        let (spanCtx, parentSpanId) = match inboundParentOpt {
            case Some(parent) => (newChild(parent), Some(spanId(parent)))
            case None         => (newRoot(), None)
        };
        let tp = toTraceparent(spanCtx);
        let tracedReq = Request.withHeader("traceparent", tp, req);
        let methodStr = "${Request.method(req)}";
        let pathStr = Request.path(req);
        let startMs = Clock.now();

        def emitServerSpan(code: Int32, isOk: Bool, errOpt: Option[String]): Unit \ {Tracing, Clock} =
            if (isSampled(spanCtx)) {
                let endMs = Clock.now();
                let baseAttrs =
                    ("http.method", methodStr) ::
                    ("http.target", pathStr) ::
                    ("http.status_code", "${code}") ::
                    Nil;
                let attrs = match Request.header("X-Request-Id", tracedReq) {
                    case Some(rid) => ("request.id", rid) :: baseAttrs
                    case None      => baseAttrs
                };
                Tracing.recordSpan(makeSpan(
                    "HTTP ${methodStr} ${pathStr}",
                    "server",
                    traceId(spanCtx),
                    spanId(spanCtx),
                    parentSpanId,
                    startMs,
                    endMs,
                    isOk,
                    errOpt,
                    List.toMap(attrs)
                ))
            } else ();

        let res = try {
            withContext(spanCtx, () -> app(tracedReq))
        } catch {
            case ex: Throwable =>
                let errMsg = unsafe IO {
                    let rawMsg = ex.getMessage();
                    let cls = ex.getClass().getSimpleName();
                    if (Objects.isNull(rawMsg)) cls else "${cls}: ${rawMsg}"
                };
                emitServerSpan(500, false, Some(errMsg));
                rethrow(ex)
        };
        let st = Response.status(res);
        let isOk = not Status.isServerError(st);
        let errOpt = if (isOk) None else Some("HTTP ${st}");
        emitServerSpan(Status.code(st), isOk, errOpt);
        Response.withHeader("traceparent", tp, res)
    }

    // =========================================================================
    // Zero-Touch Effect-Handler Tracing Interceptors (`Db`, `HttpClient`, `JobQueue`)
    // =========================================================================

    def dbSystemLabel(d: Dialect): String = match d {
        case Dialect.Sqlite   => "sqlite"
        case Dialect.Postgres => "postgresql"
        case Dialect.Standard => "sql"
    }

    def sqlOperationWord(sql: String): String = {
        let trimmed = String.trim(sql);
        let first = match String.indexOfLeft({substr = " "}, trimmed) {
            case Some(idx) => String.sliceLeft({end = idx}, trimmed)
            case None      => trimmed
        };
        let upper = String.toUpperCase(first);
        if (String.isEmpty(upper)) "SQL" else upper
    }

    def truncateAttr(maxLen: Int32, s: String): String =
        if (String.length(s) <= maxLen) s
        else "${String.sliceLeft({end = maxLen}, s)}..."

    ///
    /// Zero-touch algebraic-effect interceptor for `Weft.Db`.
    /// Wrap your application once at the composition edge (`run { app(req) } with Tracing.traceDb`)
    /// to automatically emit child `"client"` spans (`db.SELECT`, `db.INSERT`, `db.BEGIN`, etc.)
    /// for every SQL query, write, and transaction without touching domain code.
    ///
    pub def traceDb(f: Unit -> a \ ef): a \ ef + {Db, Tracing, Clock, Random} =
        run {
            f()
        } with handler Db {
            def rawDialect(k) =
                k(Db.rawDialect())

            def rawQueryRows(sql, params, k) = {
                let sys = dbSystemLabel(Db.rawDialect());
                let op = sqlOperationWord(sql);
                let attrs =
                    ("db.system", sys) ::
                    ("db.operation", op) ::
                    ("db.statement", truncateAttr(240, sql)) ::
                    Nil;
                let res = withSpanCore(
                    "db.${op}",
                    "client",
                    attrs,
                    match (kind, msg) -> "${kind}: ${msg}",
                    () -> Db.rawQueryRows(sql, params)
                );
                k(res)
            }

            def rawWriteQueryRows(sql, params, k) = {
                let sys = dbSystemLabel(Db.rawDialect());
                let op = sqlOperationWord(sql);
                let attrs =
                    ("db.system", sys) ::
                    ("db.operation", op) ::
                    ("db.statement", truncateAttr(240, sql)) ::
                    Nil;
                let res = withSpanCore(
                    "db.${op}",
                    "client",
                    attrs,
                    match (kind, msg) -> "${kind}: ${msg}",
                    () -> Db.rawWriteQueryRows(sql, params)
                );
                k(res)
            }

            def rawExecute(sql, params, k) = {
                let sys = dbSystemLabel(Db.rawDialect());
                let op = sqlOperationWord(sql);
                let attrs =
                    ("db.system", sys) ::
                    ("db.operation", op) ::
                    ("db.statement", truncateAttr(240, sql)) ::
                    Nil;
                let res = withSpanCore(
                    "db.${op}",
                    "client",
                    attrs,
                    match (kind, msg) -> "${kind}: ${msg}",
                    () -> Db.rawExecute(sql, params)
                );
                k(res)
            }

            def rawInsertAndGetId(sql, params, k) = {
                let sys = dbSystemLabel(Db.rawDialect());
                let attrs =
                    ("db.system", sys) ::
                    ("db.operation", "INSERT") ::
                    ("db.statement", truncateAttr(240, sql)) ::
                    Nil;
                let res = withSpanCore(
                    "db.INSERT",
                    "client",
                    attrs,
                    match (kind, msg) -> "${kind}: ${msg}",
                    () -> Db.rawInsertAndGetId(sql, params)
                );
                k(res)
            }

            def rawBeginTx(k) = {
                let sys = dbSystemLabel(Db.rawDialect());
                let res = withSpanCore(
                    "db.BEGIN",
                    "client",
                    ("db.system", sys) :: ("db.operation", "BEGIN") :: Nil,
                    match (kind, msg) -> "${kind}: ${msg}",
                    () -> Db.rawBeginTx()
                );
                k(res)
            }

            def rawCommitTx(k) = {
                let sys = dbSystemLabel(Db.rawDialect());
                let res = withSpanCore(
                    "db.COMMIT",
                    "client",
                    ("db.system", sys) :: ("db.operation", "COMMIT") :: Nil,
                    match (kind, msg) -> "${kind}: ${msg}",
                    () -> Db.rawCommitTx()
                );
                k(res)
            }

            def rawRollbackTx(k) = {
                let sys = dbSystemLabel(Db.rawDialect());
                inSpan(
                    "db.ROLLBACK",
                    "client",
                    ("db.system", sys) :: ("db.operation", "ROLLBACK") :: Nil,
                    () -> Db.rawRollbackTx()
                );
                k()
            }
        }

    ///
    /// Zero-touch algebraic-effect interceptor for `Weft.HttpClient`.
    /// Automatically creates a child `"client"` span for each outbound HTTP call, injects
    /// the child span's W3C `traceparent` header into the outgoing `ClientRequest`, and
    /// records `http.method`, `http.url`, and `http.status_code`.
    ///
    pub def traceHttpClient(f: Unit -> a \ ef): a \ ef + {HttpClient, Tracing, Clock, Random} =
        run {
            f()
        } with handler HttpClient {
            def send(req, k) = {
                let methodStr = "${HttpClient.reqMethod(req)}";
                let urlStr = HttpClient.reqUrl(req);
                let (childCtx, parentSpanId, startMs) = startChildSpan();
                let tracedReq = HttpClient.withHeader("traceparent", toTraceparent(childCtx), req);
                let res = try {
                    withContext(childCtx, () -> HttpClient.send(tracedReq))
                } catch {
                    case ex: Throwable =>
                        finishSpan(
                            "HTTP ${methodStr}",
                            "client",
                            ("http.method", methodStr) :: ("http.url", truncateAttr(240, urlStr)) :: Nil,
                            childCtx,
                            parentSpanId,
                            startMs,
                            false,
                            Some(throwableMessage(ex))
                        );
                        rethrow(ex)
                };
                match res {
                    case Ok(resp) =>
                        let code = HttpClient.resStatus(resp);
                        let isOk = code < 500;
                        let errOpt = if (isOk) None else Some("HTTP ${code}");
                        finishSpan(
                            "HTTP ${methodStr}",
                            "client",
                            ("http.method", methodStr) :: ("http.url", truncateAttr(240, urlStr)) :: ("http.status_code", "${code}") :: Nil,
                            childCtx,
                            parentSpanId,
                            startMs,
                            isOk,
                            errOpt
                        )
                    case Err(errMsg) =>
                        finishSpan(
                            "HTTP ${methodStr}",
                            "client",
                            ("http.method", methodStr) :: ("http.url", truncateAttr(240, urlStr)) :: Nil,
                            childCtx,
                            parentSpanId,
                            startMs,
                            false,
                            Some(errMsg)
                        )
                };
                k(res)
            }

            def sendAsync(req, k) = {
                let tracedReq = injectClientRequest(req);
                k(HttpClient.sendAsync(tracedReq))
            }

            def await(pending, k) = {
                let res = inSpanResult(
                    "HTTP await",
                    "client",
                    Nil,
                    () -> HttpClient.await(pending)
                );
                k(res)
            }
        }

    ///
    /// Zero-touch algebraic-effect interceptor for `Weft.JobQueue`.
    /// Wraps every `JobQueue.enqueue` in a `"producer"` span (`job.enqueue <kind>`) and
    /// stamps that span's W3C `traceparent` onto `Job.Spec` (unless already set), so
    /// `JobWorker.runNextTraced` / `drainTraced` links async worker execution directly
    /// back to the originating HTTP request trace.
    ///
    pub def traceJobQueue(f: Unit -> a \ ef): a \ ef + {JobQueue, Tracing, Clock, Random} =
        run {
            f()
        } with handler JobQueue {
            def enqueue(spec, k) = {
                let kind = Job.specKind(spec);
                let queue = Job.specQueue(spec);
                let (childCtx, parentSpanId, startMs) = startChildSpan();
                let tracedSpec = match Job.specTraceparent(spec) {
                    case Some(_) => spec
                    case None    => Job.withTraceparent(toTraceparent(childCtx), spec)
                };
                let job = try {
                    withContext(childCtx, () -> JobQueue.enqueue(tracedSpec))
                } catch {
                    case ex: Throwable =>
                        finishSpan(
                            "job.enqueue ${kind}",
                            "producer",
                            ("messaging.system", "weft.jobs") :: ("messaging.destination", queue) :: ("job.kind", kind) :: Nil,
                            childCtx,
                            parentSpanId,
                            startMs,
                            false,
                            Some(throwableMessage(ex))
                        );
                        rethrow(ex)
                };
                finishSpan(
                    "job.enqueue ${kind}",
                    "producer",
                    ("messaging.system", "weft.jobs") ::
                    ("messaging.destination", queue) ::
                    ("job.kind", kind) ::
                    ("job.id", "${Job.id(job)}") ::
                    Nil,
                    childCtx,
                    parentSpanId,
                    startMs,
                    true,
                    None
                );
                k(job)
            }
        }

    // --- Composable HTTP App Middlewares (Place BEFORE `Tracing.middleware` in `|>` pipes) ---

    ///
    /// Wraps every request to `app` in `Tracing.traceDb`.
    /// Place before `Tracing.middleware` so SQL spans inherit the active HTTP server span's `TraceContext`.
    ///
    pub def dbMiddleware(app: App[ef]): App[ef + {Db, Tracing, Clock, Random}] =
        req -> traceDb(() -> app(req))

    ///
    /// Wraps every request to `app` in `Tracing.traceHttpClient`.
    /// Place before `Tracing.middleware` so outbound HTTP spans inherit the active HTTP server span's `TraceContext`.
    ///
    pub def httpClientMiddleware(app: App[ef]): App[ef + {HttpClient, Tracing, Clock, Random}] =
        req -> traceHttpClient(() -> app(req))

    ///
    /// Wraps every request to `app` in `Tracing.traceJobQueue`.
    /// Place before `Tracing.middleware` so enqueued jobs stamp the HTTP request's `traceparent`
    /// onto `_weft_jobs` and emit `"producer"` spans under the HTTP server span.
    ///
    pub def jobQueueMiddleware(app: App[ef]): App[ef + {JobQueue, Tracing, Clock, Random}] =
        req -> traceJobQueue(() -> app(req))

}
