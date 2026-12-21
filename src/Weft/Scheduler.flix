pub mod Weft.Scheduler {
    use Time.Clock
    use Weft.Cache
    use Weft.JobQueue
    use Weft.Json
    use Weft.Random
    use Weft.Schedule
    use Weft.Schedule.Task
    use Weft.Scheduler
    use Weft.ScheduleStore
    use Weft.Server
    use Weft.WorkerHandle

    import java.lang.OutOfMemoryError
    import java.lang.Throwable

    ///
    /// An immutable, effect-polymorphic recurring task scheduler (inspired by Laravel's
    /// task scheduling).
    ///
    /// Tasks accumulate their effect row via Boolean union (`ef1 + ef2`) just like
    /// `Router[ef]` and `JobRegistry[ef]`. `Scheduler.tick` runs 100% purely in tests
    /// with `ScheduleStore.runPure` and deterministic `Clock`, or continuously on a
    /// Java 21 virtual thread via `Scheduler.startBackground`.
    ///
    pub enum Scheduler[ef: Eff] {
        case Scheduler(List[Task[ef]])
    }

    ///
    /// Returns an empty pure scheduler (`Scheduler[{}]`).
    ///
    pub def empty(): Scheduler[{}] =
        Scheduler.Scheduler(Nil)

    ///
    /// Registers a named recurring task running `action` whenever `sched` is due.
    ///
    pub def task(
        name: String,
        sched: Schedule,
        action: Unit -> Unit \ ef1,
        s: Scheduler[ef2]
    ): Scheduler[ef1 + ef2] = {
        let Scheduler.Scheduler(existing) = s;
        let widened = List.map(widenTask, existing);
        let newTask: Task[ef1 + ef2] =
            Schedule.task(name, sched, () -> checked_ecast(action()));
        Scheduler.Scheduler(List.append(widened, newTask :: Nil))
    }

    ///
    /// Registers a recurring task guarded by an atomic `Cache` lock (`lockTtlMs`) so
    /// concurrent scheduler ticks or nodes never execute the same task simultaneously
    /// (like Laravel's `->withoutOverlapping()`). Uses a unique `Random` owner token per
    /// tick so two nodes ticking in the same millisecond never collide on lock ownership.
    ///
    pub def taskWithoutOverlapping(
        name: String,
        sched: Schedule,
        lockTtlMs: Int64,
        action: Unit -> Unit \ ef1,
        s: Scheduler[ef2]
    ): Scheduler[ef1 + ef2 + {Cache, Clock, Random, Abort}] = {
        let lockKey = "_weft_sched_lock:${name}";
        let guarded: Unit -> Unit \ ef1 + {Cache, Clock, Random, Abort} = () -> {
            let owner = "sched:${name}:${Random.tokenBase64Url(12)}";
            let _ = Cache.withLockOwnerAbort(lockKey, owner, lockTtlMs, () -> action());
            ()
        };
        task(name, sched, guarded, s)
    }

    ///
    /// Registers a recurring task that dispatches a background job via `JobQueue`
    /// whenever `sched` is due (like Laravel's `Schedule::job(...)`).
    ///
    pub def dispatchJob(
        name: String,
        sched: Schedule,
        kind: String,
        payload: Json,
        s: Scheduler[ef]
    ): Scheduler[ef + JobQueue] =
        task(name, sched, () -> {
            let _ = JobQueue.dispatch(kind, payload);
            ()
        }, s)

    ///
    /// Registers a recurring task that dispatches an idempotent `uniqueKey` background job
    /// (`"sched:<name>"`) so queued work never piles up if a previous run is still pending/running.
    ///
    pub def dispatchUniqueJob(
        name: String,
        sched: Schedule,
        kind: String,
        payload: Json,
        s: Scheduler[ef]
    ): Scheduler[ef + JobQueue] =
        task(name, sched, () -> {
            let _ = JobQueue.dispatchUnique("sched:${name}", kind, payload);
            ()
        }, s)

    ///
    /// Returns `(taskName, scheduleDescription)` pairs for all registered tasks.
    ///
    pub def describe(s: Scheduler[ef]): List[(String, String)] = {
        let Scheduler.Scheduler(tasks) = s;
        List.map(t -> (Schedule.taskName(t), "${Schedule.taskSchedule(t)}"), tasks)
    }

    ///
    /// Evaluates every registered task against `Clock.now()` and `ScheduleStore`, running
    /// all due tasks in registration order.
    ///
    /// - Catches `Abort` per task and logs failures via `Logger` so one failing task
    ///   never prevents subsequent tasks from running.
    /// - Records each executed task's timestamp in `ScheduleStore`.
    /// - Returns the list of task names that executed during this tick.
    ///
    pub def tick(s: Scheduler[ef]): List[String] \ (ef - Abort) + {ScheduleStore, Clock, Logger} = {
        let Scheduler.Scheduler(tasks) = s;
        let nowMs = Clock.now();
        List.foldLeft((ranAcc, t) -> {
            let tName = Schedule.taskName(t);
            let lastRun = ScheduleStore.getLastRun(tName);
            if (Schedule.isDue(Schedule.taskSchedule(t), lastRun, nowMs) and ScheduleStore.claimRun(tName, lastRun, nowMs)) {
                let res = try {
                    match Abort.runWithResult(() -> (Schedule.taskAction(t))()) {
                        case Ok(())      => Ok(())
                        case Err(reason) => Err("aborted: ${RichString.toString(reason)}")
                    }
                } catch {
                    case oom: OutOfMemoryError =>
                        unsafe IO { throw oom }
                    case ex: Throwable =>
                        let msg = unsafe IO {
                            "threw ${Server.formatThrowable(ex)}"
                        };
                        Err(msg)
                };
                match res {
                    case Ok(()) =>
                        Logger.info("Scheduled task '${tName}' completed")
                    case Err(reason) =>
                        Logger.fatal("Scheduled task '${tName}' ${reason}")
                };
                tName :: ranAcc
            } else {
                ranAcc
            }
        }, Nil, tasks) |> List.reverse
    }

    ///
    /// Starts a single Java 21 virtual thread (`weft-scheduler`) that invokes `runTick()`
    /// every `pollIntervalMs` milliseconds until `WorkerHandle.stop` / `stopGracefully` is called.
    ///
    pub def startBackground(pollIntervalMs: Int64, runTick: Unit -> List[String] \ IO): WorkerHandle \ IO = {
        let safePoll = Int64.max(10i64, pollIntervalMs);
        WorkerHandle.spawnLoop(
            "weft-scheduler",
            1,
            safePoll,
            Int64.max(50i64, safePoll),
            "weft.scheduler",
            () -> {
                let _ = runTick();
                false
            }
        )
    }

    def widenTask(t: Task[ef1]): Task[ef1 + ef2] =
        Schedule.task(
            Schedule.taskName(t),
            Schedule.taskSchedule(t),
            () -> checked_ecast((Schedule.taskAction(t))())
        )

}
