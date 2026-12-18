pub mod Weft.Layer {
    use Weft.App
    use Weft.Handler
    use Weft.Layer
    use Weft.Request
    use Weft.Response

    ///
    /// Composable effect-discharging layer transforming `App[efIn] -> App[efOut]`.
    ///
    /// Discharging algebraic effects step-by-step across the `App` (`Request -> Response`)
    /// boundary via `Layer.provide` or `Layer.from(...) |> Layer.andThen(...)` unifies only
    /// one effect variable per step—eliminating Flix's boolean-unification complexity ceiling
    /// (`E7352`) on large 10–20 effect applications without manual intermediate type annotations.
    ///
    pub enum Layer[efIn: Eff, efOut: Eff] {
        case Layer(App[efIn] -> App[efOut])
    }

    // --- Direct Pipeline Combinators ---

    ///
    /// Discharges or translates effect(s) on `app` using any standard handler runner
    /// (`(Unit -> Response \ ef1) -> Response \ ef2`), such as `Sqlite.runWith(db)`,
    /// `SessionStore.runWithDb`, `Cache.runWithDb`, `Clock.runWithIO`, or custom domain stores.
    ///
    /// Example:
    /// ```flix
    /// let ioApp: App[IO] = app
    ///     |> Layer.provide(CatalogStore.runWithDb)
    ///     |> Layer.provide(CartStore.runWithDb)
    ///     |> Layer.provide(Sqlite.runWith(db))
    ///     |> Layer.provide(DbError.runToHttpErrorSafe)
    ///     |> Layer.provide(HttpError.runAsHtml)
    ///     |> Layer.provide(Clock.runWithIO)
    ///     |> Layer.provide(Logger.runWithIO);
    /// ```
    ///
    pub def provide(
        runner: (Unit -> Response \ ef1) -> Response \ ef2,
        app: App[ef1]
    ): App[ef2] =
        req -> runner(() -> app(req))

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
    /// multi-variable boolean unification limits.
    ///
    pub def provideThunk(
        runner: (Unit -> a \ ef1) -> a \ ef2,
        thunk: Unit -> a \ ef1
    ): Unit -> a \ ef2 =
        () -> runner(thunk)

    ///
    /// Executes a wired thunk `Unit -> a \ ef` at the end of a `Layer.provideThunk` pipeline.
    ///
    pub def execThunk(thunk: Unit -> a \ ef): a \ ef =
        thunk()

    ///
    /// Prevents Flix from inlining an `App[ef]` across deep `Layer.provide` chains,
    /// avoiding the JVM 64KB bytecode method-size limit (`MethodTooLargeException`) on
    /// large multi-effect applications while preserving zero-overhead dispatch.
    ///
    pub def seal(app: App[ef]): App[ef] = {
        def call(req: Request): Response \ ef =
            if (String.length(Request.path(req)) < 0) call(req) else app(req);
        req -> call(req)
    }

    ///
    /// Prevents Flix from inlining a zero-argument thunk across deep `Layer.provideThunk` chains.
    ///
    pub def sealThunk(thunk: Unit -> a \ ef): Unit -> a \ ef = {
        def call(depth: Int32): a \ ef =
            if (depth < 0) call(depth + 1) else thunk();
        () -> call(0)
    }

    // --- Reusable Composable `Layer[efIn, efOut]` Bundles ---

    ///
    /// Identity layer (`App[ef] -> App[ef]`).
    ///
    pub def identity(): Layer[ef, ef] =
        Layer.Layer(app -> app)

    ///
    /// Lifts an effect handler runner `(Unit -> Response \ ef1) -> Response \ ef2` into a `Layer`.
    ///
    pub def make(
        runner: (Unit -> Response \ ef1) -> Response \ ef2
    ): Layer[ef1, ef2] =
        Layer.Layer(app -> provide(runner, app))

    ///
    /// Lifts an `App[ef1] -> App[ef2]` middleware directly into a `Layer`.
    ///
    pub def fromApp(mw: App[ef1] -> App[ef2]): Layer[ef1, ef2] =
        Layer.Layer(mw)

    ///
    /// Appends another effect handler runner onto an existing `Layer[ef1, ef2]`, producing
    /// `Layer[ef1, ef3]`.
    ///
    pub def andThen(
        next: (Unit -> Response \ ef2) -> Response \ ef3,
        layer: Layer[ef1, ef2]
    ): Layer[ef1, ef3] = {
        let Layer.Layer(f) = layer;
        Layer.Layer(app -> provide(next, f(app)))
    }

    ///
    /// Appends an `App[ef2] -> App[ef3]` middleware onto an existing `Layer[ef1, ef2]`.
    ///
    pub def andThenApp(
        mw: App[ef2] -> App[ef3],
        layer: Layer[ef1, ef2]
    ): Layer[ef1, ef3] = {
        let Layer.Layer(f) = layer;
        Layer.Layer(app -> mw(f(app)))
    }

    ///
    /// Composes two `Layer` bundles (`inner` followed by `outer`).
    ///
    pub def compose(
        outer: Layer[ef2, ef3],
        inner: Layer[ef1, ef2]
    ): Layer[ef1, ef3] = {
        let Layer.Layer(f1) = inner;
        let Layer.Layer(f2) = outer;
        Layer.Layer(app -> f2(f1(app)))
    }

    ///
    /// Applies a composed `Layer[ef1, ef2]` to `app`.
    ///
    pub def apply(layer: Layer[ef1, ef2], app: App[ef1]): App[ef2] = {
        let Layer.Layer(f) = layer;
        f(app)
    }

}
