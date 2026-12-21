pub mod Weft.WorkerHandle {
    use Weft.Server
    use Weft.WorkerHandle

    import java.lang.Exception
    import java.lang.InterruptedException
    import java.lang.OutOfMemoryError
    import java.lang.Runnable
    import java.lang.System
    import java.lang.Thread
    import java.lang.Throwable
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.TimeUnit
    import java.util.concurrent.atomic.AtomicBoolean
    import java.util.logging.{Logger => JulLogger}

    ///
    /// Handle to a running background virtual-thread worker pool or scheduler.
    ///
    pub enum WorkerHandle {
        case WorkerHandle(AtomicBoolean, CountDownLatch, List[Thread])
    }

    ///
    /// Spawns `count` (at least 1) background Java 21 virtual threads running `step` in a loop
    /// until `stop` / `stopGracefully` / `stopNow` is called.
    ///
    /// - When `step()` returns `true` (work was performed), the loop immediately continues
    ///   without waiting so queued work drains promptly.
    /// - When `step()` returns `false` (idle), the loop waits up to `pollIntervalMs` on the
    ///   interrupt-free `stopSignal` latch so shutdown wakes idle threads immediately.
    /// - Unhandled `Exception`s are logged via JUL under `loggerName` and trigger capped
    ///   exponential backoff starting from `errorBackoffMs` (if `> 0`); non-`Exception`
    ///   `Throwable`s are logged as severe and rethrown.
    ///
    pub def spawnLoop(
        threadName: String,
        count: Int32,
        pollIntervalMs: Int64,
        errorBackoffMs: Int64,
        loggerName: String,
        step: Unit -> Bool \ IO
    ): WorkerHandle \ IO = {
        let running = new AtomicBoolean(true);
        let stopSignal = new CountDownLatch(1);
        let safeCount = Int32.max(1, count);
        let safePoll = Int64.max(1i64, pollIntervalMs);
        let safeErrBackoff = Int64.max(0i64, errorBackoffMs);
        let threads = List.range(0, safeCount) |> List.map(idx -> {
            let name = if (safeCount == 1) threadName else "${threadName}-${idx}";
            let task = new Runnable {
                def $run(_this: Runnable): Unit \ IO =
                    runLoop(running, stopSignal, safePoll, safeErrBackoff, loggerName, threadName, 0, step)
            };
            Thread.ofVirtual().name(name).start(task)
        });
        WorkerHandle.WorkerHandle(running, stopSignal, threads)
    }

    def runLoop(
        running: AtomicBoolean,
        stopSignal: CountDownLatch,
        pollMs: Int64,
        errorBackoffMs: Int64,
        loggerName: String,
        label: String,
        consecutiveErrors: Int32,
        step: Unit -> Bool \ IO
    ): Unit \ IO = {
        if (running.get()) {
            let outcome = try {
                Ok(step())
            } catch {
                case oom: OutOfMemoryError =>
                    let msg = Server.formatThrowable(checked_cast(oom));
                    JulLogger.getLogger(loggerName).severe("${label} fatal OOM: ${msg}");
                    throw oom
                case ex: Exception =>
                    let msg = Server.formatThrowable(checked_cast(ex));
                    JulLogger.getLogger(loggerName).warning("${label} loop error: ${msg}");
                    Err(())
                case ex: Throwable =>
                    let msg = Server.formatThrowable(ex);
                    JulLogger.getLogger(loggerName).severe("${label} loop throwable (continuing with backoff): ${msg}");
                    Err(())
            };
            let (didWork, nextErrors) = match outcome {
                case Ok(w)   => (w, 0)
                case Err(()) => (false, Int32.min(10, consecutiveErrors + 1))
            };
            if (not didWork and running.get()) {
                let waitMs = if (nextErrors > 0 and errorBackoffMs > 0i64) {
                    let maxBase = Int64.max(pollMs, errorBackoffMs);
                    let maxErrBackoff = if (maxBase > 3600000i64) maxBase else Int64.max(maxBase * 16i64, 5000i64);
                    backoffMs(errorBackoffMs, maxErrBackoff, nextErrors)
                } else {
                    pollMs
                };
                try {
                    let _ = stopSignal.await(waitMs, TimeUnit.MILLISECONDS);
                    ()
                } catch {
                    case _: InterruptedException => ()
                }
            } else ();
            runLoop(running, stopSignal, pollMs, errorBackoffMs, loggerName, label, nextErrors, step)
        } else {
            ()
        }
    }

    def backoffMs(baseMs: Int64, maxMs: Int64, attempt: Int32): Int64 = {
        let steps = Int32.min(10, Int32.max(0, attempt - 1));
        def loop(n, acc) =
            if (n <= 0 or acc >= maxMs) Int64.min(acc, maxMs)
            else if (acc > maxMs / 2i64) maxMs
            else loop(n - 1, acc * 2i64);
        loop(steps, Int64.min(baseMs, maxMs))
    }

    ///
    /// Gracefully stops all background virtual-thread workers: signals idle workers to
    /// wake up immediately via the stop latch, waits up to 5 seconds for any in-flight
    /// jobs/tasks to complete without interrupting them, and only interrupts stragglers
    /// if the grace window expires.
    ///
    pub def stop(h: WorkerHandle): Unit \ IO = {
        let _ = stopGracefully(5000i64, h);
        ()
    }

    ///
    /// Gracefully stops all background workers, allowing up to `graceMs` milliseconds
    /// for in-flight jobs/tasks to finish cleanly before interrupting remaining threads.
    ///
    /// Returns `true` if every worker exited cleanly within `graceMs`, or `false` if one
    /// or more workers had to be interrupted after the grace timeout.
    ///
    pub def stopGracefully(graceMs: Int64, h: WorkerHandle): Bool \ IO = {
        let WorkerHandle.WorkerHandle(running, stopSignal, threads) = h;
        running.set(false);
        stopSignal.countDown();
        let safeGrace = Int64.max(0i64, graceMs);
        let deadline = System.currentTimeMillis() + safeGrace;
        List.forEach(t -> {
            if (t.isAlive()) {
                let remaining = deadline - System.currentTimeMillis();
                if (remaining > 0i64) {
                    try {
                        t.join(remaining)
                    } catch {
                        case _: InterruptedException => ()
                    }
                } else ()
            } else ()
        }, threads);
        let stragglers = List.filter(t -> t.isAlive(), threads);
        if (List.isEmpty(stragglers)) {
            true
        } else {
            List.forEach(t -> t.interrupt(), stragglers);
            List.forEach(t ->
                try {
                    t.join(1000i64)
                } catch {
                    case _: InterruptedException => ()
                },
                stragglers
            );
            false
        }
    }

    ///
    /// Immediately signals stop and interrupts all worker threads without waiting for
    /// a graceful drain window.
    ///
    pub def stopNow(h: WorkerHandle): Unit \ IO = {
        let _ = stopGracefully(0i64, h);
        ()
    }

    ///
    /// Returns `true` if the worker pool has not been stopped and at least one worker thread is still alive.
    ///
    pub def isRunning(h: WorkerHandle): Bool \ IO =
        let WorkerHandle.WorkerHandle(running, _, _) = h;
        running.get() and activeThreadCount(h) > 0

    ///
    /// Returns the number of worker threads that are still alive.
    ///
    pub def activeThreadCount(h: WorkerHandle): Int32 \ IO =
        let WorkerHandle.WorkerHandle(_, _, threads) = h;
        List.count(t -> t.isAlive(), threads)

}
