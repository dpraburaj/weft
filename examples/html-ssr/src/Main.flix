mod HtmlSsrApp {
    use Time.Clock
    use weft::Weft.App
    use weft::Weft.Endpoint
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.HtmlDoc
    use weft::Weft.HttpError
    use weft::Weft.Middleware
    use weft::Weft.OpenApi
    use weft::Weft.Req
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Spec
    use weft::Weft.Spec.SpecReport
    use weft::Weft.SpecTrace
    use weft::Weft.SpecUi
    use weft::Weft.Status
    use weft::Weft.TestEffects
    use weft::Weft.Url
    use weft::Weft.View
    use weft::Weft.View.{
        action, button, cls, clsIf, div, each, form, frag, h1Text, header,
        id, inlineStyle, input, li, link, main_, method, name, nav, p,
        pText, placeholder, required, section, span, text, type_,
        ul, whenSome
    }

    pub type alias Task = {
        id = Int32,
        title = String,
        done = Bool
    }

    pub eff TaskStore {
        def listTasks(): List[Task]
        def addTask(title: String): Task
        def toggleTask(id: Int32): Bool
    }

    ///
    /// Shared page layout component — pure `Weft.View` composition with zero effects.
    ///
    def layout(pageTitle: String, bodyContent: View): HtmlDoc =
        View.pageWithHead(
            pageTitle,
            inlineStyle(
                "body{font-family:system-ui,sans-serif;max-width:680px;margin:2rem auto;padding:0 1rem;color:#1f2937}" +
                ".card{border:1px solid #e5e7eb;border-radius:10px;padding:1.25rem;margin-top:1rem}" +
                ".done{text-decoration:line-through;color:#6b7280}" +
                ".row{display:flex;align-items:center;justify-content:space-between;padding:.5rem 0;border-bottom:1px solid #f3f4f6}" +
                "form.add{display:flex;gap:.5rem;margin-top:1rem} input{flex:1;padding:.5rem}" +
                ".alert{background:#ecfdf5;border:1px solid #10b981;padding:.5rem .75rem;border-radius:6px;margin-top:1rem}"
            ),
            frag(Vector#{
                header(Vector#{
                    h1Text("Weft HTML Builder"),
                    nav(Vector#{ link("/", "Tasks"), text(" · "), link("/_specs", "Living Specs") })
                }),
                main_(Vector#{ bodyContent })
            })
        )

    def taskRow(task: Task): View =
        li(Vector#{
            cls("row"),
            id("task-${task#id}"),
            span(Vector#{
                clsIf(task#done, "done"),
                text(task#title)
            }),
            form(Vector#{
                action("/tasks/${task#id}/toggle"),
                method("post"),
                button(Vector#{
                    type_("submit"),
                    text(if (task#done) "Undo" else "Done")
                })
            })
        })

    ///
    /// GET /?flash=... — server-rendered HTML task list.
    ///
    def homePage(): HtmlDoc \ {Req, TaskStore} = {
        let tasks = TaskStore.listTasks();
        let flash = Req.queryParam("flash");
        let remaining = List.count(t -> not t#done, tasks);

        layout("Tasks · Weft", frag(Vector#{
            whenSome(flash, msg ->
                div(Vector#{ cls("alert"), text(msg) })
            ),
            section(Vector#{
                cls("card"),
                pText("${remaining} remaining of ${List.length(tasks)} tasks"),
                if (List.isEmpty(tasks))
                    p(Vector#{ text("No tasks yet — add one below!") })
                else
                    ul(Vector#{ each(tasks, taskRow) }),

                form(Vector#{
                    cls("add"),
                    action("/tasks"),
                    method("post"),
                    input(Vector#{
                        type_("text"),
                        name("title"),
                        placeholder("Add a new task..."),
                        required()
                    }),
                    button(Vector#{
                        type_("submit"),
                        text("Add")
                    })
                })
            })
        }))
    }

    ///
    /// POST /tasks — accepts standard `application/x-www-form-urlencoded` form submission.
    ///
    def createTask(): Response \ {Req, HttpError, TaskStore} = {
        let formFields = Url.parseQuery(Req.body());
        let rawTitle = Map.get("title", formFields)
            |> HttpError.orBadRequest("Missing 'title' form field");
        let title = String.trim(rawTitle);
        HttpError.ensure(not String.isEmpty(title), Status.badRequest(), "Task title cannot be empty");
        let _ = TaskStore.addTask(title);
        Response.redirect("/?flash=Added")
    }

    ///
    /// POST /tasks/:id/toggle
    ///
    def toggleTaskHandler(): Response \ {Req, HttpError, TaskStore} = {
        let taskId = Req.requireIntParam("id");
        let found = TaskStore.toggleTask(taskId);
        HttpError.ensure(found, Status.notFound(), "Task #${taskId} not found");
        Response.redirect("/")
    }

    pub def watchTaskStore(f: Unit -> a \ ef): a \ (ef - TaskStore) + {TaskStore, SpecTrace} =
        run {
            f()
        } with handler TaskStore {
            def listTasks(k) = k(TaskStore.listTasks())
            def addTask(title, k) = {
                SpecTrace.record("TaskStore", "addTask", "title=${title}");
                k(TaskStore.addTask(title))
            }
            def toggleTask(id, k) = {
                SpecTrace.record("TaskStore", "toggleTask", "id=${id}");
                k(TaskStore.toggleTask(id))
            }
        }

    pub def endpointSpecs(): List[EndpointMeta] = {
        let homeEp = Endpoint.get("/")
            |> Endpoint.summary("Render server-side HTML task list")
            |> Endpoint.tag("SSR Pages")
            |> Endpoint.textResponse(Status.ok())
            |> Endpoint.invariant("All user-supplied task titles are HTML-escaped by Weft.View (XSS-safe)");
        let addEp = Endpoint.post("/tasks")
            |> Endpoint.summary("Create a task from form submission")
            |> Endpoint.tag("SSR Forms")
            |> Endpoint.textResponse(Status.found())
            |> Endpoint.errorResponse(Status.badRequest(), "Missing or blank task title")
            |> Endpoint.invariant("Redirects via Post-Redirect-Get to '/?flash=Added' on success");
        let toggleEp = Endpoint.post("/tasks/:id/toggle")
            |> Endpoint.summary("Toggle completion state of a task")
            |> Endpoint.tag("SSR Forms")
            |> Endpoint.pathParam("id", OpenApi.integerSchema(), "Task ID")
            |> Endpoint.textResponse(Status.found())
            |> Endpoint.errorResponse(Status.notFound(), "Task not found");
        Endpoint.meta(homeEp) :: Endpoint.meta(addEp) :: Endpoint.meta(toggleEp) :: Nil
    }

    pub def buildSpec(): Spec =
        Spec.suite("HTML SSR Tasks App",
            Spec.featureDesc(
                "Server-Rendered Task List",
                "Pure Weft.View HTML rendering, XSS escaping, and Post-Redirect-Get form workflows",
                Spec.rule("Users can view, add (with automatic XSS escaping), and toggle tasks",
                    Spec.scenario("Adding a task with HTML characters escapes it after PRG redirect", () -> {
                        Spec.givenFollowRedirects(true);
                        let _ = Spec.whenGet("/");
                        Spec.thenStatus(200);
                        Spec.thenBodyContains("Write Flix");
                        let formReq = Request.post("/tasks")
                            |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                            |> Request.withBody(Url.encodeQuery(("title", "Ship <Weft>") :: Nil));
                        let _ = Spec.whenRequest("Submit new task form", formReq);
                        Spec.thenStatus(200);
                        Spec.thenBodyContains("Ship &lt;Weft&gt;");
                        Spec.thenBodyContains("<div class=\"alert\">Added</div>");
                        Spec.thenEffect("TaskStore", "addTask")
                    }) ::
                    Spec.scenario("Toggling an existing task marks it completed", () -> {
                        Spec.givenFollowRedirects(true);
                        let _ = Spec.whenRequest("Toggle task #1", Request.post("/tasks/1/toggle"));
                        Spec.thenStatus(200);
                        Spec.thenBodyContains("<span class=\"done\">Write Flix</span>");
                        Spec.thenEffect("TaskStore", "toggleTask")
                    }) ::
                    Spec.scenario("Blank task titles are rejected with 400", () -> {
                        let badForm = Request.post("/tasks")
                            |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                            |> Request.withBody(Url.encodeQuery(("title", "   ") :: Nil));
                        let _ = Spec.whenRequest("Submit blank task form", badForm);
                        Spec.thenStatus(400);
                        Spec.thenNoEffect("TaskStore", "addTask")
                    }) ::
                    Nil
                ) ::
                Nil
            ) :: Nil
        )
            |> Spec.withVersion("1.0.0")
            |> Spec.withDescription("Living specification for pure SSR HTML views, XSS escaping, and PRG forms.")
            |> Spec.withEndpoints(endpointSpecs())

    def coreApp(): App[{TaskStore, Logger, Clock}] =
        Router.empty()
            |> Router.get("/", homePage)
            |> Router.post("/tasks", createTask)
            |> Router.post("/tasks/:id/toggle", toggleTaskHandler)
            |> Router.toApp
            |> Middleware.errorHtml
            |> Middleware.timingHeader
            |> Middleware.requestLogger

    pub def runLiveSpecsPure(): SpecReport = {
        let seed = { id = 1, title = "Write Flix", done = false } :: Nil;
        let base = coreApp();
        let traced = req ->
            run { base(req) }
                with watchTaskStore;
        Spec.executeIsolated(
            execOne ->
                run { execOne() }
                    with runStorePure(seed)
                    with TestEffects.runSilentLogger
                    with TestEffects.runFixedClock(1000i64),
            traced,
            buildSpec()
        )
    }

    pub def buildApp(): App[{TaskStore, Logger, Clock}] = {
        let portal = SpecUi.make("HTML SSR Tasks", "1.0.0")
            |> SpecUi.withDescription("Pure Weft.View SSR pages, PRG forms, XSS safety & live TaskStore traces")
            |> SpecUi.withEndpoints(endpointSpecs())
            |> SpecUi.withLiveRunner(runLiveSpecsPure);

        Router.empty()
            |> Router.get("/", homePage)
            |> Router.post("/tasks", createTask)
            |> Router.post("/tasks/:id/toggle", toggleTaskHandler)
            |> Router.merge(SpecUi.mountAt("/_specs", portal))
            |> Router.toApp
            |> Middleware.errorHtml
            |> Middleware.timingHeader
            |> Middleware.requestLogger
    }

    ///
    /// Pure region-scoped `TaskStore` handler for zero-IO tests.
    ///
    pub def runStorePure(seed: List[Task], f: Unit -> a \ ef): a \ (ef - TaskStore) = region rc {
        let initialNextId = List.foldLeft((acc, t) -> Int32.max(acc, t#id), 0, seed) + 1;
        let tasksRef = Ref.fresh(rc, seed);
        let nextIdRef = Ref.fresh(rc, initialNextId);
        run {
            f()
        } with handler TaskStore {
            def listTasks(k) =
                k(Ref.get(tasksRef))
            def addTask(title, k) = {
                let id = Ref.get(nextIdRef);
                Ref.put(id + 1, nextIdRef);
                let task = { id = id, title = title, done = false };
                Ref.transform(xs -> List.append(xs, task :: Nil), tasksRef);
                k(task)
            }
            def toggleTask(id, k) = {
                let current = Ref.get(tasksRef);
                let found = List.exists(t -> t#id == id, current);
                if (found)
                    Ref.put(List.map(t -> if (t#id == id) { done = not t#done | t } else t, current), tasksRef)
                else ();
                k(found)
            }
        }
    }

}

mod LiveTaskStore {
    use HtmlSsrApp.Task
    use HtmlSsrApp.TaskStore

    import java.lang.Exception
    import java.util.concurrent.locks.ReentrantLock

    pub enum State {
        case State(ReentrantLock, Ref[List[Task], Static], Ref[Int32, Static])
    }

    pub def init(): State \ IO = {
        let seed =
            { id = 1, title = "Explore Weft algebraic effects", done = true } ::
            { id = 2, title = "Build an HTML page with Weft.View", done = false } ::
            Nil;
        State.State(new ReentrantLock(), Ref.fresh(Static, seed), Ref.fresh(Static, 3))
    }

    def withLock(lock: ReentrantLock, action: Unit -> b \ IO): b \ IO = {
        lock.lock();
        try {
            let res = action();
            lock.unlock();
            res
        } catch {
            case ex: Exception =>
                lock.unlock();
                throw ex
        }
    }

    pub def runWithIO(state: State, f: Unit -> a \ ef): a \ (ef - TaskStore) + IO = {
        let State.State(lock, tasksRef, nextIdRef) = state;
        run {
            f()
        } with handler TaskStore {
            def listTasks(k) =
                k(withLock(lock, () -> Ref.get(tasksRef)))
            def addTask(title, k) = {
                let task = withLock(lock, () -> {
                    let id = Ref.get(nextIdRef);
                    Ref.put(id + 1, nextIdRef);
                    let t = { id = id, title = title, done = false };
                    Ref.transform(xs -> List.append(xs, t :: Nil), tasksRef);
                    t
                });
                k(task)
            }
            def toggleTask(id, k) = {
                let found = withLock(lock, () -> {
                    let current = Ref.get(tasksRef);
                    let exists = List.exists(t -> t#id == id, current);
                    if (exists)
                        Ref.put(List.map(t -> if (t#id == id) { done = not t#done | t } else t, current), tasksRef)
                    else ();
                    exists
                });
                k(found)
            }
        }
    }

}

def main(): Unit \ IO = {
    use Time.Clock;
    use weft::Weft.App;
    use weft::Weft.Server;
    use weft::Weft.ServerConfig;

    let storeState = LiveTaskStore.init();
    let app = HtmlSsrApp.buildApp();

    let ioApp: App[IO] = req ->
        run {
            app(req)
        } with LiveTaskStore.runWithIO(storeState)
          with Logger.runWithIO
          with Clock.runWithIO;

    println("Starting Weft HTML SSR server on http://127.0.0.1:8080");
    println("  App:             http://127.0.0.1:8080/");
    println("  Living Specs UI: http://127.0.0.1:8080/_specs");

    match Server.serve(ServerConfig.local(8080), ioApp) {
        case Ok(())   => ()
        case Err(msg) => println("Server error: ${msg}")
    }
}
