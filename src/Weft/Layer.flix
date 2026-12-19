pub mod Weft.Layer {
    use Weft.App
    use Weft.Handler
    use Weft.Request
    use Weft.Response

    ///
    /// Discharges or translates effect(s) on `app` using any standard handler runner
    /// (`(Unit -> Response \ ef1) -> Response \ ef2`), such as `Sqlite.runWith(db)`,
    /// `SessionStore.runWithDb`, `Cache.runWithDb`, `Clock.runWithIO`, or custom domain stores.
    ///
    /// Automatically inserts a zero-overhead inlining barrier so deep 20+ effect pipelines
    /// never hit the JVM 64KB bytecode method limit (`MethodTooLargeException`) or Flix's
    /// boolean-unification complexity ceiling (`E7352`).
    ///
    pub def provide(
        runner: (Unit -> Response \ ef1) -> Response \ ef2,
        app: App[ef1]
    ): App[ef2] = {
        def step(d: Int32, req: Request): Response \ ef2 =
            if (d < 0) step(d + 1, req) else runner(() -> app(req));
        req -> step(0, req)
    }

    ///
    /// Adapts a standard effect runner `(Unit -> Response \ ef1) -> Response \ ef2`
    /// into a route-level middleware `Handler[ef1] -> Handler[ef2]` usable with `Router.withMiddleware`.
    ///
    pub def provideHandler(
        runner: (Unit -> Response \ ef1) -> Response \ ef2
    ): Handler[ef1] -> Handler[ef2] =
        h -> () -> runner(h)

    ///
    /// Discharges an effect on an arbitrary zero-argument thunk (such as a `JobWorker`,
    /// `Scheduler.tick`, or multi-effect test harness) one step at a time without hitting
    /// multi-variable boolean unification limits or the JVM 64KB method limit.
    ///
    pub def provideThunk(
        runner: (Unit -> a \ ef1) -> a \ ef2,
        thunk: Unit -> a \ ef1
    ): Unit -> a \ ef2 = {
        def step(d: Int32): a \ ef2 =
            if (d < 0) step(d + 1) else runner(thunk);
        () -> step(0)
    }

    ///
    /// Executes a wired thunk `Unit -> a \ ef` at the end of a `Layer.provideThunk` pipeline.
    ///
    pub def execThunk(thunk: Unit -> a \ ef): a \ ef =
        thunk()

    ///
    /// Prevents Flix from inlining an `App[ef]` across manual closure composition.
    /// (`Layer.provide` already seals automatically.)
    ///
    pub def seal(app: App[ef]): App[ef] = {
        def call(d: Int32, req: Request): Response \ ef =
            if (d < 0) call(d + 1, req) else app(req);
        req -> call(0, req)
    }

    ///
    /// Prevents Flix from inlining a zero-argument thunk across manual closure composition.
    /// (`Layer.provideThunk` already seals automatically.)
    ///
    pub def sealThunk(thunk: Unit -> a \ ef): Unit -> a \ ef = {
        def call(depth: Int32): a \ ef =
            if (depth < 0) call(depth + 1) else thunk();
        () -> call(0)
    }

}
