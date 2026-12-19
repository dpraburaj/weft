pub mod Weft.Health {
    use Time.Clock
    use Weft.Db
    use Weft.Db.Postgres
    use Weft.Db.Sqlite
    use Weft.DbError
    use Weft.Health
    use Weft.Health.CheckOutcome
    use Weft.Health.DrainState
    use Weft.Health.Report
    use Weft.IntoResponse
    use Weft.Json
    use Weft.Response
    use Weft.Router
    use Weft.Status

    import java.util.concurrent.atomic.AtomicBoolean

    ///
    /// An immutable, effect-polymorphic registry of readiness/dependency health checks.
    /// Accumulates effects via Boolean union (`ef1 + ef2`) just like `Router[ef]` and `Scheduler[ef]`.
    ///
    pub enum Health[ef: Eff] {
        case Health(List[(String, Unit -> Result[String, Unit] \ ef)])
    }

    ///
    /// Shared shutdown drain flag allowing Kubernetes `/readyz` readiness probes to
    /// immediately flip to `503 Service Unavailable` during graceful shutdown while
    /// in-flight HTTP requests finish draining.
    ///
    pub enum DrainState {
        case DrainState(AtomicBoolean)
    }

    ///
    /// Aggregate health/readiness evaluation report.
    ///
    pub enum Report {
        case Report({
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

    instance Eq[Report] {
        pub def eq(a: Report, b: Report): Bool =
            let Report.Report(x) = a;
            let Report.Report(y) = b;
            x#healthy == y#healthy and
            x#draining == y#draining and
            x#checks == y#checks
    }

    instance IntoResponse[Report] {
        pub def intoResponse(r: Report): Response = reportToResponse(r)
    }

    // --- Report & CheckOutcome Constructors, Accessors & Serialization ---

    pub def makeOutcome(name: String, healthy: Bool, durationMs: Int64, error: Option[String]): CheckOutcome =
        CheckOutcome.CheckOutcome({
            name       = name,
            healthy    = healthy,
            durationMs = durationMs,
            error      = error
        })

    pub def makeReport(healthy: Bool, draining: Bool, checks: List[CheckOutcome]): Report =
        Report.Report({
            healthy  = healthy,
            draining = draining,
            checks   = checks
        })

    pub def reportHealthy(r: Report): Bool              = let Report.Report(x) = r; x#healthy
    pub def reportDraining(r: Report): Bool             = let Report.Report(x) = r; x#draining
    pub def reportChecks(r: Report): List[CheckOutcome] = let Report.Report(x) = r; x#checks

    pub def outcomeName(o: CheckOutcome): String          = let CheckOutcome.CheckOutcome(x) = o; x#name
    pub def outcomeHealthy(o: CheckOutcome): Bool         = let CheckOutcome.CheckOutcome(x) = o; x#healthy
    pub def outcomeDurationMs(o: CheckOutcome): Int64     = let CheckOutcome.CheckOutcome(x) = o; x#durationMs
    pub def outcomeError(o: CheckOutcome): Option[String] = let CheckOutcome.CheckOutcome(x) = o; x#error

    pub def reportToJson(r: Report): Json = {
        let Report.Report(x) = r;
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
    pub def reportToResponse(r: Report): Response = {
        let st = if (reportHealthy(r) and not reportDraining(r))
            Status.ok()
        else
            Status.serviceUnavailable();
        Json.toResponseWithStatus(st, reportToJson(r))
            |> Response.withHeader("Cache-Control", "no-store")
    }

    // --- DrainState ---

    pub def makeDrainState(): DrainState \ IO =
        DrainState.DrainState(new AtomicBoolean(false))

    pub def markDraining(state: DrainState): Unit \ IO =
        let DrainState.DrainState(flag) = state;
        flag.set(true)

    pub def isDraining(state: DrainState): Bool \ IO =
        let DrainState.DrainState(flag) = state;
        flag.get()

    ///
    /// Returns an empty pure health check registry (`Health[{}]`).
    ///
    pub def empty(): Health[{}] =
        Health.Health(Nil)

    ///
    /// Registers a named readiness check returning `Ok(())` when healthy or `Err(reason)` when unhealthy.
    ///
    pub def check(
        name: String,
        probe: Unit -> Result[String, Unit] \ ef1,
        h: Health[ef2]
    ): Health[ef1 + ef2] = {
        let Health.Health(existing) = h;
        let widened = List.map(match (n, f) -> (n, () -> checked_ecast(f())), existing);
        let entry: (String, Unit -> Result[String, Unit] \ (ef1 + ef2)) = (name, () -> checked_ecast(probe()));
        Health.Health(List.append(widened, entry :: Nil))
    }

    ///
    /// Registers a driver-agnostic `Weft.Db` readiness check executing `SELECT 1`.
    ///
    pub def checkDb(name: String, h: Health[ef]): Health[ef + Db] =
        check(name, () -> {
            let res = DbError.runToResult(() -> {
                let _ = Db.querySql("SELECT 1");
                ()
            });
            match res {
                case Ok(())        => Ok(())
                case Err((_, msg)) => Err(msg)
            }
        }, h)

    ///
    /// Registers a PostgreSQL pool readiness check via `Postgres.ping`.
    ///
    pub def checkPostgres(name: String, db: Weft.Db.Postgres.Db, h: Health[ef]): Health[ef + IO] =
        check(name, () -> Postgres.ping(db), h)

    ///
    /// Registers a SQLite readiness check via `Sqlite.ping`.
    ///
    pub def checkSqlite(name: String, db: Weft.Db.Sqlite.Db, h: Health[ef]): Health[ef + IO] =
        check(name, () -> Sqlite.ping(db), h)

    ///
    /// Evaluates every registered check in order, measuring per-check latency with `Clock.now()`,
    /// isolating `Abort` failures so a crashing probe reports `down` cleanly, and returning a
    /// `Report`.
    ///
    pub def evaluate(h: Health[ef]): Report \ (ef - Abort) + Clock = {
        let Health.Health(probes) = h;
        let outcomes = List.map(match (name, probe) -> {
            let startMs = Clock.now();
            let outcomeRes = Abort.runWithResult(() -> probe());
            let durationMs = Int64.max(0i64, Clock.now() - startMs);
            match outcomeRes {
                case Ok(Ok(()))   => makeOutcome(name, true, durationMs, None)
                case Ok(Err(msg)) => makeOutcome(name, false, durationMs, Some(msg))
                case Err(aborted) => makeOutcome(name, false, durationMs, Some("Aborted: ${RichString.toString(aborted)}"))
            }
        }, probes);
        let allHealthy = List.forAll(outcomeHealthy, outcomes);
        makeReport(allHealthy, false, outcomes)
    }

    ///
    /// Mounts a fast, zero-dependency liveness probe (e.g. `Health.livenessRoute("/healthz")`)
    /// returning `200 OK` `{"status":"ok"}`.
    ///
    pub def livenessRoute(path: String): Router[{}] =
        Router.empty()
            |> Router.get(path, () ->
                Json.toResponse(Json.obj(("status", Json.str("ok")) :: Nil))
                    |> Response.withHeader("Cache-Control", "no-store")
            )

    ///
    /// Mounts a readiness probe (e.g. `Health.readinessRoute("/readyz", checks)`) that evaluates
    /// all registered checks and returns `200 OK` when healthy or `503 Service Unavailable`
    /// when any dependency check fails.
    ///
    pub def readinessRoute(path: String, h: Health[ef]): Router[(ef - Abort) + Clock] =
        Router.empty()
            |> Router.get(path, () -> reportToResponse(evaluate(h)))

    ///
    /// Like `readinessRoute`, additionally inspecting `drainState` so Kubernetes/load-balancer
    /// readiness probes immediately receive `503 Service Unavailable` (`{"status":"draining",...}`)
    /// once `Health.markDraining(drainState)` is called during graceful shutdown.
    ///
    pub def readinessRouteWithDrain(
        path: String,
        drainState: DrainState,
        h: Health[ef]
    ): Router[(ef - Abort) + {Clock, IO}] =
        Router.empty()
            |> Router.get(path, () -> {
                if (isDraining(drainState)) {
                    makeReport(false, true, Nil) |> reportToResponse
                } else {
                    reportToResponse(evaluate(h))
                }
            })

}
