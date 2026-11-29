pub mod Weft.WorkerHandle {
    use Weft.WorkerHandle

    import java.lang.InterruptedException
    import java.lang.System
    import java.lang.Thread
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.atomic.AtomicBoolean

    ///
    /// Handle to a running background virtual-thread worker pool or scheduler.
    ///
    pub enum WorkerHandle {
        case WorkerHandle(AtomicBoolean, CountDownLatch, List[Thread])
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
    /// Returns `true` if the worker pool has not been stopped.
    ///
    pub def isRunning(h: WorkerHandle): Bool \ IO =
        let WorkerHandle.WorkerHandle(running, _, _) = h;
        running.get()

    ///
    /// Returns the number of worker threads that are still alive.
    ///
    pub def activeThreadCount(h: WorkerHandle): Int32 \ IO =
        let WorkerHandle.WorkerHandle(_, _, threads) = h;
        List.count(t -> t.isAlive(), threads)

}
