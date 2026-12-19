pub mod Weft.Scheduler {
    use Time.Clock
    use Weft.Cache
    use Weft.JobQueue
    use Weft.Json
    use Weft.Schedule
    use Weft.ScheduledTask
    use Weft.Scheduler
    use Weft.ScheduleStore
    use Weft.WorkerHandle

    import java.util.Objects
    import java.lang.Exception
    import java.lang.InterruptedException
    import java.lang.Runnable
    import java.lang.Thread
    import java.lang.Throwable
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.TimeUnit
    import java.util.concurrent.atomic.AtomicBoolean
    import java.util.logging.{Logger => JulLogger}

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
        case Scheduler(List[ScheduledTask[ef]])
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
        let newTask: ScheduledTask[ef1 + ef2] =
            ScheduledTask.make(name, sched, () -> checked_ecast(action()));
        Scheduler.Scheduler(List.append(widened, newTask :: Nil))
    }

    ///
    /// Registers a recurring task guarded by an atomic `Cache` lock (`lockTtlMs`) so
    /// concurrent scheduler ticks or nodes never execute the same task simultaneously
    /// (like Laravel's `->withoutOverlapping()`).
    ///
    pub def taskWithoutOverlapping(
        name: String,
        sched: Schedule,
        lockTtlMs: Int64,
        action: Unit -> Unit \ ef1,
        s: Scheduler[ef2]
    ): Scheduler[ef1 + ef2 + {Cache, Clock, Abort}] = {
        let lockKey = "_weft_sched_lock:${name}";
        let guarded: Unit -> Unit \ ef1 + {Cache, Clock, Abort} = () -> {
            let owner = "sched:${name}:${Clock.now()}";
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
        List.map(t -> (ScheduledTask.name(t), "${ScheduledTask.schedule(t)}"), tasks)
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
            let tName = ScheduledTask.name(t);
            let lastRun = ScheduleStore.getLastRun(tName);
            if (Schedule.isDue(ScheduledTask.schedule(t), lastRun, nowMs)) {
                ScheduleStore.recordRun(tName, nowMs);
                let res = try {
                    match Abort.runWithResult(() -> (ScheduledTask.action(t))()) {
                        case Ok(())      => Ok(())
                        case Err(reason) => Err("aborted: ${RichString.toString(reason)}")
                    }
                } catch {
                    case ex: Exception =>
                        let msg = unsafe IO {
                            let raw = ex.getMessage();
                            let cls = ex.getClass().getSimpleName();
                            "threw ${cls}: ${if (Objects.isNull(raw)) "no message" else raw}"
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
        let running = new AtomicBoolean(true);
        let stopSignal = new CountDownLatch(1);
        let safePoll = Int64.max(10i64, pollIntervalMs);
        let taskRunnable = new Runnable {
            def $run(_this: Runnable): Unit \ IO =
                schedulerLoop(running, stopSignal, safePoll, runTick)
        };
        let thread = Thread.ofVirtual().name("weft-scheduler").start(taskRunnable);
        WorkerHandle.WorkerHandle(running, stopSignal, thread :: Nil)
    }

    def schedulerLoop(running: AtomicBoolean, stopSignal: CountDownLatch, pollMs: Int64, runTick: Unit -> List[String] \ IO): Unit \ IO = {
        if (running.get()) {
            let _ = try {
                runTick()
            } catch {
                case ex: Exception =>
                    let raw = ex.getMessage();
                    let cls = ex.getClass().getSimpleName();
                    let msg = if (Objects.isNull(raw)) cls else "${cls}: ${raw}";
                    JulLogger.getLogger("weft.scheduler").warning("Scheduler tick error: ${msg}");
                    Nil
                case ex: Throwable =>
                    let raw = ex.getMessage();
                    let cls = ex.getClass().getName();
                    let msg = if (Objects.isNull(raw)) cls else "${cls}: ${raw}";
                    JulLogger.getLogger("weft.scheduler").severe("Scheduler fatal error: ${msg}");
                    throw ex
            };
            if (running.get()) {
                try {
                    let _ = stopSignal.await(pollMs, TimeUnit.MILLISECONDS);
                    ()
                } catch {
                    case _: InterruptedException => ()
                }
            } else ();
            schedulerLoop(running, stopSignal, pollMs, runTick)
        } else {
            ()
        }
    }

    def widenTask(t: ScheduledTask[ef1]): ScheduledTask[ef1 + ef2] =
        ScheduledTask.make(
            ScheduledTask.name(t),
            ScheduledTask.schedule(t),
            () -> checked_ecast((ScheduledTask.action(t))())
        )

}
