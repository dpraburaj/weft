pub mod Weft.Spec {
    use Weft.ContractRouter
    use Weft.Endpoint
    use Weft.Endpoint.EndpointMeta
    use Weft.Json
    use Weft.Spec
    use Weft.Spec.EndpointCoverage
    use Weft.Spec.FeatureSummary
    use Weft.Spec.JourneyReport
    use Weft.Spec.SpecRecord
    use Weft.Spec.SpecReport
    use Weft.Spec.StepKind
    use Weft.Spec.StepReport
    use Weft.TestSession
    use Weft.TestSession.HttpExchange

    ///
    /// Lightweight E2E specification recorder turning your real `@Test` journeys
    /// (`TestSession`, `TestAssert`, pure handlers, SQLite in-memory) directly into
    /// living specifications, route coverage reports, Markdown, and editorial HTML
    /// with zero duplicate test suites and zero effect spies.
    ///
    /// Example:
    /// ```flix
    /// let journey = Spec.journey("Checkout", "Shopper completes order and receives email", () ->
    ///     region rc {
    ///         let browser = TestSession.make(rc);
    ///         Spec.givenStep("Ada signs in and adds 2 bags", browser, () -> { ... });
    ///         Spec.whenStep("Ada submits shipping details", browser, () -> { ... });
    ///         Spec.thenCheck("Inventory decrements and confirmation email is sent", () -> {
    ///             assertEq(expected = 22, stock);
    ///             assertEq(expected = 1, List.length(sentEmails))
    ///         })
    ///     }
    /// );
    /// ```
    ///
    pub eff SpecRecord {
        def recordStep(kind: StepKind, label: String, passed: Bool, detail: Option[String], exchanges: List[HttpExchange]): Unit
        def setDescription(desc: String): Unit
        def addTag(tag: String): Unit
    }

    pub enum StepKind with Eq {
        case Step
        case Given
        case When
        case Then
    }

    instance ToString[StepKind] {
        pub def toString(k: StepKind): String = match k {
            case StepKind.Step  => "Step"
            case StepKind.Given => "Given"
            case StepKind.When  => "When"
            case StepKind.Then  => "Then"
        }
    }

    pub enum StepReport {
        case StepReport({
            kind      = StepKind,
            label     = String,
            passed    = Bool,
            detail    = Option[String],
            exchanges = List[HttpExchange]
        })
    }

    pub enum JourneyReport {
        case JourneyReport({
            feature        = String,
            rule           = Option[String],
            title          = String,
            description    = Option[String],
            tags           = List[String],
            passed         = Bool,
            steps          = List[StepReport],
            failureSummary = Option[String]
        })
    }

    pub enum FeatureSummary {
        case FeatureSummary({
            title    = String,
            passed   = Bool,
            journeys = List[JourneyReport]
        })
    }

    pub enum EndpointCoverage {
        case EndpointCoverage({
            endpoint = EndpointMeta,
            covered  = Bool,
            journeys = List[String]
        })
    }

    pub enum SpecReport {
        case SpecReport({
            title          = String,
            version        = String,
            description    = Option[String],
            journeys       = List[JourneyReport],
            coverage       = List[EndpointCoverage],
            totalJourneys  = Int32,
            passedJourneys = Int32,
            failedJourneys = Int32,
            totalSteps     = Int32,
            passedSteps    = Int32,
            failedSteps    = Int32
        })
    }

    // --- Journey Recorders (Wrap Real E2E Tests Directly!) ---

    ///
    /// Executes an E2E journey `body`, recording every `Spec.step` / `Spec.check` and
    /// all `TestSession` HTTP exchanges automatically. Any `Assert` failure propagates
    /// normally with its full Flix test stack trace.
    ///
    pub def journey(
        feature: String,
        title: String,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord) =
        journeyInternal(feature, None, title, body)

    ///
    /// Like `Spec.journey`, grouped under an explicit business `rule` heading.
    ///
    pub def journeyUnder(
        feature: String,
        rule: String,
        title: String,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord) =
        journeyInternal(feature, Some(rule), title, body)

    def journeyInternal(
        feature: String,
        ruleOpt: Option[String],
        title: String,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord) =
        region rc {
            let stepsRef: Ref[List[StepReport], rc] = Ref.fresh(rc, Nil);
            let descRef: Ref[Option[String], rc] = Ref.fresh(rc, None);
            let tagsRef: Ref[List[String], rc] = Ref.fresh(rc, Nil);

            let _ = run {
                body()
            } with handler SpecRecord {
                def recordStep(kind, label, passed, detail, exchanges, k) = {
                    let st = StepReport.StepReport({
                        kind      = kind,
                        label     = label,
                        passed    = passed,
                        detail    = detail,
                        exchanges = exchanges
                    });
                    Ref.transform(xs -> st :: xs, stepsRef);
                    k()
                }
                def setDescription(d, k) = {
                    Ref.put(Some(d), descRef);
                    k()
                }
                def addTag(t, k) = {
                    Ref.transform(xs -> t :: xs, tagsRef);
                    k()
                }
            };

            buildJourneyReport(feature, ruleOpt, title, Ref.get(descRef), List.reverse(Ref.get(tagsRef)), List.reverse(Ref.get(stepsRef)))
        }

    ///
    /// Like `Spec.journey`, but also intercepts `Assert` failures so a full suite of
    /// E2E journeys can finish executing and render both passing and failing journeys
    /// in a `SpecReport` / HTML monograph (e.g. in CI).
    ///
    pub def captureJourney(
        feature: String,
        title: String,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) =
        captureJourneyInternal(feature, None, title, body)

    ///
    /// Like `Spec.captureJourney`, grouped under an explicit business `rule` heading.
    ///
    pub def captureJourneyUnder(
        feature: String,
        rule: String,
        title: String,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) =
        captureJourneyInternal(feature, Some(rule), title, body)

    def captureJourneyInternal(
        feature: String,
        ruleOpt: Option[String],
        title: String,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) =
        region rc {
            let stepsRef: Ref[List[StepReport], rc] = Ref.fresh(rc, Nil);
            let descRef: Ref[Option[String], rc] = Ref.fresh(rc, None);
            let tagsRef: Ref[List[String], rc] = Ref.fresh(rc, Nil);
            let failMsgRef: Ref[Option[String], rc] = Ref.fresh(rc, None);

            let _ = run {
                run {
                    let _ = body();
                    ()
                } with handler Assert {
                    def assert(cond, msg, k) =
                        if (cond) k()
                        else {
                            Ref.put(Some(RichString.toString(msg)), failMsgRef);
                            ()
                        }
                }
            } with handler SpecRecord {
                def recordStep(kind, label, passed, detail, exchanges, k) = {
                    let st = StepReport.StepReport({
                        kind      = kind,
                        label     = label,
                        passed    = passed,
                        detail    = detail,
                        exchanges = exchanges
                    });
                    Ref.transform(xs -> st :: xs, stepsRef);
                    k()
                }
                def setDescription(d, k) = {
                    Ref.put(Some(d), descRef);
                    k()
                }
                def addTag(t, k) = {
                    Ref.transform(xs -> t :: xs, tagsRef);
                    k()
                }
            };

            let recordedSteps = List.reverse(Ref.get(stepsRef));
            let finalSteps = match Ref.get(failMsgRef) {
                case None => recordedSteps
                case Some(errMsg) =>
                    let failStep = StepReport.StepReport({
                        kind      = StepKind.Then,
                        label     = "Assertion failed",
                        passed    = false,
                        detail    = Some(errMsg),
                        exchanges = Nil
                    });
                    List.append(recordedSteps, failStep :: Nil)
            };
            buildJourneyReport(feature, ruleOpt, title, Ref.get(descRef), List.reverse(Ref.get(tagsRef)), finalSteps)
        }

    def buildJourneyReport(
        feature: String,
        ruleOpt: Option[String],
        title: String,
        descOpt: Option[String],
        tags: List[String],
        steps: List[StepReport]
    ): JourneyReport = {
        let failedSteps = List.filter(s -> { let StepReport.StepReport(x) = s; not x#passed }, steps);
        let passed = List.isEmpty(failedSteps);
        let failureSummary = if (passed) None else {
            let msgs = List.map(s -> {
                let StepReport.StepReport(x) = s;
                match x#detail {
                    case Some(d) => "${x#label}: ${d}"
                    case None    => x#label
                }
            }, failedSteps);
            Some(String.intercalate(" | ", msgs))
        };
        JourneyReport.JourneyReport({
            feature        = feature,
            rule           = ruleOpt,
            title          = title,
            description    = descOpt,
            tags           = List.distinct(tags),
            passed         = passed,
            steps          = steps,
            failureSummary = failureSummary
        })
    }

    // --- E2E Step Helpers (Wrap Any Normal Flix / TestSession Code) ---

    ///
    /// Records an E2E step executed against `session`, automatically enabling HTTP recording
    /// on `session`, draining all HTTP exchanges performed during `body`, and returning `body`'s result.
    ///
    pub def step(
        label: String,
        session: TestSession[r],
        body: Unit -> a \ ef
    ): a \ ef + {SpecRecord, r} =
        runStepWithSession(StepKind.Step, label, None, session, body)

    pub def givenStep(
        label: String,
        session: TestSession[r],
        body: Unit -> a \ ef
    ): a \ ef + {SpecRecord, r} =
        runStepWithSession(StepKind.Given, label, None, session, body)

    pub def whenStep(
        label: String,
        session: TestSession[r],
        body: Unit -> a \ ef
    ): a \ ef + {SpecRecord, r} =
        runStepWithSession(StepKind.When, label, None, session, body)

    pub def thenStep(
        label: String,
        session: TestSession[r],
        body: Unit -> a \ ef
    ): a \ ef + {SpecRecord, r} =
        runStepWithSession(StepKind.Then, label, None, session, body)

    pub def stepWith(
        kind: StepKind,
        label: String,
        detail: String,
        session: TestSession[r],
        body: Unit -> a \ ef
    ): a \ ef + {SpecRecord, r} =
        runStepWithSession(kind, label, Some(detail), session, body)

    def runStepWithSession(
        kind: StepKind,
        label: String,
        detailOpt: Option[String],
        session: TestSession[r],
        body: Unit -> a \ ef
    ): a \ ef + {SpecRecord, r} = {
        let _ = TestSession.withRecording(true, session);
        TestSession.clearExchanges(session);
        let result = body();
        let exs = TestSession.drainExchanges(session);
        let autoDetail = match detailOpt {
            case Some(d) => Some(d)
            case None => match List.last(exs) {
                case Some(lastEx) =>
                    Some("${TestSession.exchangeMethod(lastEx)} ${TestSession.exchangePath(lastEx)} -> HTTP ${TestSession.exchangeStatus(lastEx)}")
                case None => None
            }
        };
        SpecRecord.recordStep(kind, label, true, autoDetail, exs);
        result
    }

    ///
    /// Records an outcome verification step that inspects pure handler results, DB rows,
    /// `Mailer.runRecording` emails, or `JobStore` state without requiring a `TestSession`.
    ///
    pub def check(label: String, body: Unit -> a \ ef): a \ ef + SpecRecord = {
        let res = body();
        SpecRecord.recordStep(StepKind.Then, label, true, None, Nil);
        res
    }

    ///
    /// Records a pure setup step (e.g. seeding state) without a `TestSession`.
    ///
    pub def setup(label: String, body: Unit -> a \ ef): a \ ef + SpecRecord = {
        let res = body();
        SpecRecord.recordStep(StepKind.Given, label, true, None, Nil);
        res
    }

    ///
    /// Records an informational note step on the active journey.
    ///
    pub def note(label: String): Unit \ SpecRecord =
        SpecRecord.recordStep(StepKind.Step, label, true, None, Nil)

    pub def describe(desc: String): Unit \ SpecRecord =
        SpecRecord.setDescription(desc)

    pub def tag(t: String): Unit \ SpecRecord =
        SpecRecord.addTag(t)

    // --- Report Assembly & Route Coverage ---

    ///
    /// Assembles a `SpecReport` from a list of executed E2E `JourneyReport`s.
    ///
    pub def report(title: String, version: String, journeys: List[JourneyReport]): SpecReport = {
        let totalJourneys = List.length(journeys);
        let passedJourneys = List.count(j -> { let JourneyReport.JourneyReport(x) = j; x#passed }, journeys);
        let failedJourneys = totalJourneys - passedJourneys;
        let allSteps = List.flatMap(j -> { let JourneyReport.JourneyReport(x) = j; x#steps }, journeys);
        let totalSteps = List.length(allSteps);
        let passedSteps = List.count(s -> { let StepReport.StepReport(x) = s; x#passed }, allSteps);
        let failedSteps = totalSteps - passedSteps;
        SpecReport.SpecReport({
            title          = title,
            version        = version,
            description    = None,
            journeys       = journeys,
            coverage       = Nil,
            totalJourneys  = totalJourneys,
            passedJourneys = passedJourneys,
            failedJourneys = failedJourneys,
            totalSteps     = totalSteps,
            passedSteps    = passedSteps,
            failedSteps    = failedSteps
        })
    }

    pub def withReportDescription(desc: String, r: SpecReport): SpecReport = {
        let SpecReport.SpecReport(x) = r;
        SpecReport.SpecReport({ description = Some(desc) | x })
    }

    ///
    /// Computes automatic endpoint coverage by matching every HTTP exchange recorded
    /// across all E2E journeys against `endpoints`.
    ///
    pub def withRouteCoverage(endpoints: List[EndpointMeta], r: SpecReport): SpecReport = {
        let SpecReport.SpecReport(x) = r;
        let cov = List.map(em -> {
            let matchingJourneys = List.filterMap(j -> {
                let JourneyReport.JourneyReport(jr) = j;
                let exs = journeyExchanges(j);
                let hit = List.exists(ex ->
                    Endpoint.matchesRequest(TestSession.exchangeMethod(ex), TestSession.exchangePath(ex), em),
                    exs
                );
                if (hit) Some(jr#title) else None
            }, x#journeys);
            EndpointCoverage.EndpointCoverage({
                endpoint = em,
                covered  = not List.isEmpty(matchingJourneys),
                journeys = matchingJourneys
            })
        }, endpoints);
        SpecReport.SpecReport({ coverage = cov | x })
    }

    pub def withContractRouterCoverage(cr: ContractRouter[ef], r: SpecReport): SpecReport =
        withRouteCoverage(ContractRouter.endpoints(cr), r)

    // --- Assertions & Metrics ---

    pub def isPassing(r: SpecReport): Bool = {
        let SpecReport.SpecReport(x) = r;
        x#failedJourneys == 0
    }

    pub def coveragePercent(r: SpecReport): Int32 = {
        let SpecReport.SpecReport(x) = r;
        let total = List.length(x#coverage);
        if (total == 0) 100
        else {
            let covered = List.count(c -> { let EndpointCoverage.EndpointCoverage(y) = c; y#covered }, x#coverage);
            (covered * 100) / total
        }
    }

    pub def assertAll(r: SpecReport): Unit \ Assert = {
        let SpecReport.SpecReport(x) = r;
        if (x#failedJourneys == 0)
            ()
        else {
            let failures = x#journeys
                |> List.filterMap(j -> {
                    let JourneyReport.JourneyReport(jr) = j;
                    if (jr#passed) None
                    else Some("  - [${jr#feature}] ${jr#title}: ${Option.getWithDefault("failed", jr#failureSummary)}")
                })
                |> String.intercalate("\n");
            Assert.fail("Spec '${x#title}' failed (${x#failedJourneys}/${x#totalJourneys} journeys failed):\n${failures}")
        }
    }

    pub def assertFullCoverage(r: SpecReport): Unit \ Assert = {
        let SpecReport.SpecReport(x) = r;
        let uncovered = List.filterMap(c -> {
            let EndpointCoverage.EndpointCoverage(y) = c;
            if (y#covered) None else Some(Endpoint.metaKey(y#endpoint))
        }, x#coverage);
        if (List.isEmpty(uncovered))
            ()
        else
            Assert.fail("Spec '${x#title}' has uncovered route(s): " + String.intercalate(", ", uncovered))
    }

    // --- Grouping & Introspection ---

    pub def groupByFeature(journeys: List[JourneyReport]): List[FeatureSummary] = {
        let featureOrder = journeys
            |> List.map(j -> { let JourneyReport.JourneyReport(jr) = j; jr#feature })
            |> List.distinct;
        List.map(fname -> {
            let matching = List.filter(j -> { let JourneyReport.JourneyReport(jr) = j; jr#feature == fname }, journeys);
            let ok = List.forAll(j -> { let JourneyReport.JourneyReport(jr) = j; jr#passed }, matching);
            FeatureSummary.FeatureSummary({
                title    = fname,
                passed   = ok,
                journeys = matching
            })
        }, featureOrder)
    }

    pub def journeyPassed(j: JourneyReport): Bool =
        let JourneyReport.JourneyReport(jr) = j;
        jr#passed

    pub def journeyExchanges(j: JourneyReport): List[HttpExchange] = {
        let JourneyReport.JourneyReport(jr) = j;
        List.flatMap(s -> { let StepReport.StepReport(sr) = s; sr#exchanges }, jr#steps)
    }

    pub def reportTitle(r: SpecReport): String                   = let SpecReport.SpecReport(x) = r; x#title
    pub def reportVersion(r: SpecReport): String                 = let SpecReport.SpecReport(x) = r; x#version
    pub def reportDescription(r: SpecReport): Option[String]     = let SpecReport.SpecReport(x) = r; x#description
    pub def reportJourneys(r: SpecReport): List[JourneyReport]   = let SpecReport.SpecReport(x) = r; x#journeys
    pub def reportCoverage(r: SpecReport): List[EndpointCoverage] = let SpecReport.SpecReport(x) = r; x#coverage
    pub def reportTotalJourneys(r: SpecReport): Int32            = let SpecReport.SpecReport(x) = r; x#totalJourneys
    pub def reportPassedJourneys(r: SpecReport): Int32           = let SpecReport.SpecReport(x) = r; x#passedJourneys
    pub def reportFailedJourneys(r: SpecReport): Int32           = let SpecReport.SpecReport(x) = r; x#failedJourneys
    pub def reportTotalSteps(r: SpecReport): Int32               = let SpecReport.SpecReport(x) = r; x#totalSteps
    pub def reportPassedSteps(r: SpecReport): Int32              = let SpecReport.SpecReport(x) = r; x#passedSteps
    pub def reportFailedSteps(r: SpecReport): Int32              = let SpecReport.SpecReport(x) = r; x#failedSteps

    // --- Exporters (Markdown + JSON) ---

    pub def toMarkdown(r: SpecReport): String = region rc {
        let SpecReport.SpecReport(x) = r;
        let sb = StringBuilder.empty(rc);
        StringBuilder.appendLine("# ${x#title} (v${x#version})", sb);
        StringBuilder.appendLine("", sb);
        match x#description {
            case Some(d) =>
                StringBuilder.appendLine(d, sb);
                StringBuilder.appendLine("", sb)
            case None => ()
        };
        let st = if (x#failedJourneys == 0) "VERIFIED" else "FAILING";
        StringBuilder.appendLine(
            "**Status:** ${st} | **Journeys:** ${x#passedJourneys}/${x#totalJourneys} passing | **Steps:** ${x#passedSteps}/${x#totalSteps} | **Route Coverage:** ${coveragePercent(r)}%",
            sb
        );
        StringBuilder.appendLine("", sb);

        if (not List.isEmpty(x#coverage)) {
            StringBuilder.appendLine("## Route Coverage", sb);
            StringBuilder.appendLine("", sb);
            StringBuilder.appendLine("| Method | Path | Covered | Journeys |", sb);
            StringBuilder.appendLine("|---|---|---|---|", sb);
            List.forEach(c -> {
                let EndpointCoverage.EndpointCoverage(y) = c;
                let badge = if (y#covered) "YES" else "NO";
                let jList = if (List.isEmpty(y#journeys)) "-" else String.intercalate(", ", y#journeys);
                StringBuilder.appendLine(
                    "| `${Endpoint.metaMethod(y#endpoint)}` | `${Endpoint.metaPattern(y#endpoint)}` | ${badge} | ${jList} |",
                    sb
                )
            }, x#coverage);
            StringBuilder.appendLine("", sb)
        } else ();

        List.forEach(f -> {
            let FeatureSummary.FeatureSummary(fs) = f;
            StringBuilder.appendLine("## ${fs#title}", sb);
            StringBuilder.appendLine("", sb);
            List.forEach(j -> {
                let JourneyReport.JourneyReport(jr) = j;
                let mark = if (jr#passed) "[PASS]" else "[FAIL]";
                StringBuilder.appendLine("### ${mark} ${jr#title}", sb);
                StringBuilder.appendLine("", sb);
                List.forEach(stItem -> {
                    let StepReport.StepReport(sr) = stItem;
                    let icon = if (sr#passed) "[x]" else "[ ]";
                    let suffix = match sr#detail {
                        case Some(d) => " — `${d}`"
                        case None    => ""
                    };
                    StringBuilder.appendLine("- ${icon} **${sr#kind}** ${sr#label}${suffix}", sb)
                }, jr#steps);
                let exs = journeyExchanges(j);
                if (not List.isEmpty(exs)) {
                    StringBuilder.appendLine("", sb);
                    StringBuilder.appendLine("```mermaid", sb);
                    StringBuilder.appendString(TestSession.exchangesToMermaid(exs), sb);
                    StringBuilder.appendLine("```", sb)
                } else ();
                StringBuilder.appendLine("", sb)
            }, fs#journeys)
        }, groupByFeature(x#journeys));

        StringBuilder.toString(sb)
    }

    pub def toJson(r: SpecReport): Json = {
        let SpecReport.SpecReport(x) = r;
        let journeysJson = List.map(j -> {
            let JourneyReport.JourneyReport(jr) = j;
            let stepsJson = List.map(s -> {
                let StepReport.StepReport(sr) = s;
                let base =
                    ("kind",      Json.str("${sr#kind}")) ::
                    ("label",     Json.str(sr#label)) ::
                    ("passed",    Json.bool(sr#passed)) ::
                    ("exchanges", Json.arr(List.map(TestSession.exchangeToJson, sr#exchanges))) ::
                    Nil;
                let withDet = match sr#detail {
                    case Some(d) => List.append(base, ("detail", Json.str(d)) :: Nil)
                    case None    => base
                };
                Json.obj(withDet)
            }, jr#steps);
            Json.obj(
                ("feature", Json.str(jr#feature)) ::
                ("title",   Json.str(jr#title)) ::
                ("passed",  Json.bool(jr#passed)) ::
                ("tags",    Json.arr(List.map(Json.str, jr#tags))) ::
                ("steps",   Json.arr(stepsJson)) ::
                Nil
            )
        }, x#journeys);

        let covJson = List.map(c -> {
            let EndpointCoverage.EndpointCoverage(y) = c;
            Json.obj(
                ("method",   Json.str("${Endpoint.metaMethod(y#endpoint)}")) ::
                ("pattern",  Json.str(Endpoint.metaPattern(y#endpoint))) ::
                ("covered",  Json.bool(y#covered)) ::
                ("journeys", Json.arr(List.map(Json.str, y#journeys))) ::
                Nil
            )
        }, x#coverage);

        Json.obj(
            ("title",           Json.str(x#title)) ::
            ("version",         Json.str(x#version)) ::
            ("passed",          Json.bool(x#failedJourneys == 0)) ::
            ("totalJourneys",   Json.int(x#totalJourneys)) ::
            ("passedJourneys",  Json.int(x#passedJourneys)) ::
            ("failedJourneys",  Json.int(x#failedJourneys)) ::
            ("totalSteps",      Json.int(x#totalSteps)) ::
            ("passedSteps",     Json.int(x#passedSteps)) ::
            ("failedSteps",     Json.int(x#failedSteps)) ::
            ("coveragePercent", Json.int(coveragePercent(r))) ::
            ("coverage",        Json.arr(covJson)) ::
            ("journeys",        Json.arr(journeysJson)) ::
            Nil
        )
    }

}
