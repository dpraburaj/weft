mod TestUpstreamTesting {
    use Assert.assertEq
    use Assert.assertTrue
    use Time.Clock
    use Weft.App
    use Weft.Behavior
    use Weft.BehaviorRunner
    use Weft.Cache
    use Weft.Db
    use Weft.Db.Sqlite
    use Weft.DbError
    use Weft.DbTest
    use Weft.Email
    use Weft.HttpError
    use Weft.JobQueue
    use Weft.JobStore
    use Weft.JobWorker
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use Weft.Layer
    use Weft.Mailer
    use Weft.Metrics
    use Weft.Middleware
    use Weft.Random
    use Weft.RateLimiter
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.SessionStore
    use Weft.Sql.Schema
    use Weft.Sql.TableCodec
    use Weft.StaticStore
    use Weft.Status
    use Weft.TestAssert
    use Weft.TestEffects
    use Weft.TestSession
    use Weft.Tracing

    import java.util.Objects
    import java.io.{File => JFile}
    import java.lang.System

    def cleanupDir(dir: String): Unit \ IO = {
        let d = new JFile(dir);
        let files = d.listFiles();
        if (not Objects.isNull(files)) {
            unsafe Read[Global] as IO {
                Array.forEach(f -> { let _ = f.delete(); () }, files)
            }
        } else ();
        let _ = d.delete();
        ()
    }

    @Test
    def testBehaviorRunnerBridgeAndFailureRecording(): Unit \ {IO, Assert} = {
        let tmpDir = "${System.getProperty("java.io.tmpdir")}/weft-runner-test-${System.nanoTime()}";

        let pureApp: App[{SessionStore, Cache, RateLimiter, Metrics, Tracing, Random, Clock, StaticStore, Logger}] =
            (Router.empty()
                |> Router.get("/html", () -> Response.html("<a href=\"/next/42\">Subscribe &amp; Save &#39;Now&#39;</a><form action=\"/submit/99\"></form>"))
                |> Router.get("/redir", () -> Response.seeOther("/target/7"))
                |> Router.post("/graphql", () -> Response.encodeJson(JObject(Map#{
                    "data" => JObject(Map#{"product" => JObject(Map#{"slug" => JString("dac-pro"), "id" => ToJson.toJson(42i64)})})
                })))
                |> Router.get("/bearer", () -> {
                    let h = Req.header("Authorization") |> Option.getWithDefault("");
                    Response.text(h)
                })
                |> Router.post("/bearer", () -> {
                    let h = Req.header("Authorization") |> Option.getWithDefault("");
                    Response.text("${h}|${Req.body()}")
                })
                |> Router.toApp
                |> Middleware.errorNegotiated)
                |> Layer.seal;

        let runner = BehaviorRunner.make(
            sc -> BehaviorRunner.bridgePureApp(
                serve -> TestEffects.runWebInfra(1735689600000i64, 7i64, Map.empty(), () -> serve(pureApp)),
                1735689600000i64,
                sc
            ),
            sc -> BehaviorRunner.bridgePureApp(
                serve -> TestEffects.runWebInfra(1735689600000i64, 7i64, Map.empty(), () -> serve(pureApp)),
                1735689600000i64,
                sc
            )
        ) |> BehaviorRunner.withDir(tmpDir);

        runner |> BehaviorRunner.record("Core Testing", "Developer", "Bridge pure app and assert HTML/JSON/GraphQL/Bearer", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);
            Behavior.action("Inspect HTML helpers and unescaped text assertions", () -> {
                let rHtml = TestSession.get("/html", app, s);
                TestAssert.ok(rHtml);
                TestAssert.bodyContainsText("Subscribe & Save 'Now'", rHtml);
                TestAssert.eq("Extracted href", Some("/next/42"), TestSession.extractHref("/next/", rHtml));
                TestAssert.eq("Extracted form action", Some("/submit/99"), TestSession.extractFormAction("/submit/", rHtml))
            });
            Behavior.action("Inspect redirect, GraphQL, and one-shot Bearer helpers", () -> {
                let rRedir = TestSession.get("/redir", app, s);
                let loc = TestAssert.redirectLocation(rRedir);
                TestAssert.eq("Redirect target", "/target/7", loc);

                let rGql = TestSession.postGraphQl("{ product { slug id } }", app, s);
                TestAssert.ok(rGql);
                TestAssert.jsonPathEq("data.product.slug", JString("dac-pro"), rGql);
                TestAssert.eq("Product slug", "dac-pro", TestAssert.jsonPathString("data.product.slug", rGql));
                TestAssert.eq("Product id", 42i64, TestAssert.jsonPathInt64("data.product.id", rGql));

                let rB1 = TestSession.getBearer("/bearer", "tok123", app, s);
                TestAssert.bodyEq("Bearer tok123", rB1);
                let rB2 = TestSession.postBearerJson("/bearer", "tok123", "{\"ok\":true}", app, s);
                TestAssert.bodyEq("Bearer tok123|{\"ok\":true}", rB2)
            })
        });

        // Verify failure recording writes a red BehaviorRecord before re-raising Assert
        let failed = run {
            runner |> BehaviorRunner.record("Core Testing", "QA", "Intentional failing behavior", (_ctx, app) -> region rc {
                let s = TestSession.make(rc);
                let r = TestSession.get("/html", app, s);
                TestAssert.status(404, r)
            });
            false
        } with handler Assert {
            def assert(cond, _msg, k) =
                if (cond) k()
                else true
        };
        assertTrue(failed);

        let all = Behavior.loadAll(tmpDir);
        assertEq(expected = 2, List.length(all));
        let passCount = List.count(Behavior.isPassing, all);
        let failCount = List.count(r -> not Behavior.isPassing(r), all);
        assertEq(expected = 1, passCount);
        assertEq(expected = 1, failCount);
        cleanupDir(tmpDir)
    }

    type alias NoteRow = { id = Int64, title = String }

    @Test
    def testDbTestWalStrictTableCodecAndJobDrain(): Unit \ {IO, Assert} =
        DbTest.withTempWalDb("weft-upstream-test", 2, db -> {
            let noteCodec: TableCodec[NoteRow] =
                TableCodec.make("notes", id -> title -> { id = id, title = title })
                    |> TableCodec.id64("id", x -> x#id)
                    |> TableCodec.textField("title", x -> x#title)
                    |> TableCodec.finish;

            let initRes = run {
                let _ = Db.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL)", Nil);
                JobStore.initSchema();
                DbTest.assertSchemaStrict(TableCodec.toTableDef(noteCodec) :: Nil);
                // Now add an uncovered table and verify strict mode catches it
                let _ = Db.execute("CREATE TABLE orphan_audit (id INTEGER PRIMARY KEY)", Nil);
                let strictRes = Schema.verifyAllStrict(TableCodec.toTableDef(noteCodec) :: Nil, Nil);
                let ignoredRes = Schema.verifyAllStrict(TableCodec.toTableDef(noteCodec) :: Nil, "orphan_audit" :: Nil);
                (strictRes, ignoredRes)
            } with Sqlite.runWith(db)
              with DbError.runToResult;

            match initRes {
                case Err((_, msg)) => Assert.fail("Init failed: ${msg}")
                case Ok((strictRes, ignoredRes)) =>
                    assertTrue(Result.isErr(strictRes));
                    assertTrue(Result.isOk(ignoredRes))
            };

            // Enqueue a job and drain via DbTest.drainJobsRecording
            let enqRes = run {
                let _ = JobQueue.dispatch("send_welcome", JObject(Map#{"to" => JString("ada@example.com")}));
                ()
            } with JobQueue.runWithDb
              with Sqlite.runWith(db)
              with DbError.runToResult
              with Clock.runWithIO;
            assertTrue(Result.isOk(enqRes));

            let reg = JobWorker.emptyRegistry()
                |> JobWorker.register("send_welcome", _job -> {
                    let _ = Mailer.sendResult(Email.make("noreply@weft.dev", "ada@example.com", "Welcome") |> Email.withText("Hi Ada"));
                    ()
                });
            let (emails, _reqs) = DbTest.drainJobsRecording(db, reg);
            assertEq(expected = 1, List.length(emails))
        })
}
