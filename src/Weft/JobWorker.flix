pub mod Weft.JobWorker {
    use Time.Clock
    use Weft.Job
    use Weft.JobError
    use Weft.JobHandler
    use Weft.JobStore
    use Weft.JobWorker.Config
    use Weft.JobWorker.Registry
    use Weft.Server
    use Weft.WorkerHandle

    import java.lang.Exception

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
    /// Effect-polymorphic registry mapping job `kind` strings to handlers.
    ///
    pub enum Registry[ef: Eff] {
        case Registry(Map[String, JobHandler[ef]])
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
    pub def emptyRegistry(): Registry[{}] = Registry.Registry(Map.empty())

    ///
    /// Registers a handler for `kind`, widening the registry's effect row to `ef1 + ef2`.
    ///
    pub def register(kind: String, h: JobHandler[ef1], reg: Registry[ef2]): Registry[ef1 + ef2] =
        let Registry.Registry(m) = reg;
        let widenedMap: Map[String, JobHandler[ef1 + ef2]] =
            Map.map(existing -> j -> checked_ecast(existing(j)), m);
        let widenedHandler: JobHandler[ef1 + ef2] = j -> checked_ecast(h(j));
        Registry.Registry(Map.insert(kind, widenedHandler, widenedMap))

    ///
    /// Looks up a handler by job `kind`.
    ///
    pub def lookup(kind: String, reg: Registry[ef]): Option[JobHandler[ef]] =
        let Registry.Registry(m) = reg;
        Map.get(kind, m)

    ///
    /// Lists all registered job kinds.
    ///
    pub def registeredKinds(reg: Registry[ef]): List[String] =
        let Registry.Registry(m) = reg;
        Map.keysOf(m) |> Set.toList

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
                let id = Job.id(job);
                let kind = Job.kind(job);
                match lookup(kind, reg) {
                    case None =>
                        let msg = "No handler registered for job kind '${kind}'";
                        JobStore.markDead(id, msg, Clock.now());
                        Logger.fatal("Job #${id} (${kind}) dead: ${msg}");
                        true
                    case Some(handlerFn) =>
                        let execRes = run {
                            try {
                                Ok(handlerFn(job))
                            } catch {
                                case ex: Exception =>
                                    let msg = unsafe IO {
                                        "Unhandled ${Server.formatThrowable(checked_cast(ex))}"
                                    };
                                    Err(msg)
                            }
                        } with handler JobError {
                            def fail(reason, _k) = Err(reason)
                        } with handler Abort {
                            def abort(reason, _k) = Err("Aborted: ${RichString.toString(reason)}")
                        };
                        let doneAt = Clock.now();
                        match execRes {
                            case Ok(()) =>
                                JobStore.markCompleted(id, doneAt);
                                Logger.info("Job #${id} (${kind}) completed (attempt ${Job.attempts(job)}/${Job.maxAttempts(job)})");
                                true
                            case Err(reason) =>
                                if (Job.attempts(job) < Job.maxAttempts(job)) {
                                    let backoff = computeBackoff(cfgRetryBackoffMs(cfg), Job.attempts(job));
                                    let nextRunAt = doneAt + backoff;
                                    JobStore.markRetry(id, nextRunAt, reason, doneAt);
                                    Logger.warn("Job #${id} (${kind}) failed attempt ${Job.attempts(job)}/${Job.maxAttempts(job)}, retrying in ${backoff}ms: ${reason}");
                                    true
                                } else {
                                    JobStore.markDead(id, reason, doneAt);
                                    Logger.fatal("Job #${id} (${kind}) exhausted ${Job.maxAttempts(job)} attempts -> dead: ${reason}");
                                    true
                                }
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
    /// Exponential backoff: `baseMs * 2^(attempt - 1)` capped at 2^10x to avoid overflow.
    ///
    def computeBackoff(baseMs: Int64, attempt: Int32): Int64 =
        let exp = Int32.min(10, Int32.max(0, attempt - 1));
        def pow2(n: Int32, acc: Int64): Int64 =
            if (n <= 0) acc else pow2(n - 1, acc * 2i64);
        baseMs * pow2(exp, 1i64)

}
