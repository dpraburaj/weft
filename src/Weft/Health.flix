pub mod Weft.Health {
    use Time.Clock
    use Util.Json
    use Util.Json.Json.JString
    use Util.Json.ToJson
    use Weft.Db
    use Weft.Db.Postgres
    use Weft.Db.Sqlite
    use Weft.DbError
    use Weft.Health
    use Weft.Health.CheckOutcome
    use Weft.Health.DrainState
    use Weft.Health.Report
    use Weft.IntoResponse
    use Weft.Response
    use Weft.Router
    use Weft.Server
    use Weft.Status

    import java.lang.Exception
    import java.lang.InterruptedException
    import java.lang.{Object => JObject}
    import java.lang.Runnable
    import java.lang.System
    import java.lang.Thread
    import java.lang.Throwable
    import java.util.Objects
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.TimeUnit
    import java.util.concurrent.atomic.AtomicBoolean
    import java.util.concurrent.atomic.AtomicReference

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

    def serializeReportJson(includeErrors: Bool, r: Report): Json = {
        let Report.Report(x) = r;
        let statusStr =
            if (x#draining) "draining"
            else if (x#healthy) "ok"
            else "degraded";
        // Failure-sticky deduplication: if duplicate check names exist, a "down" outcome
        // can never be overwritten by an "up" outcome.
        let merged = List.foldLeft((acc, o) -> {
            let CheckOutcome.CheckOutcome(c) = o;
            match Map.get(c#name, acc) {
                case Some(CheckOutcome.CheckOutcome(prev)) if not prev#healthy and c#healthy => acc
                case _ => Map.insert(c#name, o, acc)
            }
        }, Map.empty(), x#checks);
        let checksObj = Map.toList(merged)
            |> List.map(match (name, o) -> {
                let CheckOutcome.CheckOutcome(c) = o;
                let base =
                    ("status",      JString(if (c#healthy) "up" else "down")) ::
                    ("duration_ms", ToJson.toJson(c#durationMs)) ::
                    Nil;
                let withErr = if (not includeErrors) base else match c#error {
                    case Some(msg) => ("error", JString(msg)) :: base
                    case None      => base
                };
                (name, Json.JObject(List.toMap(withErr)))
            })
            |> List.toMap
            |> Json.JObject;
        Json.JObject(Map#{
            "status" => JString(statusStr),
            "checks" => checksObj
        })
    }

    pub def reportToJson(r: Report): Json =
        serializeReportJson(true, r)

    ///
    /// Renders `r` as JSON with raw internal dependency error strings omitted (safe for
    /// unauthenticated public `/readyz` endpoints).
    ///
    pub def reportToPublicJson(r: Report): Json =
        serializeReportJson(false, r)

    ///
    /// Renders `r` as `200 OK` JSON when healthy (and not draining), or `503 Service Unavailable`
    /// JSON when degraded or draining (with `Cache-Control: no-store`).
    ///
    pub def reportToResponse(r: Report): Response = {
        let st = if (reportHealthy(r) and not reportDraining(r))
            Status.ok()
        else
            Status.serviceUnavailable();
        Response.encodeJsonWithStatus(st, reportToJson(r))
            |> Response.withHeader("Cache-Control", "no-store")
    }

    ///
    /// Like `reportToResponse`, omitting internal error strings from the JSON body.
    ///
    pub def reportToPublicResponse(r: Report): Response = {
        let st = if (reportHealthy(r) and not reportDraining(r))
            Status.ok()
        else
            Status.serviceUnavailable();
        Response.encodeJsonWithStatus(st, reportToPublicJson(r))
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
    /// Registers (or replaces by `name`) a named readiness check returning `Ok(())` when healthy
    /// or `Err(reason)` when unhealthy.
    ///
    pub def check(
        name: String,
        probe: Unit -> Result[String, Unit] \ ef1,
        h: Health[ef2]
    ): Health[ef1 + ef2] = {
        let Health.Health(existing) = h;
        let deduped = List.filter(match (n, _) -> n != name, existing);
        let widened = List.map(match (n, f) -> (n, () -> checked_ecast(f())), deduped);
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
    /// isolating `Abort` and JVM `Exception` failures so a crashing probe reports `down` cleanly,
    /// and returning a `Report`.
    ///
    pub def evaluate(h: Health[ef]): Report \ (ef - Abort) + Clock = {
        let Health.Health(probes) = h;
        let outcomes = List.map(match (name, probe) -> {
            let startMs = Clock.now();
            let outcomeRes = try {
                match Abort.runWithResult(() -> probe()) {
                    case Ok(Ok(()))   => Ok(())
                    case Ok(Err(msg)) => Err(msg)
                    case Err(aborted) => Err("Aborted: ${RichString.toString(aborted)}")
                }
            } catch {
                case ex: Exception =>
                    let msg = unsafe IO { Server.formatThrowable(checked_cast(ex)) };
                    Err("Exception: ${msg}")
            };
            let durationMs = Int64.max(0i64, Clock.now() - startMs);
            match outcomeRes {
                case Ok(())   => makeOutcome(name, true, durationMs, None)
                case Err(msg) => makeOutcome(name, false, durationMs, Some(msg))
            }
        }, probes);
        let allHealthy = List.forAll(outcomeHealthy, outcomes);
        makeReport(allHealthy, false, outcomes)
    }

    ///
    /// Evaluates all IO health probes concurrently on virtual threads with a strict per-check
    /// timeout (`timeoutMs`), so a single hung dependency can never stall `/readyz` indefinitely.
    ///
    pub def evaluateWithTimeout(timeoutMs: Int64, h: Health[IO]): Report \ IO = {
        let Health.Health(probes) = h;
        let safeTimeout = Int64.max(1i64, timeoutMs);
        let launched = List.map(match (name, probe) -> {
            let latch = new CountDownLatch(1);
            let resultRef: AtomicReference[JObject] = new AtomicReference();
            let startMs = System.currentTimeMillis();
            let worker = Thread.ofVirtual().name("weft-health-${name}").start(new Runnable {
                def $run(_this: Runnable): Unit \ IO = {
                    let res = try {
                        probe()
                    } catch {
                        case ex: Throwable =>
                            Err("Throwable: ${Server.formatThrowable(ex)}")
                    };
                    let dur = Int64.max(0i64, System.currentTimeMillis() - startMs);
                    let outcome = match res {
                        case Ok(())   => makeOutcome(name, true, dur, None)
                        case Err(msg) => makeOutcome(name, false, dur, Some(msg))
                    };
                    resultRef.set(unchecked_cast(outcome as JObject));
                    latch.countDown()
                }
            });
            (name, startMs, latch, resultRef, worker)
        }, probes);
        let deadline = System.currentTimeMillis() + safeTimeout;
        let outcomes = List.map(match (name, startMs, latch, resultRef, worker) -> {
            let rem = Int64.max(0i64, deadline - System.currentTimeMillis());
            let done = try {
                latch.await(rem, TimeUnit.MILLISECONDS)
            } catch {
                case _: InterruptedException =>
                    Thread.currentThread().interrupt();
                    false
            };
            if (done) {
                let raw = resultRef.get();
                if (Objects.isNull(raw))
                    makeOutcome(name, false, Int64.max(0i64, System.currentTimeMillis() - startMs), Some("Health probe returned no result"))
                else
                    unchecked_cast(raw as CheckOutcome)
            } else {
                worker.interrupt();
                makeOutcome(name, false, Int64.max(0i64, System.currentTimeMillis() - startMs), Some("Health probe timed out after ${safeTimeout}ms"))
            }
        }, launched);
        let allHealthy = List.forAll(outcomeHealthy, outcomes);
        makeReport(allHealthy, false, outcomes)
    }

    ///
    /// Mounts a readiness probe that evaluates all IO checks concurrently with `timeoutMs`
    /// and redacts raw internal error details when `publicMode` is `true`.
    ///
    pub def readinessRouteWithTimeout(
        path: String,
        timeoutMs: Int64,
        publicMode: Bool,
        drainStateOpt: Option[DrainState],
        h: Health[IO]
    ): Router[IO] =
        Router.empty()
            |> Router.get(path, () -> {
                let draining = match drainStateOpt {
                    case Some(ds) => isDraining(ds)
                    case None     => false
                };
                let report = if (draining) makeReport(false, true, Nil)
                             else evaluateWithTimeout(timeoutMs, h);
                if (publicMode) reportToPublicResponse(report)
                else reportToResponse(report)
            })

    ///
    /// Mounts a public readiness probe omitting raw internal dependency error strings.
    ///
    pub def publicReadinessRoute(path: String, h: Health[ef]): Router[(ef - Abort) + Clock] =
        Router.empty()
            |> Router.get(path, () -> reportToPublicResponse(evaluate(h)))

    ///
    /// Like `publicReadinessRoute`, additionally honoring `drainState`.
    ///
    pub def publicReadinessRouteWithDrain(
        path: String,
        drainState: DrainState,
        h: Health[ef]
    ): Router[(ef - Abort) + {Clock, IO}] =
        Router.empty()
            |> Router.get(path, () -> {
                if (isDraining(drainState)) {
                    makeReport(false, true, Nil) |> reportToPublicResponse
                } else {
                    reportToPublicResponse(evaluate(h))
                }
            })

    ///
    /// Mounts a fast, zero-dependency liveness probe (e.g. `Health.livenessRoute("/healthz")`)
    /// returning `200 OK` `{"status":"ok"}`.
    ///
    pub def livenessRoute(path: String): Router[{}] =
        Router.empty()
            |> Router.get(path, () ->
                Response.encodeJson(Json.JObject(Map#{"status" => JString("ok")}))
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
