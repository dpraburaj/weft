pub mod Weft.ScheduleStore {
    use Weft.Db
    use Weft.DbError
    use Weft.Internal.SyncCell
    use Weft.Migration
    use Weft.Row
    use Weft.ScheduleStore
    use Weft.ScheduleStore.Memory
    use Weft.SqlValue

    ///
    /// Algebraic effect persisting last-run timestamps for `Weft.Scheduler` tasks.
    ///
    /// Handles tracking across:
    /// - `ScheduleStore.runPure` (100% pure region-scoped handler for deterministic tests)
    /// - `ScheduleStore.runInMemory` (thread-safe concurrent store)
    /// - `ScheduleStore.runWithDb` (SQLite/DB persistence so restarts remember last run times)
    ///
    pub eff ScheduleStore {
        def getLastRun(taskName: String): Option[Int64]
        def recordRun(taskName: String, ranAtMs: Int64): Unit
        def clearTask(taskName: String): Unit
    }

    ///
    /// Thread-safe concurrent in-memory store tracking last execution timestamps
    /// for scheduled recurring tasks.
    ///
    pub enum Memory {
        case Memory(SyncCell[Map[String, Int64]])
    }

    // --- Shared In-Memory State Machine ---

    def runWithState(
        read: (Map[String, Int64] -> Option[Int64]) -> Option[Int64] \ efRead,
        modify: (Map[String, Int64] -> (Unit, Map[String, Int64])) -> Unit \ efMod,
        f: Unit -> a \ ef
    ): a \ (ef - ScheduleStore) + efRead + efMod =
        run {
            f()
        } with handler ScheduleStore {
            def getLastRun(name, k)       = k(read(m -> Map.get(name, m)))
            def recordRun(name, ranAt, k) = k(modify(m -> ((), Map.insert(name, ranAt, m))))
            def clearTask(name, k)        = k(modify(m -> ((), Map.remove(name, m))))
        }

    // --- 1. Pure Region-Scoped Backend ---

    pub def runPure(f: Unit -> a \ ef): a \ (ef - ScheduleStore) =
        region rc {
            let store = Ref.fresh(rc, Map.empty());
            runWithState(
                g -> g(Ref.get(store)),
                g -> {
                    let (r, next) = g(Ref.get(store));
                    Ref.put(next, store);
                    r
                },
                f
            )
        }

    // --- 2. Thread-Safe In-Memory Backend ---

    pub def makeInMemory(): Memory \ IO =
        Memory.Memory(SyncCell.make(Map.empty()))

    pub def runInMemory(store: Memory, f: Unit -> a \ ef): a \ (ef - ScheduleStore) + IO = {
        let Memory.Memory(cell) = store;
        runWithState(g -> SyncCell.read(cell, g), g -> SyncCell.modify(cell, g), f)
    }

    // --- 3. Driver-Agnostic SQL Backend ---

    ///
    /// Schema migration creating `_weft_schedules` (version `1005`).
    ///
    pub def migrations(): List[Migration] =
        Migration.make(
            1005,
            "create_weft_schedules_table",
            "CREATE TABLE IF NOT EXISTS _weft_schedules (" +
            "task_name TEXT PRIMARY KEY, " +
            "last_run_at_ms BIGINT NOT NULL)"
        ) :: Nil

    ///
    /// Applies the `_weft_schedules` schema migration idempotently.
    ///
    pub def initSchema(): Unit \ {Db, DbError} = {
        let _ = Migration.runAll(migrations());
        ()
    }

    ///
    /// Handles `ScheduleStore` using the driver-agnostic `Db` effect.
    ///
    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - ScheduleStore) + {Db, DbError} =
        run {
            f()
        } with handler ScheduleStore {
            def getLastRun(name, k) = {
                let res = Db.queryOneMap(
                    "SELECT last_run_at_ms FROM _weft_schedules WHERE task_name = ?",
                    SqlValue.text(name) :: Nil,
                    Row.requireInt64("last_run_at_ms")
                );
                k(res)
            }
            def recordRun(name, ranAtMs, k) = {
                let _ = Db.execute(
                    "INSERT INTO _weft_schedules (task_name, last_run_at_ms) VALUES (?, ?) " +
                    "ON CONFLICT(task_name) DO UPDATE SET last_run_at_ms = excluded.last_run_at_ms",
                    SqlValue.text(name) :: SqlValue.int64(ranAtMs) :: Nil
                );
                k()
            }
            def clearTask(name, k) = {
                let _ = Db.execute(
                    "DELETE FROM _weft_schedules WHERE task_name = ?",
                    SqlValue.text(name) :: Nil
                );
                k()
            }
        }

}
