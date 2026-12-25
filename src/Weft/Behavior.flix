pub mod Weft.Behavior {
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JArray, JBool, JString}
    use Util.Json.ToJson
    use Weft.App
    use Weft.Behavior.{BehaviorRecord, BehaviorStep, RecordingState}
    use Weft.Request
    use Weft.Response
    use Weft.Status
    use Weft.Url

    import java.util.Objects
    import java.io.{File => JFile}
    import java.lang.Exception
    import java.lang.{Object => JObject}
    import java.lang.System
    import java.lang.Throwable
    import java.nio.charset.StandardCharsets
    import java.nio.file.Files
    import java.nio.file.Paths
    import java.util.ArrayList

    ///
    /// A single live HTTP request/response exchange captured during an E2E behavior test,
    /// including optional plain-English `stage` label, request/response payloads, and every
    /// verified assertion proven on this step.
    ///
    pub type alias BehaviorStep = {
        stage          = String,
        method         = String,
        path           = String,
        status         = Int32,
        durationMs     = Int64,
        reqBody        = String,
        resContentType = String,
        resLocation    = String,
        resBody        = String,
        assertions     = List[String]
    }

    ///
    /// A single verified product behavior produced directly by an E2E test run.
    ///
    /// Serves all three audiences from one source of truth:
    /// - **Product Managers**: business `area`, `persona`, plain-English `title`, narrative `stage`s, and `✓` verified `assertions`
    /// - **QA**: dual-backend verification badges (`purePassed`, `realPassed`) and live HTTP `steps`
    /// - **Engineering**: stable behavior `id`, latency timings (`pureMs`, `realMs`), and request/response payloads
    ///
    pub type alias BehaviorRecord = {
        id          = String,
        area        = String,
        persona     = String,
        title       = String,
        pureRan     = Bool,
        purePassed  = Bool,
        pureMs      = Int64,
        realRan     = Bool,
        realPassed  = Bool,
        realMs      = Int64,
        steps       = List[BehaviorStep],
        updatedAtMs = Int64
    }

    enum RecordingState {
        case RecordingState(
            ArrayList[JObject],
            ArrayList[String],
            ArrayList[String]
        )
    }

    ///
    /// Convenience constructor for a `BehaviorStep` without payload, stage, or assertion fields.
    ///
    pub def step(method: String, path: String, status: Int32, durationMs: Int64): BehaviorStep = {
        stage          = "",
        method         = method,
        path           = path,
        status         = status,
        durationMs     = durationMs,
        reqBody        = "",
        resContentType = "",
        resLocation    = "",
        resBody        = "",
        assertions     = Nil
    }

    ///
    /// Default output directory where E2E tests publish `*.json` behavior records (`"build/behaviors"`).
    ///
    pub def defaultDir(): String = "build/behaviors"

    ///
    /// Reads the `E2E_MODE` environment variable (`"pure"`, `"real"`, or `"both"`; defaults to `"both"`).
    ///
    pub def configuredMode(): String \ IO = {
        let raw = System.getenv("E2E_MODE");
        if (Objects.isNull(raw)) "both"
        else {
            let trimmed = String.toLowerCase(String.trim(raw));
            if (String.isEmpty(trimmed)) "both" else trimmed
        }
    }

    ///
    /// Validates an `E2E_MODE` string (`""` / `"both"` / `"pure"` / `"real"`), returning
    /// `Err(...)` for unrecognized values so typos cannot silently skip all E2E tests.
    ///
    pub def parseMode(raw: String): Result[String, String] = {
        let norm = String.toLowerCase(String.trim(raw));
        if (String.isEmpty(norm) or norm == "both") Ok("both")
        else if (norm == "pure") Ok("pure")
        else if (norm == "real") Ok("real")
        else Err("Invalid E2E_MODE '${raw}': expected 'pure', 'real', or 'both'")
    }

    ///
    /// Validates the active `E2E_MODE` environment variable.
    ///
    pub def validateConfiguredMode(): Result[String, String] \ IO =
        parseMode(configuredMode())

    ///
    /// Returns the validated `E2E_MODE` (`"pure"`, `"real"`, or `"both"`), failing `Assert`
    /// immediately if `E2E_MODE` contains an unrecognized value.
    ///
    pub def requireConfiguredMode(): String \ {IO, Assert} =
        match validateConfiguredMode() {
            case Ok(m)    => m
            case Err(msg) =>
                Assert.fail(msg);
                "both"
        }

    pub def shouldRunPure(): Bool \ IO = {
        let m = configuredMode();
        m == "pure" or m == "both"
    }

    pub def shouldRunReal(): Bool \ IO = {
        let m = configuredMode();
        m == "real" or m == "both"
    }

    ///
    /// Returns `true` when `key` represents a secret, credential, token, cookie, or CSRF field
    /// whose value must be redacted in persisted behavior payloads and UI previews.
    ///
    pub def isSensitiveKey(key: String): Bool = {
        let lower = String.toLowerCase(String.trim(key));
        lower == "pwd" or
        lower == "pin" or
        lower == "ssn" or
        lower == "auth" or
        lower == "sid" or
        lower == "pass" or
        String.contains({substr = "password"}, lower) or
        String.contains({substr = "passwd"}, lower) or
        String.contains({substr = "secret"}, lower) or
        String.contains({substr = "token"}, lower) or
        String.contains({substr = "api_key"}, lower) or
        String.contains({substr = "apikey"}, lower) or
        String.contains({substr = "api-key"}, lower) or
        String.contains({substr = "authorization"}, lower) or
        String.contains({substr = "cookie"}, lower) or
        String.contains({substr = "cvv"}, lower) or
        String.contains({substr = "cvc"}, lower) or
        String.contains({substr = "otp"}, lower) or
        String.contains({substr = "totp"}, lower) or
        String.contains({substr = "private_key"}, lower) or
        String.contains({substr = "privatekey"}, lower) or
        String.contains({substr = "private-key"}, lower) or
        String.contains({substr = "credential"}, lower) or
        String.contains({substr = "session_id"}, lower) or
        String.contains({substr = "sessionid"}, lower) or
        String.contains({substr = "csrf"}, lower)
    }

    ///
    /// Redacts sensitive parameter values in a URL query string or `application/x-www-form-urlencoded` body.
    ///
    pub def redactQueryString(rawQuery: String): String =
        if (String.isEmpty(rawQuery)) ""
        else
            String.splitOn({substr = "&"}, rawQuery)
                |> List.map(part ->
                    match String.indexOfLeft({substr = "="}, part) {
                        case None => part
                        case Some(eqIdx) =>
                            let rawK = String.sliceLeft({end = eqIdx}, part);
                            let decodedK = Url.decodeQueryComponent(rawK);
                            if (isSensitiveKey(decodedK)) "${rawK}=[REDACTED]"
                            else part
                    }
                )
                |> String.intercalate("&")

    def redactJsonValue(j: Json): Json = match j {
        case Json.JObject(m) =>
            Json.JObject(Map.mapWithKey((k, v) ->
                if (isSensitiveKey(k)) JString("[REDACTED]")
                else redactJsonValue(v)
            , m))
        case JArray(xs) =>
            JArray(Vector.map(redactJsonValue, xs))
        case other => other
    }

    def redactMultipartPayload(raw: String): String = {
        let marker = "Content-Disposition:";
        if (not String.contains({substr = marker}, raw)) raw
        else {
            let segments = String.splitOn({substr = marker}, raw);
            match segments {
                case Nil => raw
                case head :: parts =>
                    let cleanParts = List.map(part -> {
                        let nameMarker = "name=\"";
                        match String.indexOfLeft({substr = nameMarker}, part) {
                            case None => part
                            case Some(ni) =>
                                let afterN = String.drop(ni + String.length(nameMarker), part);
                                match String.indexOfLeft({substr = "\""}, afterN) {
                                    case None => part
                                    case Some(ne) =>
                                        let fieldName = String.sliceLeft({end = ne}, afterN);
                                        if (not isSensitiveKey(fieldName)) part
                                        else {
                                            let sep = if (String.contains({substr = "\r\n\r\n"}, part)) "\r\n\r\n" else "\n\n";
                                            match String.indexOfLeft({substr = sep}, part) {
                                                case None => part
                                                case Some(bi) =>
                                                    let hdrs = String.sliceLeft({end = bi + String.length(sep)}, part);
                                                    let bodyRest = String.drop(bi + String.length(sep), part);
                                                    let lineSep = if (sep == "\r\n\r\n") "\r\n--" else "\n--";
                                                    match String.indexOfLeft({substr = lineSep}, bodyRest) {
                                                        case Some(endIdx) =>
                                                            hdrs + "[REDACTED]" + String.drop(endIdx, bodyRest)
                                                        case None =>
                                                            hdrs + "[REDACTED]"
                                                    }
                                            }
                                        }
                                }
                        }
                    }, parts);
                    head + String.intercalate("", List.map(p -> "${marker}${p}", cleanParts))
            }
        }
    }

    ///
    /// Redacts sensitive field values (passwords, secrets, tokens, API keys, CSRF tokens, OTPs, CVVs, etc.)
    /// from JSON, URL-encoded form, and multipart HTTP payloads before persisting or displaying them.
    ///
    pub def redactPayload(contentType: String, raw: String): String = {
        let trimmed = String.trim(raw);
        if (String.isEmpty(trimmed)) raw
        else {
            let ct = String.toLowerCase(contentType);
            if (String.contains({substr = "json"}, ct) or String.startsWith({prefix = "{"}, trimmed) or String.startsWith({prefix = "["}, trimmed)) {
                match Json.parse(trimmed) {
                    case Ok(j)  => Json.toCompactString(redactJsonValue(j))
                    case Err(_) => raw
                }
            } else if (String.contains({substr = "multipart/"}, ct) or (String.startsWith({prefix = "--"}, trimmed) and String.contains({substr = "Content-Disposition:"}, raw))) {
                redactMultipartPayload(raw)
            } else if (String.contains({substr = "application/x-www-form-urlencoded"}, ct)) {
                redactQueryString(raw)
            } else if (not String.startsWith({prefix = "<"}, trimmed) and not String.contains({substr = "\n"}, trimmed) and String.contains({substr = "="}, trimmed)) {
                let parts = String.splitOn({substr = "&"}, trimmed);
                let looksForm = List.forAll(p -> String.contains({substr = "="}, p) and not String.contains({substr = " "}, p), parts);
                if (looksForm) redactQueryString(trimmed) else raw
            } else {
                raw
            }
        }
    }

    ///
    /// Converts any human-readable text into a clean ASCII lowercase slug for filenames and IDs.
    ///
    pub def slugify(s: String): String = region rc {
        let sb = StringBuilder.empty(rc);
        let lower = String.toLowerCase(String.trim(s));
        let len = String.length(lower);
        def loop(i: Int32, lastDash: Bool): Unit \ {Read[rc], Write[rc]} =
            if (i >= len) ()
            else {
                let c = String.charAt(i, lower);
                let isAlnum = (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9');
                if (isAlnum) {
                    StringBuilder.append(c, sb);
                    loop(i + 1, false)
                } else if (not lastDash and StringBuilder.length(sb) > 0) {
                    StringBuilder.append('-', sb);
                    loop(i + 1, true)
                } else {
                    loop(i + 1, lastDash)
                }
            };
        loop(0, false);
        let out = StringBuilder.toString(sb);
        if (String.endsWith({suffix = "-"}, out)) String.dropRight(1, out) else out
    }

    def truncateBody(maxLen: Int32, s: String): String =
        if (String.length(s) <= maxLen) s
        else String.sliceLeft({end = maxLen}, s) + "\n… [truncated]"

    def isBinaryContentType(ct: String): Bool = {
        let lower = String.toLowerCase(ct);
        String.startsWith({prefix = "image/"}, lower) or
        String.startsWith({prefix = "audio/"}, lower) or
        String.startsWith({prefix = "video/"}, lower) or
        String.startsWith({prefix = "application/octet-stream"}, lower) or
        String.startsWith({prefix = "application/pdf"}, lower) or
        String.startsWith({prefix = "application/zip"}, lower)
    }

    // =========================================================================
    // Scoped Behavior Recording via Pure `Assert` Interception (Zero Global State!)
    // =========================================================================

    def notePrefix(): String = "__weft_behavior_note__:"
    def stagePushPrefix(): String = "__weft_behavior_stage_push__:"
    def stagePopMarker(): String = "__weft_behavior_stage_pop__"

    def currentStageIO(stageStack: ArrayList[String]): String \ IO = {
        let sz = stageStack.size();
        if (sz <= 0) "" else stageStack.get(sz - 1)
    }

    def drainPendingAssertionsIO(pending: ArrayList[String]): List[String] \ IO = {
        let sz = pending.size();
        def loop(i: Int32, acc: List[String]): List[String] \ IO =
            if (i >= sz) List.reverse(acc)
            else loop(i + 1, pending.get(i) :: acc);
        let out = loop(0, Nil);
        pending.clear();
        out
    }

    def recordNoteIO(stepsList: ArrayList[JObject], pending: ArrayList[String], msg: String): Unit \ IO = {
        let sz = stepsList.size();
        if (sz <= 0) {
            let _ = pending.add(msg);
            ()
        } else {
            let last: BehaviorStep = unchecked_cast(stepsList.get(sz - 1) as BehaviorStep);
            if (List.memberOf(msg, last#assertions)) ()
            else {
                let updated: BehaviorStep = { assertions = List.append(last#assertions, msg :: Nil) | last };
                let _ = stepsList.set(sz - 1, unchecked_cast(updated as JObject));
                ()
            }
        }
    }

    def rethrow(ex: Throwable): a =
        unsafe IO { throw ex }

    ///
    /// Groups the HTTP requests and assertions executed inside `body` under a single
    /// plain-English Product Manager story step (e.g. `Behavior.action("Admin drops stock to 0", () -> ...)`).
    ///
    /// 100% pure (`ef + Assert`, zero `IO` or global thread state): silently passes in plain
    /// `@Test` runs and is lexically intercepted when running inside `Behavior.withRecording`.
    ///
    pub def action(description: String, body: Unit -> a \ ef): a \ ef + Assert = {
        let trimmed = String.trim(description);
        Assert.assert(true, RichString.fromString("${stagePushPrefix()}${trimmed}"));
        try {
            let res = body();
            Assert.assert(true, RichString.fromString(stagePopMarker()));
            res
        } catch {
            case ex: Throwable =>
                Assert.assert(true, RichString.fromString(stagePopMarker()));
                rethrow(ex)
        }
    }

    ///
    /// Records a passing human-readable assertion on the most recent HTTP step when a behavior
    /// recording is active. Called automatically by `Weft.TestAssert` and `Behavior.verify`.
    ///
    pub def noteAssertion(description: String): Unit \ Assert = {
        let msg = String.trim(description);
        if (String.isEmpty(msg)) ()
        else Assert.assert(true, RichString.fromString("${notePrefix()}${msg}"))
    }

    ///
    /// Asserts `condition` and, on success, records `description` as a verified `✓` check
    /// directly in the Living Behavior Portal (`/_behaviors`).
    ///
    pub def verify(description: String, condition: Bool): Unit \ Assert =
        if (condition) noteAssertion(description)
        else Assert.fail("Verification failed: ${description}")

    // =========================================================================
    // Live HTTP Step Recording & E2E Entrypoints
    // =========================================================================

    def wrapRecordingWithState(
        state: RecordingState,
        inner: App[ef]
    ): App[ef + IO] = {
        let RecordingState.RecordingState(stepsList, stageStack, pending) = state;
        req -> {
            let t0 = System.currentTimeMillis();
            let resp = inner(req);
            let dt = Int64.max(0i64, System.currentTimeMillis() - t0);
            let rawQ = redactQueryString(Request.rawQuery(req));
            let fullPath = if (String.isEmpty(rawQ)) Request.path(req) else "${Request.path(req)}?${rawQ}";
            let reqCt = Request.header("Content-Type", req) |> Option.getWithDefault("");
            let reqBodyStr =
                if (isBinaryContentType(reqCt)) "[binary ${reqCt}]"
                else truncateBody(1500, redactPayload(reqCt, Request.body(req)));
            let resCt = Response.header("Content-Type", resp) |> Option.getWithDefault("");
            let rawLoc = Response.header("Location", resp) |> Option.getWithDefault("");
            let resLoc = match String.indexOfLeft({substr = "?"}, rawLoc) {
                case None => rawLoc
                case Some(qIdx) =>
                    let baseLoc = String.sliceLeft({end = qIdx}, rawLoc);
                    let restLoc = String.sliceRight({start = qIdx + 1}, rawLoc);
                    match String.indexOfLeft({substr = "#"}, restLoc) {
                        case None =>
                            "${baseLoc}?${redactQueryString(restLoc)}"
                        case Some(fIdx) =>
                            let qPart = String.sliceLeft({end = fIdx}, restLoc);
                            let fragPart = String.sliceRight({start = fIdx}, restLoc);
                            "${baseLoc}?${redactQueryString(qPart)}${fragPart}"
                    }
            };
            let resBodyStr =
                if (isBinaryContentType(resCt)) "[binary ${resCt}]"
                else truncateBody(2400, redactPayload(resCt, Response.body(resp)));
            let st: BehaviorStep = {
                stage          = currentStageIO(stageStack),
                method         = "${Request.method(req)}",
                path           = fullPath,
                status         = Status.code(Response.status(resp)),
                durationMs     = dt,
                reqBody        = reqBodyStr,
                resContentType = resCt,
                resLocation    = resLoc,
                resBody        = resBodyStr,
                assertions     = drainPendingAssertionsIO(pending)
            };
            let _ = stepsList.add(unchecked_cast(st as JObject));
            resp
        }
    }

    ///
    /// Activates lexically scoped behavior recording (HTTP steps, `Behavior.action` story stages,
    /// and automatic `Weft.TestAssert` / `Behavior.verify` assertions) for the duration of `f`.
    /// Zero global JVM state — completely safe under failure, exceptions, and parallel test threads.
    ///
    pub def withRecording(
        stepsList: ArrayList[JObject],
        inner: App[ef1],
        f: App[ef1 + IO] -> a \ ef2
    ): a \ ef2 + {IO, Assert} = {
        let stageStack: ArrayList[String] = new ArrayList();
        let pending: ArrayList[String] = new ArrayList();
        let state = RecordingState.RecordingState(stepsList, stageStack, pending);
        let notePfx = notePrefix();
        let pushPfx = stagePushPrefix();
        let popMark = stagePopMarker();
        let notePfxLen = String.length(notePfx);
        let pushPfxLen = String.length(pushPfx);
        run {
            f(wrapRecordingWithState(state, inner))
        } with handler Assert {
            def assert(cond, msg, k) =
                if (cond) {
                    let s = RichString.toString(msg);
                    if (String.startsWith({prefix = notePfx}, s)) {
                        recordNoteIO(stepsList, pending, String.drop(notePfxLen, s));
                        k()
                    } else if (String.startsWith({prefix = pushPfx}, s)) {
                        let _ = stageStack.add(String.drop(pushPfxLen, s));
                        k()
                    } else if (s == popMark) {
                        let sz = stageStack.size();
                        if (sz > 0) { let _ = stageStack.remove(sz - 1); () } else ();
                        k()
                    } else {
                        Assert.assert(true, msg);
                        k()
                    }
                } else {
                    Assert.assert(false, msg);
                    k()
                }
        }
    }

    ///
    /// Extracts all recorded `BehaviorStep`s in chronological order from `stepsList`.
    ///
    pub def collectSteps(stepsList: ArrayList[JObject]): List[BehaviorStep] \ IO = {
        let sz = stepsList.size();
        def loop(i: Int32, acc: List[BehaviorStep]): List[BehaviorStep] \ IO =
            if (i >= sz) List.reverse(acc)
            else {
                let st: BehaviorStep = unchecked_cast(stepsList.get(i) as BehaviorStep);
                loop(i + 1, st :: acc)
            };
        loop(0, Nil)
    }

    ///
    /// Executes an E2E behavior test against a real/IO `app`, recording every HTTP step,
    /// narrative stage, and verified assertion to `build/behaviors/<slug>.json`.
    ///
    pub def record(
        area: String,
        persona: String,
        title: String,
        app: App[ef1],
        scenario: App[ef1 + IO] -> Unit \ ef2
    ): Unit \ ef2 + {IO, Assert} =
        recordInDir(defaultDir(), false, area, persona, title, app, scenario)

    ///
    /// Executes an E2E behavior test against a pure in-memory `app`, recording every HTTP step,
    /// narrative stage, and verified assertion to `build/behaviors/<slug>.json`.
    ///
    pub def recordPure(
        area: String,
        persona: String,
        title: String,
        app: App[ef1],
        scenario: App[ef1 + IO] -> Unit \ ef2
    ): Unit \ ef2 + {IO, Assert} =
        recordInDir(defaultDir(), true, area, persona, title, app, scenario)

    ///
    /// Executes an E2E behavior test against `app` and writes the verified record into `dir`.
    ///
    pub def recordInDir(
        dir: String,
        isPure: Bool,
        area: String,
        persona: String,
        title: String,
        app: App[ef1],
        scenario: App[ef1 + IO] -> Unit \ ef2
    ): Unit \ ef2 + {IO, Assert} = {
            let stepsList: ArrayList[JObject] = new ArrayList();
            let t0 = System.currentTimeMillis();
            withRecording(stepsList, app, recordedApp -> scenario(recordedApp));
            let dt = Int64.max(0i64, System.currentTimeMillis() - t0);
            let rec: BehaviorRecord = {
                id          = slugify("${area}-${title}"),
                area        = area,
                persona     = persona,
                title       = title,
                pureRan     = isPure,
                purePassed  = isPure,
                pureMs      = if (isPure) dt else 0i64,
                realRan     = not isPure,
                realPassed  = not isPure,
                realMs      = if (isPure) 0i64 else dt,
                steps       = collectSteps(stepsList),
                updatedAtMs = System.currentTimeMillis()
            };
            writeBehavior(dir, rec)
        }

    ///
    /// Executes a single E2E scenario across both pure in-memory handlers (`runPure`) and real
    /// database/IO handlers (`runReal`) according to `E2E_MODE` (`pure` | `real` | `both`),
    /// publishing both verification badges, timings, narrative steps, assertions, and live HTTP traces.
    ///
    pub def recordDual(
        area: String,
        persona: String,
        title: String,
        runPure: (App[IO] -> Unit \ {IO, Assert}) -> Unit \ {IO, Assert},
        runReal: (App[IO] -> Unit \ {IO, Assert}) -> Unit \ {IO, Assert},
        scenario: App[IO] -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        recordDualInDir(defaultDir(), area, persona, title, runPure, runReal, scenario)

    ///
    /// Like `recordDual`, writing the resulting `BehaviorRecord` into `dir`.
    ///
    pub def recordDualInDir(
        dir: String,
        area: String,
        persona: String,
        title: String,
        runPure: (App[IO] -> Unit \ {IO, Assert}) -> Unit \ {IO, Assert},
        runReal: (App[IO] -> Unit \ {IO, Assert}) -> Unit \ {IO, Assert},
        scenario: App[IO] -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} = {
            let mode = requireConfiguredMode();
            let doPure = mode == "pure" or mode == "both";
            let doReal = mode == "real" or mode == "both";
            let stepsList: ArrayList[JObject] = new ArrayList();
            let pureMs = if (doPure) {
                let t0 = System.currentTimeMillis();
                runPure(app ->
                    if (doReal) scenario(app)
                    else withRecording(stepsList, app, recordedApp -> scenario(recordedApp))
                );
                Int64.max(0i64, System.currentTimeMillis() - t0)
            } else 0i64;
            let realMs = if (doReal) {
                let t0 = System.currentTimeMillis();
                runReal(app -> withRecording(stepsList, app, recordedApp -> scenario(recordedApp)));
                Int64.max(0i64, System.currentTimeMillis() - t0)
            } else 0i64;
            let rec: BehaviorRecord = {
                id          = slugify("${area}-${title}"),
                area        = area,
                persona     = persona,
                title       = title,
                pureRan     = doPure,
                purePassed  = doPure,
                pureMs      = pureMs,
                realRan     = doReal,
                realPassed  = doReal,
                realMs      = realMs,
                steps       = collectSteps(stepsList),
                updatedAtMs = System.currentTimeMillis()
            };
            writeBehavior(dir, rec)
        }

    // =========================================================================
    // JSON Codec, File Persistence & Markdown / JSON Reports
    // =========================================================================

    pub def stepToJson(s: BehaviorStep): Json =
        Json.JObject(Map#{
            "stage"          => JString(s#stage),
            "method"         => JString(s#method),
            "path"           => JString(s#path),
            "status"         => ToJson.toJson(s#status),
            "durationMs"     => ToJson.toJson(s#durationMs),
            "reqBody"        => JString(s#reqBody),
            "resContentType" => JString(s#resContentType),
            "resLocation"    => JString(s#resLocation),
            "resBody"        => JString(s#resBody),
            "assertions"     => ToJson.toJson(s#assertions)
        })

    pub def stepFromJson(j: Json): Option[BehaviorStep] =
        match (
            (Result.toOption(FromJson.decodeAtKey("method", j)): Option[String]),
            (Result.toOption(FromJson.decodeAtKey("path", j)): Option[String]),
            (Result.toOption(FromJson.decodeAtKey("status", j)): Option[Int64]),
            (Result.toOption(FromJson.decodeAtKey("durationMs", j)): Option[Int64])
        ) {
            case (Some(m), Some(p), Some(st), Some(ms)) =>
                let assertions = match FromJson.getAtKey("assertions", j) {
                    case Ok(JArray(xs)) =>
                        List.filterMap(x -> match x { case JString(s) => Some(s) case _ => None }, Vector.toList(xs))
                    case _ => Nil
                };
                Some({
                    stage          = getStr("stage", j),
                    method         = m,
                    path           = p,
                    status         = Int64.clampToInt32(min = 0, max = 999, st),
                    durationMs     = ms,
                    reqBody        = getStr("reqBody", j),
                    resContentType = getStr("resContentType", j),
                    resLocation    = getStr("resLocation", j),
                    resBody        = getStr("resBody", j),
                    assertions     = assertions
                })
            case _ => None
        }

    pub def recordToJson(r: BehaviorRecord): Json =
        Json.JObject(Map#{
            "id"          => JString(r#id),
            "area"        => JString(r#area),
            "persona"     => JString(r#persona),
            "title"       => JString(r#title),
            "pureRan"     => JBool(r#pureRan),
            "purePassed"  => JBool(r#purePassed),
            "pureMs"      => ToJson.toJson(r#pureMs),
            "realRan"     => JBool(r#realRan),
            "realPassed"  => JBool(r#realPassed),
            "realMs"      => ToJson.toJson(r#realMs),
            "steps"       => JArray(List.toVector(List.map(stepToJson, r#steps))),
            "updatedAtMs" => ToJson.toJson(r#updatedAtMs)
        })

    def getStr(k: String, j: Json): String =
        match FromJson.getAtKey(k, j) {
            case Ok(JString(s)) => s
            case _              => ""
        }

    def getBool(k: String, j: Json): Bool =
        match FromJson.getAtKey(k, j) {
            case Ok(JBool(b)) => b
            case _            => false
        }

    def getInt64(k: String, j: Json): Int64 =
        Result.getWithDefault(0i64, FromJson.decodeAtKey(k, j))

    pub def recordFromJson(j: Json): Option[BehaviorRecord] = {
        let id = getStr("id", j);
        let title = getStr("title", j);
        if (String.isEmpty(id) or String.isEmpty(title)) None
        else {
            let steps = match FromJson.getAtKey("steps", j) {
                case Ok(JArray(xs)) => List.filterMap(stepFromJson, Vector.toList(xs))
                case _              => Nil
            };
            Some({
                id          = id,
                area        = getStr("area", j),
                persona     = getStr("persona", j),
                title       = title,
                pureRan     = getBool("pureRan", j),
                purePassed  = getBool("purePassed", j),
                pureMs      = getInt64("pureMs", j),
                realRan     = getBool("realRan", j),
                realPassed  = getBool("realPassed", j),
                realMs      = getInt64("realMs", j),
                steps       = steps,
                updatedAtMs = getInt64("updatedAtMs", j)
            })
        }
    }

    pub def isPassing(r: BehaviorRecord): Bool =
        (r#pureRan or r#realRan) and
        (not r#pureRan or r#purePassed) and
        (not r#realRan or r#realPassed)

    ///
    /// Writes a single `BehaviorRecord` to `<dir>/<slug>.json` (race-free under parallel `flix test`).
    ///
    pub def writeBehavior(dir: String, rec: BehaviorRecord): Unit \ IO = {
        let _ = try {
            let d = new JFile(dir);
            let _ = d.mkdirs();
            let slug = slugify(rec#id);
            let fileName = if (String.isEmpty(slug)) "behavior" else slug;
            let p = Paths.get("${dir}/${fileName}.json");
            let jsonStr = Json.toCompactString(recordToJson(rec));
            let _ = Files.writeString(p, jsonStr, StandardCharsets.UTF_8);
            ()
        } catch {
            case _: Exception => ()
        };
        ()
    }

    ///
    /// Loads all `*.json` behavior records from `dir`, sorted deterministically by `(area, title)`.
    ///
    pub def loadAll(dir: String): List[BehaviorRecord] \ IO =
        try {
            let d = new JFile(dir);
            if (not d.exists() or not d.isDirectory()) Nil
            else {
                let arr = d.listFiles();
                if (Objects.isNull(arr)) Nil
                else {
                    let files = unsafe Read[Global] as IO { Array.toList(arr) };
                    files
                        |> List.filter(f -> f.isFile() and String.endsWith({suffix = ".json"}, f.getName()))
                        |> List.filterMap(f ->
                            try {
                                let raw = Files.readString(f.toPath(), StandardCharsets.UTF_8);
                                match Json.parse(raw) {
                                    case Ok(j)  => recordFromJson(j)
                                    case Err(_) => None
                                }
                            } catch {
                                case _: Exception => None
                            }
                        )
                        |> List.sortWith((a, b) ->
                            match a#area <=> b#area {
                                case Comparison.EqualTo => a#title <=> b#title
                                case other              => other
                            }
                        )
                }
            }
        } catch {
            case _: Exception => Nil
        }

    ///
    /// Builds a machine-readable JSON summary report of all loaded behaviors.
    ///
    pub def reportJson(title: String, records: List[BehaviorRecord]): Json = {
        let total = List.length(records);
        let passing = List.count(isPassing, records);
        let pureVerified = List.count(r -> r#pureRan and r#purePassed, records);
        let realVerified = List.count(r -> r#realRan and r#realPassed, records);
        let totalAssertions = List.foldLeft((acc, r) ->
            acc + List.foldLeft((a, s) -> a + List.length(s#assertions), 0, r#steps)
        , 0, records);
        let areas = distinctStrings(List.map(r -> r#area, records));
        Json.JObject(Map#{
            "title"           => JString(title),
            "total"           => ToJson.toJson(total),
            "passing"         => ToJson.toJson(passing),
            "pureVerified"    => ToJson.toJson(pureVerified),
            "realVerified"    => ToJson.toJson(realVerified),
            "totalAssertions" => ToJson.toJson(totalAssertions),
            "areas"           => ToJson.toJson(areas),
            "behaviors"       => JArray(List.toVector(List.map(recordToJson, records)))
        })
    }

    def escapeMdInline(s: String): String =
        s
            |> String.replace({src = "\r\n"}, {dst = " "})
            |> String.replace({src = "\r"}, {dst = " "})
            |> String.replace({src = "\n"}, {dst = " "})
            |> String.replace({src = "&"}, {dst = "&amp;"})
            |> String.replace({src = "<"}, {dst = "&lt;"})
            |> String.replace({src = ">"}, {dst = "&gt;"})

    def escapeMdCode(s: String): String = {
        let singleLine = s
            |> String.replace({src = "\r\n"}, {dst = " "})
            |> String.replace({src = "\r"}, {dst = " "})
            |> String.replace({src = "\n"}, {dst = " "});
        if (String.contains({substr = "`"}, singleLine)) {
            let safe = String.replace({src = "``"}, {dst = "` `"}, singleLine);
            "`` ${safe} ``"
        } else {
            "`${singleLine}`"
        }
    }

    ///
    /// Renders a PR-diffable Markdown living specification directly from verified E2E records,
    /// including plain-English narrative stages and `✓` verified assertions, escaping raw HTML,
    /// newlines, and inline code spans safely.
    ///
    pub def renderMarkdown(title: String, records: List[BehaviorRecord]): String = {
        let total = List.length(records);
        let passing = List.count(isPassing, records);
        let areas = distinctStrings(List.map(r -> r#area, records));
        let header = "# ${escapeMdInline(title)} — Living E2E Behavior Specification\n\n" +
            "- **Verified Behaviors:** ${passing} / ${total}\n" +
            "- **Source of Truth:** Automated End-to-End Test Suite (`Weft.Behavior`)\n\n";
        let sections = List.map(area -> {
            let items = List.filter(r -> r#area == area, records);
            let rows = List.map(r -> {
                let pBadge = if (r#pureRan) (if (r#purePassed) "Pure ✓ (${r#pureMs}ms)" else "Pure ✗") else "Pure —";
                let rBadge = if (r#realRan) (if (r#realPassed) "Real ✓ (${r#realMs}ms)" else "Real ✗") else "Real —";
                let stepList = List.map(st -> {
                    let stagePrefix = if (String.isEmpty(st#stage)) "" else "**${escapeMdInline(st#stage)}** — ";
                    let locPart = if (String.isEmpty(st#resLocation)) "" else " → ${escapeMdCode(st#resLocation)}";
                    let baseLine = "  - ${stagePrefix}${escapeMdCode("${st#method} ${st#path}")} → **${st#status}**${locPart} (${st#durationMs}ms)";
                    if (List.isEmpty(st#assertions)) baseLine
                    else {
                        let checks = List.map(a -> "    - ✓ ${escapeMdInline(a)}", st#assertions) |> String.intercalate("\n");
                        "${baseLine}\n${checks}"
                    }
                }, r#steps) |> String.intercalate("\n");
                "### ${escapeMdInline(r#title)}\n- **Persona:** ${escapeMdInline(r#persona)} · **Verification:** ${pBadge} · ${rBadge} · **Behavior ID:** ${escapeMdCode(r#id)}\n${stepList}\n"
            }, items) |> String.intercalate("\n");
            "## ${escapeMdInline(area)} (${List.length(items)})\n\n${rows}\n"
        }, areas) |> String.intercalate("\n");
        header + sections
    }

    pub def distinctStrings(xs: List[String]): List[String] =
        List.foldLeft((acc, x) -> if (List.memberOf(x, acc)) acc else List.append(acc, x :: Nil), Nil, xs)
}
