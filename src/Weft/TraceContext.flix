pub mod Weft.TraceContext {
    use Weft.ClientRequest
    use Weft.Random
    use Weft.TraceContext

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
            case ver :: tid :: sid :: flg :: _ =>
                if (isValidHex(2, ver) and ver != "ff" and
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
    /// Attaches the W3C `traceparent` header to an outbound `ClientRequest` for distributed
    /// tracing propagation across microservices.
    ///
    pub def injectClientRequest(ctx: TraceContext, req: ClientRequest): ClientRequest =
        ClientRequest.withHeader("traceparent", toTraceparent(ctx), req)

    // --- Internal Helpers ---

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

}
