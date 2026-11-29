pub mod Weft.Span {
    use Weft.Json
    use Weft.Span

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

    pub def make(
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

    pub def name(s: Span): String                   = let Span.Span(r) = s; r#name
    pub def kind(s: Span): String                   = let Span.Span(r) = s; r#kind
    pub def traceId(s: Span): String                = let Span.Span(r) = s; r#traceId
    pub def spanId(s: Span): String                 = let Span.Span(r) = s; r#spanId
    pub def parentSpanId(s: Span): Option[String]   = let Span.Span(r) = s; r#parentSpanId
    pub def startMs(s: Span): Int64                 = let Span.Span(r) = s; r#startMs
    pub def endMs(s: Span): Int64                   = let Span.Span(r) = s; r#endMs
    pub def durationMs(s: Span): Int64              = Int64.max(0i64, endMs(s) - startMs(s))
    pub def statusOk(s: Span): Bool                 = let Span.Span(r) = s; r#statusOk
    pub def errorMessage(s: Span): Option[String]   = let Span.Span(r) = s; r#errorMessage
    pub def attributes(s: Span): Map[String, String] = let Span.Span(r) = s; r#attributes

    ///
    /// Serializes a `Span` into a structured JSON object suitable for log exporters or
    /// JSON-based OTLP collectors.
    ///
    pub def toJson(s: Span): Json = {
        let Span.Span(r) = s;
        let attrsJson = Map.toList(r#attributes)
            |> List.map(match (k, v) -> (k, Json.str(v)))
            |> Json.obj;
        let base =
            ("event",       Json.str("trace.span")) ::
            ("name",        Json.str(r#name)) ::
            ("kind",        Json.str(r#kind)) ::
            ("trace_id",    Json.str(r#traceId)) ::
            ("span_id",     Json.str(r#spanId)) ::
            ("start_ms",    Json.int64(r#startMs)) ::
            ("end_ms",      Json.int64(r#endMs)) ::
            ("duration_ms", Json.int64(durationMs(s))) ::
            ("status",      Json.str(if (r#statusOk) "ok" else "error")) ::
            ("attributes",  attrsJson) ::
            Nil;
        let withParent = match r#parentSpanId {
            case Some(pid) => ("parent_span_id", Json.str(pid)) :: base
            case None      => base
        };
        let withErr = match r#errorMessage {
            case Some(msg) => ("error", Json.str(msg)) :: withParent
            case None      => withParent
        };
        Json.obj(withErr)
    }

}
