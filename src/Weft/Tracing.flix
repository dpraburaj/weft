pub mod Weft.Tracing {
    use Time.Clock
    use Weft.ClientRequest
    use Weft.DbError
    use Weft.HttpError
    use Weft.Json
    use Weft.Random
    use Weft.Span
    use Weft.TraceContext
    use Weft.Tracing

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

    // --- Ergonomic Helpers ---

    ///
    /// Returns the active W3C `traceparent` header string if a trace context is currently active.
    ///
    pub def traceparent(): Option[String] \ Tracing =
        Option.map(TraceContext.toTraceparent, Tracing.currentContext())

    ///
    /// Injects the active W3C `traceparent` header into an outbound `ClientRequest` (if active).
    ///
    pub def injectClientRequest(req: ClientRequest): ClientRequest \ Tracing =
        match Tracing.currentContext() {
            case Some(ctx) => TraceContext.injectClientRequest(ctx, req)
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
            case Some(p) => (TraceContext.newChild(p), Some(TraceContext.spanId(p)))
            case None    => (TraceContext.newRoot(), None)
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
        let endMs = Clock.now();
        let span = Span.make(
            name,
            kind,
            TraceContext.traceId(childCtx),
            TraceContext.spanId(childCtx),
            parentSpanId,
            startMs,
            endMs,
            statusOk,
            errorMessage,
            List.toMap(attributes)
        );
        Tracing.recordSpan(span)
    }

    def rethrow(ex: Throwable): a =
        unsafe IO { throw ex }

    def throwableMessage(ex: Throwable): String =
        unsafe IO {
            let raw = ex.getMessage();
            let cls = ex.getClass().getSimpleName();
            if (Objects.isNull(raw)) cls else "${cls}: ${raw}"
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
    ): a \ ef + {Tracing, Clock, Random} = {
        let (childCtx, parentSpanId, startMs) = startChildSpan();
        let result = try {
            withContext(childCtx, f)
        } catch {
            case ex: Throwable =>
                finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, false, Some(throwableMessage(ex)));
                rethrow(ex)
        };
        finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, true, None);
        result
    }

    ///
    /// Like `inSpan`, recording `statusOk = false` when `f` returns `Err(e)` or throws a JVM `Throwable`.
    ///
    pub def inSpanResult(
        name: String,
        kind: String,
        attributes: List[(String, String)],
        f: Unit -> Result[e, a] \ ef
    ): Result[e, a] \ ef + {Tracing, Clock, Random} with ToString[e] = {
        let (childCtx, parentSpanId, startMs) = startChildSpan();
        let result = try {
            withContext(childCtx, f)
        } catch {
            case ex: Throwable =>
                finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, false, Some(throwableMessage(ex)));
                rethrow(ex)
        };
        match result {
            case Ok(_) =>
                finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, true, None)
            case Err(e) =>
                finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, false, Some("${e}"))
        };
        result
    }

    ///
    /// Like `inSpan`, additionally recording a failed span (`statusOk = false`) if `f` aborts via `Abort`
    /// before re-aborting.
    ///
    pub def inSpanAbort(
        name: String,
        kind: String,
        attributes: List[(String, String)],
        f: Unit -> a \ ef
    ): a \ ef + {Tracing, Clock, Random, Abort} = {
        let (childCtx, parentSpanId, startMs) = startChildSpan();
        let result = run {
            try {
                withContext(childCtx, f)
            } catch {
                case ex: Throwable =>
                    finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, false, Some(throwableMessage(ex)));
                    rethrow(ex)
            }
        } with handler Abort {
            def abort(reason, _k) = {
                finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, false, Some(RichString.toString(reason)));
                Abort.abort(reason)
            }
        };
        finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, true, None);
        result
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
    ): a \ ef + {Tracing, Clock, Random, HttpError} = {
        let (childCtx, parentSpanId, startMs) = startChildSpan();
        let result = run {
            try {
                withContext(childCtx, f)
            } catch {
                case ex: Throwable =>
                    finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, false, Some(throwableMessage(ex)));
                    rethrow(ex)
            }
        } with handler HttpError {
            def raise(st, msg, _k) = {
                finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, false, Some("HTTP ${st}: ${msg}"));
                HttpError.raise(st, msg)
            }
        };
        finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, true, None);
        result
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
    ): a \ ef + {Tracing, Clock, Random, DbError} = {
        let (childCtx, parentSpanId, startMs) = startChildSpan();
        let result = run {
            try {
                withContext(childCtx, f)
            } catch {
                case ex: Throwable =>
                    finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, false, Some(throwableMessage(ex)));
                    rethrow(ex)
            }
        } with handler DbError {
            def raise(errKind, msg, _k) = {
                finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, false, Some("${errKind}: ${msg}"));
                DbError.raise(errKind, msg)
            }
        };
        finishSpan(name, kind, attributes, childCtx, parentSpanId, startMs, true, None);
        result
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
            let encoded = Json.encode(Span.toJson(span));
            if (Span.statusOk(span)) Logger.info(encoded) else Logger.warn(encoded)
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

}
