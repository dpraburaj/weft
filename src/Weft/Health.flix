pub mod Weft.Health {
    use Time.Clock
    use Weft.Db
    use Weft.Db.Postgres
    use Weft.Db.PostgresDb
    use Weft.Db.Sqlite
    use Weft.Db.SqliteDb
    use Weft.DbError
    use Weft.Health
    use Weft.HealthReport
    use Weft.HealthReport.CheckOutcome
    use Weft.Json
    use Weft.Response
    use Weft.Router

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
    pub def checkPostgres(name: String, db: PostgresDb, h: Health[ef]): Health[ef + IO] =
        check(name, () -> Postgres.ping(db), h)

    ///
    /// Registers a SQLite readiness check via `Sqlite.ping`.
    ///
    pub def checkSqlite(name: String, db: SqliteDb, h: Health[ef]): Health[ef + IO] =
        check(name, () -> Sqlite.ping(db), h)

    ///
    /// Evaluates every registered check in order, measuring per-check latency with `Clock.now()`,
    /// isolating `Abort` failures so a crashing probe reports `down` cleanly, and returning a
    /// `HealthReport`.
    ///
    pub def evaluate(h: Health[ef]): HealthReport \ (ef - Abort) + Clock = {
        let Health.Health(probes) = h;
        let outcomes = List.map(match (name, probe) -> {
            let startMs = Clock.now();
            let outcomeRes = Abort.runWithResult(() -> probe());
            let durationMs = Int64.max(0i64, Clock.now() - startMs);
            match outcomeRes {
                case Ok(Ok(()))   => HealthReport.makeOutcome(name, true, durationMs, None)
                case Ok(Err(msg)) => HealthReport.makeOutcome(name, false, durationMs, Some(msg))
                case Err(aborted) => HealthReport.makeOutcome(name, false, durationMs, Some("Aborted: ${RichString.toString(aborted)}"))
            }
        }, probes);
        let allHealthy = List.forAll(HealthReport.outcomeHealthy, outcomes);
        HealthReport.make(allHealthy, false, outcomes)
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
            |> Router.get(path, () -> HealthReport.toResponse(evaluate(h)))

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
                    HealthReport.make(false, true, Nil) |> HealthReport.toResponse
                } else {
                    HealthReport.toResponse(evaluate(h))
                }
            })

}
