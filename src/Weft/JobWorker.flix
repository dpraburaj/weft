pub mod Weft.JobWorker {
    use Time.Clock
    use Weft.Job
    use Weft.JobContract
    use Weft.JobContract.JobContractMeta
    use Weft.JobError
    use Weft.JobHandler
    use Weft.JobStore
    use Weft.JobWorker.Config
    use Weft.JobWorker.Registry
    use Weft.Random
    use Weft.Server
    use Weft.Tracing
    use Weft.ValidationError
    use Weft.WorkerHandle

    import java.lang.OutOfMemoryError
    import java.lang.Throwable

    ///
    /// Configuration for a job worker / background runner.
    ///
    pub enum Config {
        case Config({
            queue          = String,
            concurrency    = Int32,
            pollIntervalMs = Int64,
            retryBackoffMs = Int64
        })
    }

    ///
    /// Effect-polymorphic registry mapping job `kind` strings to handlers and optional
    /// typed `JobContractMeta` snapshots (for coverage checks, `ContractFuzz`, and `Weft.Admin.Ops`).
    ///
    pub enum Registry[ef: Eff] {
        case Registry(Map[String, JobHandler[ef]], List[JobContractMeta])
    }

    // --- Worker Configuration ---

    pub def defaultConfig(): Config =
        Config.Config({
            queue          = "default",
            concurrency    = 2,
            pollIntervalMs = 200i64,
            retryBackoffMs = 1000i64
        })

    pub def withQueue(q: String, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ queue = q | r })

    pub def withConcurrency(n: Int32, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ concurrency = Int32.max(1, n) | r })

    pub def withPollIntervalMs(ms: Int64, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ pollIntervalMs = Int64.max(10i64, ms) | r })

    pub def withRetryBackoffMs(ms: Int64, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ retryBackoffMs = Int64.max(0i64, ms) | r })

    pub def cfgQueue(cfg: Config): String         = let Config.Config(r) = cfg; r#queue
    pub def cfgConcurrency(cfg: Config): Int32    = let Config.Config(r) = cfg; r#concurrency
    pub def cfgPollIntervalMs(cfg: Config): Int64 = let Config.Config(r) = cfg; r#pollIntervalMs
    pub def cfgRetryBackoffMs(cfg: Config): Int64 = let Config.Config(r) = cfg; r#retryBackoffMs

    // --- Handler Registry ---

    ///
    /// Returns an empty pure `Registry[{}]`.
    ///
    pub def emptyRegistry(): Registry[{}] = Registry.Registry(Map.empty(), Nil)

    ///
    /// Registers a handler for `kind`, widening the registry's effect row to `ef1 + ef2`.
    ///
    pub def register(kind: String, h: JobHandler[ef1], reg: Registry[ef2]): Registry[ef1 + ef2] =
        let Registry.Registry(m, metas) = reg;
        let widenedMap: Map[String, JobHandler[ef1 + ef2]] =
            Map.map(existing -> j -> checked_ecast(existing(j)), m);
        let widenedHandler: JobHandler[ef1 + ef2] = j -> checked_ecast(h(j));
        Registry.Registry(Map.insert(kind, widenedHandler, widenedMap), metas)

    ///
    /// Registers a typed handler backed by a `Weft.JobContract[p]`.
    /// Automatically decodes `Job.payload(job)` via the contract's `Codec[p]` (failing with
    /// `JobError` on schema violation) and records `JobContract.meta(contract)` on the registry.
    ///
    pub def implement(
        contract: JobContract[p],
        h: p -> Unit \ ef1,
        reg: Registry[ef2]
    ): Registry[ef1 + ef2 + JobError] = {
        let k = JobContract.kind(contract);
        let wrapped: JobHandler[ef1 + JobError] = job ->
            match JobContract.decodeJob(contract, job) {
                case Ok(payload) => h(payload)
                case Err(errs)   => JobError.fail("Invalid payload for job '${k}': ${ValidationError.summary(errs)}")
            };
        let Registry.Registry(m, metas) = register(k, wrapped, reg);
        let filteredMetas = List.filter(cm -> JobContract.metaKind(cm) != k, metas);
        Registry.Registry(m, JobContract.meta(contract) :: filteredMetas)
    }

    ///
    /// Wraps every registered job handler in `reg` with middleware `mw` (analogous to
    /// `Router.withMiddleware`). Ideal for installing `Db.withTracing`, `HttpClient.withTracing`,
    /// or `JobQueue.withTracing` inside `runNextTraced`'s active consumer span with zero changes
    /// to individual job handlers.
    ///
    pub def withMiddleware(
        mw: JobHandler[ef1] -> JobHandler[ef2],
        reg: Registry[ef1]
    ): Registry[ef2] = {
        let Registry.Registry(m, metas) = reg;
        Registry.Registry(Map.map(mw, m), metas)
    }

    ///
    /// Looks up a handler by job `kind`.
    ///
    pub def lookup(kind: String, reg: Registry[ef]): Option[JobHandler[ef]] =
        let Registry.Registry(m, _) = reg;
        Map.get(kind, m)

    ///
    /// Lists all registered job kinds.
    ///
    pub def registeredKinds(reg: Registry[ef]): List[String] =
        let Registry.Registry(m, _) = reg;
        Map.keysOf(m) |> Set.toList

    ///
    /// Lists all typed `JobContractMeta` definitions registered via `JobWorker.implement`
    /// in registration order.
    ///
    pub def contracts(reg: Registry[ef]): List[JobContractMeta] =
        let Registry.Registry(_, metas) = reg;
        List.reverse(metas)

    ///
    /// Startup/test contract coverage check: verifies that every expected `JobContractMeta`
    /// has a registered handler in `reg`. Returns `Err(missingKinds)` if any are unregistered.
    ///
    pub def verifyCoverage(
        expected: List[JobContractMeta],
        reg: Registry[ef]
    ): Result[List[String], Unit] = {
        let missing = expected
            |> List.map(JobContract.metaKind)
            |> List.filter(k -> Option.isEmpty(lookup(k, reg)));
        if (List.isEmpty(missing)) Ok(()) else Err(missing)
    }

    ///
    /// Test helper asserting that every expected `JobContractMeta` is registered in `reg`.
    ///
    pub def assertCoverage(
        expected: List[JobContractMeta],
        reg: Registry[ef]
    ): Unit \ Assert =
        match verifyCoverage(expected, reg) {
            case Ok(()) => ()
            case Err(missing) =>
                let list = String.intercalate(", ", missing);
                Assert.fail("Unregistered JobContract handler(s) in JobWorker.Registry: ${list}")
        }

    // --- Execution ---

    ///
    /// Claims and processes at most one due job from `cfg#queue`.
    ///
    /// - Returns `true` if a job was claimed and processed (succeeded, scheduled for retry, or dead-lettered).
    /// - Returns `false` if no due job was available.
    /// - Completely effect-polymorphic (no `IO` required!) so it runs identically in pure tests and live servers.
    ///
    pub def runNext(
        cfg: Config,
        reg: Registry[ef]
    ): Bool \ (ef - JobError - Abort) + {JobStore, Clock, Logger} =
        let now = Clock.now();
        match JobStore.claimNext(cfgQueue(cfg), now) {
            case None => false
            case Some(job) =>
                let kind = Job.kind(job);
                match lookup(kind, reg) {
                    case None =>
                        markMissingHandlerDead(job);
                        true
                    case Some(handlerFn) =>
                        let execRes = execHandler(handlerFn, job);
                        finalizeJobAttempt(cfg, job, execRes);
                        true
                }
        }

    ///
    /// Like `runNext`, restoring the originating W3C `traceparent` stored on `Job.traceparent(job)`
    /// as a child `"consumer"` span (`job.process <kind>`) via `Tracing.withContext`, so all
    /// `Db.withTracing`, `HttpClient.withTracing`, and nested `JobQueue.withTracing` spans inside
    /// the job link cleanly back to the originating HTTP trace.
    ///
    pub def runNextTraced(
        cfg: Config,
        reg: Registry[ef]
    ): Bool \ (ef - JobError - Abort) + {JobStore, Clock, Logger, Tracing, Random} =
        let now = Clock.now();
        match JobStore.claimNext(cfgQueue(cfg), now) {
            case None => false
            case Some(job) =>
                let kind = Job.kind(job);
                match lookup(kind, reg) {
                    case None =>
                        markMissingHandlerDead(job);
                        true
                    case Some(handlerFn) =>
                        let parentOpt = Option.flatMap(Tracing.parseTraceparent, Job.traceparent(job));
                        let (childCtx, parentSpanId) = match parentOpt {
                            case Some(p) => (Tracing.newChild(p), Some(Tracing.spanId(p)))
                            case None    => (Tracing.newRoot(), None)
                        };
                        let startMs = Clock.now();
                        let execRes = Tracing.withContext(childCtx, () -> execHandler(handlerFn, job));
                        if (Tracing.isSampled(childCtx)) {
                            let endMs = Clock.now();
                            let (statusOk, errOpt) = match execRes {
                                case Ok(())   => (true, None)
                                case Err(msg) => (false, Some(msg))
                            };
                            let attrs = Map#{
                                "messaging.system"      => "weft.jobs",
                                "messaging.destination" => Job.queue(job),
                                "job.id"                => "${Job.id(job)}",
                                "job.kind"              => kind,
                                "job.attempt"           => "${Job.attempts(job)}",
                                "job.max_attempts"      => "${Job.maxAttempts(job)}"
                            };
                            Tracing.recordSpan(Tracing.makeSpan(
                                "job.process ${kind}",
                                "consumer",
                                Tracing.traceId(childCtx),
                                Tracing.spanId(childCtx),
                                parentSpanId,
                                startMs,
                                endMs,
                                statusOk,
                                errOpt,
                                attrs
                            ))
                        } else ();
                        finalizeJobAttempt(cfg, job, execRes);
                        true
                }
        }

    def markMissingHandlerDead(job: Job): Unit \ {JobStore, Clock, Logger} = {
        let id = Job.id(job);
        let attempt = Job.attempts(job);
        let kind = Job.kind(job);
        let msg = "No handler registered for job kind '${kind}'";
        let _ = JobStore.markDeadAttempt(id, attempt, msg, Clock.now());
        Logger.fatal("Job #${id} (${kind}) dead: ${msg}")
    }

    def execHandler(
        handlerFn: JobHandler[ef],
        job: Job
    ): Result[String, Unit] \ (ef - JobError - Abort) =
        run {
            try {
                Ok(handlerFn(job))
            } catch {
                case oom: OutOfMemoryError =>
                    unsafe IO { throw oom }
                case ex: Throwable =>
                    let msg = unsafe IO {
                        "Unhandled ${Server.formatThrowable(ex)}"
                    };
                    Err(msg)
            }
        } with handler JobError {
            def fail(reason, _k) = Err(reason)
        } with handler Abort {
            def abort(reason, _k) = Err("Aborted: ${RichString.toString(reason)}")
        }

    def finalizeJobAttempt(
        cfg: Config,
        job: Job,
        execRes: Result[String, Unit]
    ): Unit \ {JobStore, Clock, Logger} = {
        let id = Job.id(job);
        let attempt = Job.attempts(job);
        let kind = Job.kind(job);
        let doneAt = Clock.now();
        match execRes {
            case Ok(()) =>
                let updated = JobStore.markCompletedAttempt(id, attempt, doneAt);
                if (updated)
                    Logger.info("Job #${id} (${kind}) completed (attempt ${attempt}/${Job.maxAttempts(job)})")
                else
                    Logger.warn("Job #${id} (${kind}) attempt ${attempt} completed after lease was reclaimed; ignoring stale update")
            case Err(reason) =>
                if (attempt < Job.maxAttempts(job)) {
                    let backoff = computeBackoff(cfgRetryBackoffMs(cfg), attempt);
                    let nextRunAt = saturatingAddInt64(doneAt, backoff);
                    let updated = JobStore.markRetryAttempt(id, attempt, nextRunAt, reason, doneAt);
                    if (updated)
                        Logger.warn("Job #${id} (${kind}) failed attempt ${attempt}/${Job.maxAttempts(job)}, retrying in ${backoff}ms: ${reason}")
                    else
                        Logger.warn("Job #${id} (${kind}) attempt ${attempt} failed after lease was reclaimed; ignoring stale retry")
                } else {
                    let updated = JobStore.markDeadAttempt(id, attempt, reason, doneAt);
                    if (updated)
                        Logger.fatal("Job #${id} (${kind}) exhausted ${Job.maxAttempts(job)} attempts -> dead: ${reason}")
                    else
                        Logger.warn("Job #${id} (${kind}) attempt ${attempt} exhausted after lease was reclaimed; ignoring stale dead-letter")
                }
        }
    }

    ///
    /// Processes all currently due jobs in `cfg#queue` until none remain, returning the
    /// number of jobs processed.
    ///
    pub def drain(
        cfg: Config,
        reg: Registry[ef]
    ): Int32 \ (ef - JobError - Abort) + {JobStore, Clock, Logger} =
        def loop(processed: Int32) = {
            if (runNext(cfg, reg))
                loop(processed + 1)
            else
                processed
        };
        loop(0)

    ///
    /// Like `drain`, executing every due job via `runNextTraced` so W3C trace contexts
    /// propagate end-to-end into background worker spans.
    ///
    pub def drainTraced(
        cfg: Config,
        reg: Registry[ef]
    ): Int32 \ (ef - JobError - Abort) + {JobStore, Clock, Logger, Tracing, Random} =
        def loop(processed: Int32) = {
            if (runNextTraced(cfg, reg))
                loop(processed + 1)
            else
                processed
        };
        loop(0)

    ///
    /// Reclaims any jobs stuck in `Running` for longer than `leaseTimeoutMs` milliseconds
    /// (e.g. after a worker crash), resetting them to `Pending` (or `Dead` if max attempts
    /// were exhausted). Returns the number of reclaimed jobs.
    ///
    pub def reclaimStale(leaseTimeoutMs: Int64): Int32 \ {JobStore, Clock} = {
        let now = Clock.now();
        let staleBefore = now - Int64.max(0i64, leaseTimeoutMs);
        JobStore.reclaimStale(staleBefore, now)
    }

    ///
    /// Starts `cfg#concurrency` background Java 21 virtual threads that continuously
    /// invoke `runOnce()` (typically `() -> run { JobWorker.runNext(cfg, reg) } with ...`).
    ///
    /// Waits on an interrupt-free stop latch for `cfg#pollIntervalMs` when idle so
    /// `WorkerHandle.stop` / `WorkerHandle.stopGracefully` wakes idle workers immediately
    /// while allowing in-flight jobs to finish cleanly before shutting down.
    ///
    pub def startBackground(cfg: Config, runOnce: Unit -> Bool \ IO): WorkerHandle \ IO = {
        let pollMs = cfgPollIntervalMs(cfg);
        WorkerHandle.spawnLoop(
            "weft-worker-${cfgQueue(cfg)}",
            cfgConcurrency(cfg),
            pollMs,
            Int64.max(50i64, pollMs),
            "weft.jobs",
            runOnce
        )
    }

    ///
    /// Exponential backoff: `baseMs * 2^(attempt - 1)` capped at 2^10x with Int64 overflow saturation.
    ///
    pub def computeBackoff(baseMs: Int64, attempt: Int32): Int64 = {
        let safeBase = Int64.max(0i64, baseMs);
        let exp = Int32.min(10, Int32.max(0, attempt - 1));
        def loop(n: Int32, acc: Int64): Int64 =
            if (n <= 0) acc
            else if (acc > Int64.maxValue() / 2i64) Int64.maxValue()
            else loop(n - 1, acc * 2i64);
        loop(exp, safeBase)
    }

    def saturatingAddInt64(a: Int64, b: Int64): Int64 =
        if (b > 0i64 and a > Int64.maxValue() - b) Int64.maxValue()
        else if (b < 0i64 and a < Int64.minValue() - b) Int64.minValue()
        else a + b

}
