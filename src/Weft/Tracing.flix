pub mod Weft.Tracing {
    use Time.Clock
    use Weft.ClientRequest
    use Weft.Json
    use Weft.Random
    use Weft.Span
    use Weft.TraceContext
    use Weft.Tracing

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

    ///
    /// Executes `f` inside a new child span (or root span if none is active), measuring
    /// duration with `Clock.now()`, propagating the child `TraceContext`, and emitting
    /// the completed `Span` via `Tracing.recordSpan`.
    ///
    pub def inSpan(
        name: String,
        kind: String,
        attributes: List[(String, String)],
        f: Unit -> a \ ef
    ): a \ ef + {Tracing, Clock, Random} = {
        let parentOpt = Tracing.currentContext();
        let (childCtx, parentSpanId) = match parentOpt {
            case Some(p) => (TraceContext.newChild(p), Some(TraceContext.spanId(p)))
            case None    => (TraceContext.newRoot(), None)
        };
        let startMs = Clock.now();
        let result = withContext(childCtx, f);
        let endMs = Clock.now();
        let span = Span.make(
            name,
            kind,
            TraceContext.traceId(childCtx),
            TraceContext.spanId(childCtx),
            parentSpanId,
            startMs,
            endMs,
            true,
            None,
            List.toMap(attributes)
        );
        Tracing.recordSpan(span);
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
