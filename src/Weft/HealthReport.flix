pub mod Weft.HealthReport {
    use Weft.HealthReport
    use Weft.HealthReport.CheckOutcome
    use Weft.IntoResponse
    use Weft.Json
    use Weft.Response
    use Weft.Status

    ///
    /// Aggregate health/readiness evaluation report.
    ///
    pub enum HealthReport {
        case HealthReport({
            healthy  = Bool,
            draining = Bool,
            checks   = List[CheckOutcome]
        })
    }

    ///
    /// Outcome of a single readiness/dependency probe.
    ///
    pub enum CheckOutcome {
        case CheckOutcome({
            name       = String,
            healthy    = Bool,
            durationMs = Int64,
            error      = Option[String]
        })
    }

    instance Eq[CheckOutcome] {
        pub def eq(a: CheckOutcome, b: CheckOutcome): Bool =
            let CheckOutcome.CheckOutcome(x) = a;
            let CheckOutcome.CheckOutcome(y) = b;
            x#name == y#name and
            x#healthy == y#healthy and
            x#durationMs == y#durationMs and
            x#error == y#error
    }

    instance Eq[HealthReport] {
        pub def eq(a: HealthReport, b: HealthReport): Bool =
            let HealthReport.HealthReport(x) = a;
            let HealthReport.HealthReport(y) = b;
            x#healthy == y#healthy and
            x#draining == y#draining and
            x#checks == y#checks
    }

    instance IntoResponse[HealthReport] {
        pub def intoResponse(r: HealthReport): Response = toResponse(r)
    }

    pub def makeOutcome(name: String, healthy: Bool, durationMs: Int64, error: Option[String]): CheckOutcome =
        CheckOutcome.CheckOutcome({
            name       = name,
            healthy    = healthy,
            durationMs = durationMs,
            error      = error
        })

    pub def make(healthy: Bool, draining: Bool, checks: List[CheckOutcome]): HealthReport =
        HealthReport.HealthReport({
            healthy  = healthy,
            draining = draining,
            checks   = checks
        })

    pub def isHealthy(r: HealthReport): Bool      = let HealthReport.HealthReport(x) = r; x#healthy
    pub def isDraining(r: HealthReport): Bool     = let HealthReport.HealthReport(x) = r; x#draining
    pub def checks(r: HealthReport): List[CheckOutcome] = let HealthReport.HealthReport(x) = r; x#checks

    pub def outcomeName(o: CheckOutcome): String        = let CheckOutcome.CheckOutcome(x) = o; x#name
    pub def outcomeHealthy(o: CheckOutcome): Bool       = let CheckOutcome.CheckOutcome(x) = o; x#healthy
    pub def outcomeDurationMs(o: CheckOutcome): Int64   = let CheckOutcome.CheckOutcome(x) = o; x#durationMs
    pub def outcomeError(o: CheckOutcome): Option[String] = let CheckOutcome.CheckOutcome(x) = o; x#error

    pub def toJson(r: HealthReport): Json = {
        let HealthReport.HealthReport(x) = r;
        let statusStr =
            if (x#draining) "draining"
            else if (x#healthy) "ok"
            else "degraded";
        let checksObj = x#checks
            |> List.map(o -> {
                let CheckOutcome.CheckOutcome(c) = o;
                let base =
                    ("status",      Json.str(if (c#healthy) "up" else "down")) ::
                    ("duration_ms", Json.int64(c#durationMs)) ::
                    Nil;
                let withErr = match c#error {
                    case Some(msg) => ("error", Json.str(msg)) :: base
                    case None      => base
                };
                (c#name, Json.obj(withErr))
            })
            |> Json.obj;
        Json.obj(
            ("status", Json.str(statusStr)) ::
            ("checks", checksObj) ::
            Nil
        )
    }

    ///
    /// Renders `r` as `200 OK` JSON when healthy (and not draining), or `503 Service Unavailable`
    /// JSON when degraded or draining (with `Cache-Control: no-store`).
    ///
    pub def toResponse(r: HealthReport): Response = {
        let st = if (isHealthy(r) and not isDraining(r))
            Status.ok()
        else
            Status.serviceUnavailable();
        Json.toResponseWithStatus(st, toJson(r))
            |> Response.withHeader("Cache-Control", "no-store")
    }

}
