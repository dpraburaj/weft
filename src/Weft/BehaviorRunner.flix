pub mod Weft.BehaviorRunner {
    use Weft.App
    use Weft.Behavior
    use Weft.Behavior.BehaviorRecord
    use Weft.BehaviorRunner.{Backend, DualRunner, RunContext}
    use Weft.Request
    use Weft.Response

    import java.lang.{Object => JObject}
    import java.lang.Runnable
    import java.lang.System
    import java.lang.Thread
    import java.lang.Throwable
    import java.util.ArrayList
    import java.util.concurrent.ArrayBlockingQueue

    def captureAssert(f: Unit -> Unit \ {IO, Assert}): Result[RichString, Unit] \ IO =
        run {
            f();
            Ok(())
        } with handler Assert {
            def assert(cond, msg, k) =
                if (cond) k()
                else Err(msg)
        }

    ///
    /// Execution backend for dual-mode End-to-End tests:
    /// - `Pure`: 100% pure, zero-IO, in-memory effect handlers
    /// - `Real`: Real database / IO infrastructure handlers
    ///
    pub enum Backend with Eq, ToString {
        case Pure
        case Real
    }

    ///
    /// Metadata passed to every dual-mode E2E scenario.
    ///
    pub type alias RunContext = {
        backend = Backend,
        nowMs   = Int64
    }

    ///
    /// Reusable dual-mode E2E runner that executes a single polymorphic `(RunContext, App[IO])`
    /// scenario against `Pure`, `Real`, or both backends (`E2E_MODE=pure|real|both`) and publishes
    /// live `BehaviorRecord` JSON files for `Weft.BehaviorUi` (`/_behaviors`).
    ///
    pub enum DualRunner {
        case DualRunner({
            dir       = String,
            pureNowMs = Int64,
            runPure   = ((RunContext, App[IO]) -> Unit \ {IO, Assert}) -> Unit \ {IO, Assert},
            runReal   = ((RunContext, App[IO]) -> Unit \ {IO, Assert}) -> Unit \ {IO, Assert}
        })
    }

    ///
    /// Creates a `DualRunner` backed by `runPure` and `runReal` harness functions.
    /// Behavior JSONs default to `Behavior.defaultDir()` (`"build/behaviors"`).
    ///
    pub def make(
        runPure: ((RunContext, App[IO]) -> Unit \ {IO, Assert}) -> Unit \ {IO, Assert},
        runReal: ((RunContext, App[IO]) -> Unit \ {IO, Assert}) -> Unit \ {IO, Assert}
    ): DualRunner =
        DualRunner.DualRunner({
            dir       = Behavior.defaultDir(),
            pureNowMs = 1735689600000i64,
            runPure   = runPure,
            runReal   = runReal
        })

    ///
    /// Overrides the output directory where `BehaviorRecord` JSON files are written.
    ///
    pub def withDir(dir: String, runner: DualRunner): DualRunner = {
        let DualRunner.DualRunner(r) = runner;
        DualRunner.DualRunner({ dir = dir | r })
    }

    ///
    /// Overrides the deterministic timestamp reported in `RunContext#nowMs` for pure runs.
    ///
    pub def withPureNowMs(nowMs: Int64, runner: DualRunner): DualRunner = {
        let DualRunner.DualRunner(r) = runner;
        DualRunner.DualRunner({ pureNowMs = nowMs | r })
    }

    ///
    /// Bridges ANY pure handler stack `runPureEnv: (App[ef] -> Unit \ ef + IO) -> a \ IO`
    /// into a standard `App[IO]` via a lightweight JVM virtual thread + synchronous handoff queue.
    ///
    /// This allows a single E2E test written against `App[IO]` to run unchanged against both a
    /// 100% pure in-memory effect stack AND a real SQLite/Postgres `App[IO]` stack!
    ///
    pub def bridgePureApp(
        runPureEnv: (App[ef] -> Unit \ ef + IO) -> a \ IO,
        pureNowMs: Int64,
        scenario: (RunContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} = {
        let reqQ = new ArrayBlockingQueue(1);
        let resQ = new ArrayBlockingQueue(1);
        let task = new Runnable {
            def $run(_this: Runnable): Unit \ IO = {
                try {
                    let serve: App[ef] -> Unit \ ef + IO = pureApp -> {
                        def loop(): Unit \ ef + IO = {
                            let raw = reqQ.take();
                            let reqOpt: Option[Request] = unchecked_cast(raw as Option[Request]);
                            match reqOpt {
                                case None => ()
                                case Some(req) =>
                                    let out: Result[Throwable, Response] = try {
                                        Ok(pureApp(req))
                                    } catch {
                                        case ex: Throwable => Err(ex)
                                    };
                                    resQ.put(unchecked_cast(out as JObject));
                                    loop()
                            }
                        };
                        loop()
                    };
                    let _ = runPureEnv(serve);
                    ()
                } catch {
                    case ex: Throwable =>
                        let errOut: Result[Throwable, Response] = Err(ex);
                        let _ = resQ.offer(unchecked_cast(errOut as JObject));
                        ()
                }
            }
        };
        let worker = Thread.ofVirtual().name("weft-e2e-pure").start(task);
        let app: App[IO] = req -> {
            reqQ.put(unchecked_cast(Some(req) as JObject));
            let res: Result[Throwable, Response] = unchecked_cast(resQ.take() as Result[Throwable, Response]);
            match res {
                case Ok(resp) => resp
                case Err(ex)  => throw ex
            }
        };
        let ctx: RunContext = { backend = Backend.Pure, nowMs = pureNowMs };
        let res = try {
            Ok(captureAssert(() -> scenario(ctx, app)))
        } catch {
            case ex: Throwable => Err(ex)
        };
        let stop: Option[Request] = None;
        let _ = reqQ.offer(unchecked_cast(stop as JObject));
        worker.join(1000i64);
        if (worker.isAlive()) worker.interrupt() else ();
        match res {
            case Err(ex)            => throw ex
            case Ok(Ok(()))         => ()
            case Ok(Err(msg))       => Assert.assert(false, msg)
        }
    }

    ///
    /// Executes `scenario` against `E2E_MODE` (`pure` | `real` | `both`) without writing a behavior file.
    ///
    pub def execute(
        scenario: (RunContext, App[IO]) -> Unit \ {IO, Assert},
        runner: DualRunner
    ): Unit \ {IO, Assert} =
        if (System.nanoTime() == 0i64) execute(scenario, runner)
        else {
            let DualRunner.DualRunner(r) = runner;
            if (Behavior.shouldRunPure()) r#runPure(scenario) else ();
            if (Behavior.shouldRunReal()) r#runReal(scenario) else ()
        }

    ///
    /// Primary dual-mode E2E behavior entrypoint:
    /// - Runs `scenario` against the backend(s) enabled by `E2E_MODE` (`pure` | `real` | `both`)
    /// - Records live HTTP traces, `Behavior.action(...)` narrative steps, and `TestAssert` assertions
    /// - Writes the `BehaviorRecord` (including red failure records if an assertion fails!) to `runner#dir`
    ///
    pub def record(
        area: String,
        persona: String,
        title: String,
        scenario: (RunContext, App[IO]) -> Unit \ {IO, Assert},
        runner: DualRunner
    ): Unit \ {IO, Assert} =
        if (System.nanoTime() == 0i64) record(area, persona, title, scenario, runner)
        else {
            let DualRunner.DualRunner(r) = runner;
            let runP = Behavior.shouldRunPure();
            let runR = Behavior.shouldRunReal();
            let pureSteps: ArrayList[JObject] = new ArrayList();
            let realSteps: ArrayList[JObject] = new ArrayList();

            let (pureOk, pureMs, pureErrOpt) = if (runP) {
                let t0 = System.currentTimeMillis();
                let outcome = captureAssert(() ->
                    r#runPure((ctx, app) ->
                        Behavior.withRecording(pureSteps, app, recordedApp -> scenario(ctx, recordedApp))
                    )
                );
                let dt = Int64.max(0i64, System.currentTimeMillis() - t0);
                match outcome {
                    case Ok(())   => (true, dt, None)
                    case Err(msg) => (false, dt, Some(msg))
                }
            } else (false, 0i64, None);

            let didRunReal = runR and Option.isEmpty(pureErrOpt);
            let (realOk, realMs, realErrOpt) = if (didRunReal) {
                let t0 = System.currentTimeMillis();
                let outcome = captureAssert(() ->
                    r#runReal((ctx, app) ->
                        Behavior.withRecording(realSteps, app, recordedApp -> scenario(ctx, recordedApp))
                    )
                );
                let dt = Int64.max(0i64, System.currentTimeMillis() - t0);
                match outcome {
                    case Ok(())   => (true, dt, None)
                    case Err(msg) => (false, dt, Some(msg))
                }
            } else (false, 0i64, None);

            let chosenSteps = if (didRunReal) realSteps else pureSteps;
            let rec: BehaviorRecord = {
                id          = Behavior.slugify("${area}-${title}"),
                area        = area,
                persona     = persona,
                title       = title,
                pureRan     = runP,
                purePassed  = pureOk,
                pureMs      = pureMs,
                realRan     = didRunReal,
                realPassed  = realOk,
                realMs      = realMs,
                steps       = Behavior.collectSteps(chosenSteps),
                updatedAtMs = System.currentTimeMillis()
            };
            Behavior.writeBehavior(r#dir, rec);
            match pureErrOpt {
                case Some(msg) => Assert.assert(false, msg)
                case None =>
                    match realErrOpt {
                        case Some(msg) => Assert.assert(false, msg)
                        case None      => ()
                    }
            }
        }
}
