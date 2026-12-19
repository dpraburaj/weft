pub mod Weft.Internal.SyncCell {
    use Weft.Internal.SyncCell

    import java.lang.Throwable
    import java.util.concurrent.locks.ReentrantLock

    ///
    /// Thread-safe, lock-guarded mutable state cell for concurrent virtual-thread in-memory stores.
    ///
    /// Isolates `ReentrantLock` + `Global` `Ref` access into one module so store implementations
    /// (`Cache`, `SessionStore`, `RateLimiter`, `ScheduleStore`, `JobStore`, `Storage`) can share
    /// a single pure state machine across both `runPure` (`region rc`) and `runInMemory` (`SyncCell`).
    ///
    pub enum SyncCell[s] {
        case SyncCell(ReentrantLock, Ref[s, Global])
    }

    pub def make(initial: s): SyncCell[s] \ IO =
        SyncCell.SyncCell(
            new ReentrantLock(),
            unsafe Write[Global] as IO { Ref.fresh(Global, initial) }
        )

    pub def withLock(lock: ReentrantLock, action: Unit -> a \ IO): a \ IO = {
        lock.lock();
        try {
            let r = action();
            lock.unlock();
            r
        } catch {
            case ex: Throwable =>
                lock.unlock();
                throw ex
        }
    }

    pub def read(cell: SyncCell[s], f: s -> a): a \ IO = {
        let SyncCell.SyncCell(lock, stateRef) = cell;
        withLock(lock, () -> f(unsafe Read[Global] as IO { Ref.get(stateRef) }))
    }

    pub def modify(cell: SyncCell[s], f: s -> (a, s)): a \ IO = {
        let SyncCell.SyncCell(lock, stateRef) = cell;
        withLock(lock, () -> {
            let cur = unsafe Read[Global] as IO { Ref.get(stateRef) };
            let (res, next) = f(cur);
            unsafe Write[Global] as IO { Ref.put(next, stateRef) };
            res
        })
    }

}
