pub mod Weft.Spec {
    use Weft.App
    use Weft.Codec
    use Weft.ContractRouter
    use Weft.ContractRouter.FuzzConfig
    use Weft.Endpoint
    use Weft.Endpoint.EndpointMeta
    use Weft.Json
    use Weft.Response
    use Weft.Router
    use Weft.Spec
    use Weft.Spec.EndpointCoverage
    use Weft.Spec.Fact
    use Weft.Spec.FeatureSummary
    use Weft.Spec.Invariant
    use Weft.Spec.InvariantReport
    use Weft.Spec.JourneyReport
    use Weft.Spec.SpecRecord
    use Weft.Spec.SpecReport
    use Weft.Spec.StepKind
    use Weft.Spec.StepReport
    use Weft.Spec.TableReport
    use Weft.Spec.TableRowReport
    use Weft.Spec.TransitionOutcome
    use Weft.Spec.TransitionRowReport
    use Weft.Status
    use Weft.TestSession
    use Weft.TestSession.HttpExchange

    import java.io.File
    import java.io.FileOutputStream
    import java.lang.Exception
    import java.nio.charset.StandardCharsets

    ///
    /// General, transport-agnostic specification engine for Weft:
    /// 1. **Self-Describing Expectations (`Fact`s)** — `Spec.expectEq`, `Spec.expectDelta`, `Spec.expectStatus`, ...
    ///    Assertions themselves emit the rendered specification facts; clauses with zero expectations fail (`UNVERIFIED`).
    /// 2. **Declarative Decision Tables** — `Spec.table` / `Spec.tableUnder` (`Inputs -> Expected Outcome` truth tables).
    /// 3. **Explicit State Lifecycles** — `Spec.transitions` / `Spec.transitionsUnder` (`State × Command -> NextState | Rejected` + native SVG state diagram).
    /// 4. **Executable Domain Invariants** — `Spec.invariant` + `Spec.withInvariants` (verified automatically after steps & clauses with zero extra effect variables).
    /// 5. **Generative Boundary & Stateful Property Specs** — `Spec.fuzzContracts`, `Spec.stateMachine`, `Spec.runModelSteps`.
    /// 6. **Route + Status-Branch Coverage & Diffable `SPEC.md`** — Verifies every declared success and error HTTP status code (`201`, `401`, `404`, `409`, `422`).
    ///
    pub eff SpecRecord {
        def recordStep(kind: StepKind, label: String, passed: Bool, detail: Option[String], facts: List[Fact], exchanges: List[HttpExchange]): Unit
        def recordFact(fact: Fact): Unit
        def recordInvariant(name: String, passed: Bool, detail: Option[String]): Unit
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
            case StepKind.Step  => "Context"
            case StepKind.Given => "Given"
            case StepKind.When  => "When"
            case StepKind.Then  => "Then"
        }
    }

    ///
    /// A structured, machine-verified specification fact produced directly by an expectation
    /// (`Spec.expectEq`, `Spec.expectDelta`, `Spec.expectTrue`, ...). Cannot lie or drift from assertions.
    ///
    pub enum Fact {
        case Fact({
            label    = String,
            expected = String,
            actual   = String,
            passed   = Bool
        })
    }

    pub enum StepReport {
        case StepReport({
            kind      = StepKind,
            label     = String,
            passed    = Bool,
            detail    = Option[String],
            facts     = List[Fact],
            exchanges = List[HttpExchange]
        })
    }

    ///
    /// Single verified row in a declarative `Spec.table` decision table.
    ///
    pub enum TableRowReport {
        case TableRowReport({
            inputs   = List[String],
            expected = String,
            actual   = String,
            passed   = Bool
        })
    }

    ///
    /// Verified decision table (`Inputs -> Expected Outcome`).
    ///
    pub enum TableReport {
        case TableReport({
            inputHeaders = List[String],
            outputHeader = String,
            rows         = List[TableRowReport]
        })
    }

    ///
    /// Outcome of applying a command to a domain state in `Spec.transitions`.
    ///
    pub enum TransitionOutcome[st] {
        case Transitioned(st)
        case Rejected(String)
    }

    instance Eq[TransitionOutcome[st]] with Eq[st] {
        pub def eq(a: TransitionOutcome[st], b: TransitionOutcome[st]): Bool = match (a, b) {
            case (TransitionOutcome.Transitioned(s1), TransitionOutcome.Transitioned(s2)) => s1 == s2
            case (TransitionOutcome.Rejected(r1), TransitionOutcome.Rejected(r2))         => r1 == r2
            case _                                                                        => false
        }
    }

    instance ToString[TransitionOutcome[st]] with ToString[st] {
        pub def toString(o: TransitionOutcome[st]): String = match o {
            case TransitionOutcome.Transitioned(s) => "→ ${s}"
            case TransitionOutcome.Rejected("")    => "Rejected"
            case TransitionOutcome.Rejected(r)     => "Rejected (${r})"
        }
    }

    ///
    /// Verified row in a `Spec.transitions` state-lifecycle specification.
    ///
    pub enum TransitionRowReport {
        case TransitionRowReport({
            fromState = String,
            command   = String,
            expected  = String,
            actual    = String,
            nextState = Option[String],
            isAllowed = Bool,
            passed    = Bool
        })
    }

    ///
    /// Executable domain invariant verified automatically inside `Spec.withInvariants`.
    ///
    pub enum Invariant[ef: Eff] {
        case Invariant(String, Unit -> Unit \ ef)
    }

    ///
    /// Aggregated verification tally for a named executable domain invariant.
    ///
    pub enum InvariantReport {
        case InvariantReport({
            name          = String,
            checksRun     = Int32,
            passed        = Bool,
            failureDetail = Option[String]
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
            facts          = List[Fact],
            table          = Option[TableReport],
            transitions    = List[TransitionRowReport],
            steps          = List[StepReport],
            invariants     = List[InvariantReport],
            verifiedCount  = Int32,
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

    ///
    /// Endpoint coverage tracking BOTH route hits AND declared HTTP status-branch outcomes
    /// (success status + every declared `ErrorSpec` status code).
    ///
    pub enum EndpointCoverage {
        case EndpointCoverage({
            endpoint         = EndpointMeta,
            covered          = Bool,
            journeys         = List[String],
            expectedStatuses = List[Int32],
            observedStatuses = List[Int32],
            missingStatuses  = List[Int32]
        })
    }

    pub enum SpecReport {
        case SpecReport({
            title          = String,
            version        = String,
            description    = Option[String],
            journeys       = List[JourneyReport],
            invariants     = List[InvariantReport],
            coverage       = List[EndpointCoverage],
            totalJourneys  = Int32,
            passedJourneys = Int32,
            failedJourneys = Int32,
            totalSteps     = Int32,
            passedSteps    = Int32,
            failedSteps    = Int32,
            totalChecks    = Int32
        })
    }

    // =========================================================================
    // 1. Self-Describing Expectations (`Spec.expect*` -> Truthful `Fact`s)
    // =========================================================================

    ///
    /// Verifies `actual == expected` and records a structured `Fact(label, expected, actual)`
    /// directly into the specification report.
    ///
    pub def expectEq(
        label: String,
        expected: a,
        actual: a
    ): Unit \ {SpecRecord, Assert} with Eq[a], ToString[a] = {
        let ok = expected == actual;
        let expStr = "${expected}";
        let actStr = "${actual}";
        SpecRecord.recordFact(Fact.Fact({
            label    = label,
            expected = expStr,
            actual   = actStr,
            passed   = ok
        }));
        if (ok) ()
        else Assert.fail("${label}: expected '${expStr}', got '${actStr}'")
    }

    ///
    /// Verifies `actual != forbidden` and records a structured `Fact` in the specification report.
    ///
    pub def expectNeq(
        label: String,
        forbidden: a,
        actual: a
    ): Unit \ {SpecRecord, Assert} with Eq[a], ToString[a] = {
        let ok = actual != forbidden;
        let expStr = "!= ${forbidden}";
        let actStr = "${actual}";
        SpecRecord.recordFact(Fact.Fact({
            label    = label,
            expected = expStr,
            actual   = actStr,
            passed   = ok
        }));
        if (ok) ()
        else Assert.fail("${label}: expected value ${expStr}, got '${actStr}'")
    }

    pub def expectTrue(label: String, cond: Bool): Unit \ {SpecRecord, Assert} = {
        let actStr = if (cond) "Yes" else "No";
        SpecRecord.recordFact(Fact.Fact({
            label    = label,
            expected = "Yes",
            actual   = actStr,
            passed   = cond
        }));
        if (cond) ()
        else Assert.fail("${label}: expected true, got false")
    }

    pub def expectFalse(label: String, cond: Bool): Unit \ {SpecRecord, Assert} = {
        let ok = not cond;
        let actStr = if (ok) "No" else "Yes";
        SpecRecord.recordFact(Fact.Fact({
            label    = label,
            expected = "No",
            actual   = actStr,
            passed   = ok
        }));
        if (ok) ()
        else Assert.fail("${label}: expected false, got true")
    }

    ///
    /// Verifies an integer state transition delta (`after - before == expectedDelta`) and
    /// records the exact `before → after (delta)` fact in the specification report.
    ///
    pub def expectDelta(
        label: String,
        before: Int32,
        after: Int32,
        expectedDelta: Int32
    ): Unit \ {SpecRecord, Assert} = {
        let actualDelta = after - before;
        let ok = actualDelta == expectedDelta;
        let expAfter = before + expectedDelta;
        let expStr = "${before} → ${expAfter} (${formatSignedInt(expectedDelta)})";
        let actStr = "${before} → ${after} (${formatSignedInt(actualDelta)})";
        SpecRecord.recordFact(Fact.Fact({
            label    = label,
            expected = expStr,
            actual   = actStr,
            passed   = ok
        }));
        if (ok) ()
        else Assert.fail("${label}: expected transition ${expStr}, observed ${actStr}")
    }

    ///
    /// 64-bit variant of `Spec.expectDelta`.
    ///
    pub def expectDelta64(
        label: String,
        before: Int64,
        after: Int64,
        expectedDelta: Int64
    ): Unit \ {SpecRecord, Assert} = {
        let actualDelta = after - before;
        let ok = actualDelta == expectedDelta;
        let expAfter = before + expectedDelta;
        let expSign = if (expectedDelta >= 0i64) "+${expectedDelta}" else "${expectedDelta}";
        let actSign = if (actualDelta >= 0i64) "+${actualDelta}" else "${actualDelta}";
        let expStr = "${before} → ${expAfter} (${expSign})";
        let actStr = "${before} → ${after} (${actSign})";
        SpecRecord.recordFact(Fact.Fact({
            label    = label,
            expected = expStr,
            actual   = actStr,
            passed   = ok
        }));
        if (ok) ()
        else Assert.fail("${label}: expected transition ${expStr}, observed ${actStr}")
    }

    ///
    /// Verifies that an HTTP `Response` has status `expectedCode` and records the fact.
    ///
    pub def expectStatus(label: String, expectedCode: Int32, res: Response): Unit \ {SpecRecord, Assert} = {
        let actualCode = Response.statusCode(res);
        let ok = actualCode == expectedCode;
        let expStr = "HTTP ${expectedCode}";
        let actStr = "HTTP ${actualCode}";
        SpecRecord.recordFact(Fact.Fact({
            label    = label,
            expected = expStr,
            actual   = actStr,
            passed   = ok
        }));
        if (ok) ()
        else Assert.fail("${label}: expected ${expStr}, got ${actStr}")
    }

    ///
    /// Verifies that `actualText` contains `expectedSubstr` and records the clean human value.
    ///
    pub def expectContains(label: String, expectedSubstr: String, actualText: String): Unit \ {SpecRecord, Assert} = {
        let ok = String.contains({substr = expectedSubstr}, actualText);
        let preview = if (String.length(actualText) <= 80) actualText
                      else String.sliceLeft({end = 77}, actualText) + "...";
        let actStr = if (ok) expectedSubstr else "missing in '${preview}'";
        SpecRecord.recordFact(Fact.Fact({
            label    = label,
            expected = expectedSubstr,
            actual   = actStr,
            passed   = ok
        }));
        if (ok) ()
        else Assert.fail("${label}: expected text containing '${expectedSubstr}'")
    }

    pub def expectSome(label: String, opt: Option[a]): Option[a] \ {SpecRecord, Assert} with ToString[a] = match opt {
        case Some(v) =>
            SpecRecord.recordFact(Fact.Fact({ label = label, expected = "Some(_)", actual = "Some(${v})", passed = true }));
            Some(v)
        case None =>
            SpecRecord.recordFact(Fact.Fact({ label = label, expected = "Some(_)", actual = "None", passed = false }));
            Assert.fail("${label}: expected Some(_), got None");
            None
    }

    pub def expectNone(label: String, opt: Option[a]): Unit \ {SpecRecord, Assert} with ToString[a] = match opt {
        case None =>
            SpecRecord.recordFact(Fact.Fact({ label = label, expected = "None", actual = "None", passed = true }))
        case Some(v) =>
            SpecRecord.recordFact(Fact.Fact({ label = label, expected = "None", actual = "Some(${v})", passed = false }));
            Assert.fail("${label}: expected None, got Some(${v})")
    }

    pub def expectOk(label: String, res: Result[e, a]): Option[a] \ {SpecRecord, Assert} with ToString[e], ToString[a] = match res {
        case Ok(v) =>
            SpecRecord.recordFact(Fact.Fact({ label = label, expected = "Ok(_)", actual = "Ok(${v})", passed = true }));
            Some(v)
        case Err(err) =>
            SpecRecord.recordFact(Fact.Fact({ label = label, expected = "Ok(_)", actual = "Err(${err})", passed = false }));
            Assert.fail("${label}: expected Ok(_), got Err(${err})");
            None
    }

    pub def expectErr(label: String, res: Result[e, a]): Option[e] \ {SpecRecord, Assert} with ToString[e], ToString[a] = match res {
        case Err(err) =>
            SpecRecord.recordFact(Fact.Fact({ label = label, expected = "Err(_)", actual = "Err(${err})", passed = true }));
            Some(err)
        case Ok(v) =>
            SpecRecord.recordFact(Fact.Fact({ label = label, expected = "Err(_)", actual = "Ok(${v})", passed = false }));
            Assert.fail("${label}: expected Err(_), got Ok(${v})");
            None
    }

    def formatSignedInt(n: Int32): String =
        if (n >= 0) "+${n}" else "${n}"

    // =========================================================================
    // 2. Transport-Agnostic Domain Clauses (`Spec.clause` — Strict Fact Guard!)
    // =========================================================================

    ///
    /// Executes a transport-agnostic specification clause (pure domain logic, algebraic effects,
    /// SQLite, or HTTP). Enforces **anti-lying-prose**: if zero `Spec.expect*` facts are recorded,
    /// the clause automatically fails as unverified!
    ///
    pub def clause(
        feature: String,
        title: String,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord) + Assert = {
        let rep = journeyInternal(feature, None, title, true, body);
        if (journeyPassed(rep)) rep
        else {
            let JourneyReport.JourneyReport(jr) = rep;
            Assert.fail("Specification '${title}' failed: ${Option.getWithDefault("unverified", jr#failureSummary)}");
            rep
        }
    }

    pub def clauseUnder(
        feature: String,
        rule: String,
        title: String,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord) + Assert = {
        let rep = journeyInternal(feature, Some(rule), title, true, body);
        if (journeyPassed(rep)) rep
        else {
            let JourneyReport.JourneyReport(jr) = rep;
            Assert.fail("Specification '${title}' failed: ${Option.getWithDefault("unverified", jr#failureSummary)}");
            rep
        }
    }

    pub def captureClause(
        feature: String,
        title: String,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) =
        captureJourneyInternal(feature, None, title, true, body)

    pub def captureClauseUnder(
        feature: String,
        rule: String,
        title: String,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) =
        captureJourneyInternal(feature, Some(rule), title, true, body)

    // =========================================================================
    // 3. Declarative Decision Tables (`Spec.table` / `Spec.tableUnder`)
    // =========================================================================

    pub def row1(a: t1, expected: out): (List[String], t1, out) with ToString[t1] =
        ("${a}" :: Nil, a, expected)

    pub def row2(a: t1, b: t2, expected: out): (List[String], (t1, t2), out) with ToString[t1], ToString[t2] =
        ("${a}" :: "${b}" :: Nil, (a, b), expected)

    pub def row3(a: t1, b: t2, c: t3, expected: out): (List[String], (t1, t2, t3), out) with ToString[t1], ToString[t2], ToString[t3] =
        ("${a}" :: "${b}" :: "${c}" :: Nil, (a, b, c), expected)

    pub def row4(a: t1, b: t2, c: t3, d: t4, expected: out): (List[String], (t1, t2, t3, t4), out) with ToString[t1], ToString[t2], ToString[t3], ToString[t4] =
        ("${a}" :: "${b}" :: "${c}" :: "${d}" :: Nil, (a, b, c, d), expected)

    ///
    /// Verifies a declarative decision table (`Inputs -> Expected Outcome`) across all `cases`
    /// (pure functions, domain effects, SQLite, or HTTP) and renders a publication truth table.
    ///
    pub def table(
        feature: String,
        title: String,
        inputHeaders: List[String],
        outputHeader: String,
        cases: List[(List[String], inp, out)],
        evaluate: inp -> out \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) with Eq[out], ToString[out] =
        tableInternal(feature, None, title, inputHeaders, outputHeader, cases, evaluate)

    pub def tableUnder(
        feature: String,
        rule: String,
        title: String,
        inputHeaders: List[String],
        outputHeader: String,
        cases: List[(List[String], inp, out)],
        evaluate: inp -> out \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) with Eq[out], ToString[out] =
        tableInternal(feature, Some(rule), title, inputHeaders, outputHeader, cases, evaluate)

    def tableInternal(
        feature: String,
        ruleOpt: Option[String],
        title: String,
        inputHeaders: List[String],
        outputHeader: String,
        cases: List[(List[String], inp, out)],
        evaluate: inp -> out \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) with Eq[out], ToString[out] =
        region rc {
            let stepsRef: Ref[List[StepReport], rc] = Ref.fresh(rc, Nil);
            let invEventsRef: Ref[List[(String, Bool, Option[String])], rc] = Ref.fresh(rc, Nil);
            let descRef: Ref[Option[String], rc] = Ref.fresh(rc, None);
            let tagsRef: Ref[List[String], rc] = Ref.fresh(rc, "decision-table" :: Nil);

            let rowReports = run {
                List.map(match (displayCells, inpVal, expectedOut) -> {
                    let rowOutcome: (Option[out], Option[String]) = region rowRc {
                        let outRef: Ref[Option[out], rowRc] = Ref.fresh(rowRc, None);
                        let errRef: Ref[Option[String], rowRc] = Ref.fresh(rowRc, None);
                        run {
                            let res = evaluate(inpVal);
                            Ref.put(Some(res), outRef)
                        } with handler Assert {
                            def assert(cond, msg, k) =
                                if (cond) k()
                                else {
                                    Ref.put(Some(RichString.toString(msg)), errRef);
                                    ()
                                }
                        };
                        (Ref.get(outRef), Ref.get(errRef))
                    };
                    let expStr = "${expectedOut}";
                    match rowOutcome {
                        case (Some(actualOut), None) =>
                            let ok = actualOut == expectedOut;
                            TableRowReport.TableRowReport({
                                inputs   = displayCells,
                                expected = expStr,
                                actual   = "${actualOut}",
                                passed   = ok
                            })
                        case (_, Some(errMsg)) =>
                            TableRowReport.TableRowReport({
                                inputs   = displayCells,
                                expected = expStr,
                                actual   = "Assertion failed: ${errMsg}",
                                passed   = false
                            })
                        case (None, None) =>
                            TableRowReport.TableRowReport({
                                inputs   = displayCells,
                                expected = expStr,
                                actual   = "No value returned",
                                passed   = false
                            })
                    }
                }, cases)
            } with handler SpecRecord {
                def recordStep(kind, label, passed, detail, facts, exchanges, k) = {
                    let st = StepReport.StepReport({ kind = kind, label = label, passed = passed, detail = detail, facts = facts, exchanges = exchanges });
                    Ref.transform(xs -> st :: xs, stepsRef);
                    k()
                }
                def recordFact(_, k) = k()
                def recordInvariant(name, passed, detail, k) = {
                    Ref.transform(xs -> (name, passed, detail) :: xs, invEventsRef);
                    k()
                }
                def setDescription(d, k) = { Ref.put(Some(d), descRef); k() }
                def addTag(t, k) = { Ref.transform(xs -> t :: xs, tagsRef); k() }
            };

            let tbl = TableReport.TableReport({
                inputHeaders = inputHeaders,
                outputHeader = outputHeader,
                rows         = rowReports
            });
            let failedRows = List.filter(r -> { let TableRowReport.TableRowReport(x) = r; not x#passed }, rowReports);
            let invReports = summarizeInvariantEvents(List.reverse(Ref.get(invEventsRef)));
            let failedInvs = List.filter(inv -> not invariantPassed(inv), invReports);
            let nonEmpty = not List.isEmpty(rowReports);
            let passed = nonEmpty and List.isEmpty(failedRows) and List.isEmpty(failedInvs);
            let failSummary = if (not nonEmpty)
                Some("Empty decision table: zero rows specified")
            else if (passed)
                None
            else {
                let rowMsgs = List.map(r -> {
                    let TableRowReport.TableRowReport(x) = r;
                    "(${String.intercalate(", ", x#inputs)}): expected '${x#expected}', got '${x#actual}'"
                }, failedRows);
                Some(String.intercalate(" | ", rowMsgs))
            };

            JourneyReport.JourneyReport({
                feature        = feature,
                rule           = ruleOpt,
                title          = title,
                description    = Ref.get(descRef),
                tags           = List.distinct(List.reverse(Ref.get(tagsRef))),
                passed         = passed,
                facts          = Nil,
                table          = Some(tbl),
                transitions    = Nil,
                steps          = List.reverse(Ref.get(stepsRef)),
                invariants     = invReports,
                verifiedCount  = List.length(rowReports),
                failureSummary = failSummary
            })
        }

    // =========================================================================
    // 4. Explicit State Lifecycles (`Spec.transitions` + Native State SVG)
    // =========================================================================

    pub def allowed(fromState: st, command: cmd, nextState: st): (st, cmd, TransitionOutcome[st]) =
        (fromState, command, TransitionOutcome.Transitioned(nextState))

    pub def forbidden(fromState: st, command: cmd, reason: String): (st, cmd, TransitionOutcome[st]) =
        (fromState, command, TransitionOutcome.Rejected(reason))

    ///
    /// Verifies an explicit state-lifecycle matrix (`State × Command -> Transitioned(NextState) | Rejected(Reason)`),
    /// validating both legal transitions and forbidden transitions and rendering a native SVG state diagram.
    ///
    pub def transitions(
        feature: String,
        title: String,
        cases: List[(st, cmd, TransitionOutcome[st])],
        evaluate: (st, cmd) -> TransitionOutcome[st] \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) with Eq[st], ToString[st], ToString[cmd] =
        transitionsInternal(feature, None, title, cases, evaluate)

    pub def transitionsUnder(
        feature: String,
        rule: String,
        title: String,
        cases: List[(st, cmd, TransitionOutcome[st])],
        evaluate: (st, cmd) -> TransitionOutcome[st] \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) with Eq[st], ToString[st], ToString[cmd] =
        transitionsInternal(feature, Some(rule), title, cases, evaluate)

    def transitionsInternal(
        feature: String,
        ruleOpt: Option[String],
        title: String,
        cases: List[(st, cmd, TransitionOutcome[st])],
        evaluate: (st, cmd) -> TransitionOutcome[st] \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) with Eq[st], ToString[st], ToString[cmd] =
        region rc {
            let stepsRef: Ref[List[StepReport], rc] = Ref.fresh(rc, Nil);
            let invEventsRef: Ref[List[(String, Bool, Option[String])], rc] = Ref.fresh(rc, Nil);
            let descRef: Ref[Option[String], rc] = Ref.fresh(rc, None);
            let tagsRef: Ref[List[String], rc] = Ref.fresh(rc, "lifecycle" :: Nil);

            let trRows = run {
                List.map(match (fromSt, cmd, expOut) -> {
                    let rowOutcome: (Option[TransitionOutcome[st]], Option[String]) = region rowRc {
                        let outRef: Ref[Option[TransitionOutcome[st]], rowRc] = Ref.fresh(rowRc, None);
                        let errRef: Ref[Option[String], rowRc] = Ref.fresh(rowRc, None);
                        run {
                            let res = evaluate(fromSt, cmd);
                            Ref.put(Some(res), outRef)
                        } with handler Assert {
                            def assert(cond, msg, k) =
                                if (cond) k()
                                else {
                                    Ref.put(Some(RichString.toString(msg)), errRef);
                                    ()
                                }
                        };
                        (Ref.get(outRef), Ref.get(errRef))
                    };
                    let (isAllow, nextStOpt) = match expOut {
                        case TransitionOutcome.Transitioned(ns) => (true, Some("${ns}"))
                        case TransitionOutcome.Rejected(_)      => (false, None)
                    };
                    let expStr = "${expOut}";
                    match rowOutcome {
                        case (Some(actOut), None) =>
                            let ok = matchTransitionOutcome(expOut, actOut);
                            TransitionRowReport.TransitionRowReport({
                                fromState = "${fromSt}",
                                command   = "${cmd}",
                                expected  = expStr,
                                actual    = "${actOut}",
                                nextState = nextStOpt,
                                isAllowed = isAllow,
                                passed    = ok
                            })
                        case (_, Some(errMsg)) =>
                            TransitionRowReport.TransitionRowReport({
                                fromState = "${fromSt}",
                                command   = "${cmd}",
                                expected  = expStr,
                                actual    = "Assertion failed: ${errMsg}",
                                nextState = nextStOpt,
                                isAllowed = isAllow,
                                passed    = false
                            })
                        case (None, None) =>
                            TransitionRowReport.TransitionRowReport({
                                fromState = "${fromSt}",
                                command   = "${cmd}",
                                expected  = expStr,
                                actual    = "No outcome",
                                nextState = nextStOpt,
                                isAllowed = isAllow,
                                passed    = false
                            })
                    }
                }, cases)
            } with handler SpecRecord {
                def recordStep(kind, label, passed, detail, facts, exchanges, k) = {
                    let st = StepReport.StepReport({ kind = kind, label = label, passed = passed, detail = detail, facts = facts, exchanges = exchanges });
                    Ref.transform(xs -> st :: xs, stepsRef);
                    k()
                }
                def recordFact(_, k) = k()
                def recordInvariant(name, passed, detail, k) = {
                    Ref.transform(xs -> (name, passed, detail) :: xs, invEventsRef);
                    k()
                }
                def setDescription(d, k) = { Ref.put(Some(d), descRef); k() }
                def addTag(t, k) = { Ref.transform(xs -> t :: xs, tagsRef); k() }
            };

            let failedRows = List.filter(r -> { let TransitionRowReport.TransitionRowReport(x) = r; not x#passed }, trRows);
            let invReports = summarizeInvariantEvents(List.reverse(Ref.get(invEventsRef)));
            let failedInvs = List.filter(inv -> not invariantPassed(inv), invReports);
            let nonEmpty = not List.isEmpty(trRows);
            let passed = nonEmpty and List.isEmpty(failedRows) and List.isEmpty(failedInvs);
            let failSummary = if (not nonEmpty)
                Some("Empty state lifecycle: zero transitions specified")
            else if (passed)
                None
            else {
                let msgs = List.map(r -> {
                    let TransitionRowReport.TransitionRowReport(x) = r;
                    "${x#fromState} + ${x#command}: expected '${x#expected}', got '${x#actual}'"
                }, failedRows);
                Some(String.intercalate(" | ", msgs))
            };

            JourneyReport.JourneyReport({
                feature        = feature,
                rule           = ruleOpt,
                title          = title,
                description    = Ref.get(descRef),
                tags           = List.distinct(List.reverse(Ref.get(tagsRef))),
                passed         = passed,
                facts          = Nil,
                table          = None,
                transitions    = trRows,
                steps          = List.reverse(Ref.get(stepsRef)),
                invariants     = invReports,
                verifiedCount  = List.length(trRows),
                failureSummary = failSummary
            })
        }

    def matchTransitionOutcome(exp: TransitionOutcome[st], act: TransitionOutcome[st]): Bool with Eq[st] =
        match (exp, act) {
            case (TransitionOutcome.Transitioned(s1), TransitionOutcome.Transitioned(s2)) =>
                s1 == s2
            case (TransitionOutcome.Rejected(expReason), TransitionOutcome.Rejected(actReason)) =>
                if (String.isEmpty(String.trim(expReason))) true
                else String.contains({substr = String.toLowerCase(expReason)}, String.toLowerCase(actReason))
            case _ =>
                false
        }

    ///
    /// Renders a Mermaid `stateDiagram-v2` source string from verified `TransitionRowReport`s.
    ///
    pub def transitionsToMermaid(rows: List[TransitionRowReport]): String = region rc {
        let sb = StringBuilder.empty(rc);
        StringBuilder.appendLine("stateDiagram-v2", sb);
        List.forEach(r -> {
            let TransitionRowReport.TransitionRowReport(x) = r;
            match (x#isAllowed, x#nextState) {
                case (true, Some(ns)) =>
                    StringBuilder.appendLine("    ${sanitizeMermaidId(x#fromState)} --> ${sanitizeMermaidId(ns)} : ${x#command}", sb)
                case _ => ()
            }
        }, rows);
        StringBuilder.toString(sb)
    }

    def sanitizeMermaidId(s: String): String =
        String.replace({src = " "}, {dst = "_"}, String.replace({src = "-"}, {dst = "_"}, s))

    ///
    /// Renders a clean, minimal Paper & Ink SVG state-lifecycle diagram showing distinct reachable states
    /// and allowed transitions (rejected transitions are listed cleanly in the table below, keeping the diagram uncluttered).
    ///
    pub def transitionsToSvg(rows: List[TransitionRowReport]): String = region rc {
        let allowedRows = List.filter(r -> { let TransitionRowReport.TransitionRowReport(x) = r; x#isAllowed }, rows);
        let sourceRows = if (List.isEmpty(allowedRows)) rows else allowedRows;
        let states = sourceRows
            |> List.flatMap(r -> {
                let TransitionRowReport.TransitionRowReport(x) = r;
                match x#nextState {
                    case Some(ns) => x#fromState :: ns :: Nil
                    case None     => x#fromState :: Nil
                }
            })
            |> List.distinct;

        let nStates = List.length(states);
        if (nStates == 0) ""
        else {
            let boxW = 128;
            let boxH = 34;
            let gapX = 74;
            let padX = 24;
            let width = Int32.max(420, padX * 2 + nStates * boxW + Int32.max(0, nStates - 1) * gapX);
            let hasSelfLoop = List.exists(r -> {
                let TransitionRowReport.TransitionRowReport(x) = r;
                Option.getWithDefault(x#fromState, x#nextState) == x#fromState
            }, allowedRows);
            let boxY = if (hasSelfLoop) 52 else 28;
            let hasBackArc = List.exists(r -> {
                let TransitionRowReport.TransitionRowReport(x) = r;
                let target = Option.getWithDefault(x#fromState, x#nextState);
                List.indexOf(target, states) < List.indexOf(x#fromState, states)
            }, allowedRows);
            let height = boxY + boxH + (if (hasBackArc) 48 else 22);

            let statePositions = List.zipWithIndex(states)
                |> List.map(match (i, st) -> (st, padX + i * (boxW + gapX)))
                |> List.toMap;

            let sb = StringBuilder.empty(rc);
            StringBuilder.appendString(
                "<svg xmlns=\"http://www.w3.org/2000/svg\" class=\"seq-svg state-svg\" style=\"max-width:${width}px\" viewBox=\"0 0 ${width} ${height}\">",
                sb
            );
            StringBuilder.appendString(
                "<defs>" +
                "<marker id=\"st-arr\" viewBox=\"0 0 10 10\" refX=\"9\" refY=\"5\" markerWidth=\"5.5\" markerHeight=\"5.5\" orient=\"auto-start-reverse\">" +
                "<path d=\"M 0 1.5 L 9 5 L 0 8.5 z\" fill=\"currentColor\"/></marker>" +
                "</defs>",
                sb
            );

            List.forEach(st -> {
                let x = Map.getWithDefault(st, padX, statePositions);
                let cx = x + (boxW / 2);
                StringBuilder.appendString(
                    "<rect x=\"${x}\" y=\"${boxY}\" width=\"${boxW}\" height=\"${boxH}\" rx=\"3\" fill=\"var(--bg)\" stroke=\"var(--border-strong)\" stroke-width=\"1.25\"/>" +
                    "<text x=\"${cx}\" y=\"${boxY + 21}\" text-anchor=\"middle\" font-size=\"12\" font-weight=\"500\" fill=\"currentColor\">${escapeXml(st)}</text>",
                    sb
                )
            }, states);

            List.forEach(match (idx, r) -> {
                let TransitionRowReport.TransitionRowReport(x) = r;
                let targetSt = Option.getWithDefault(x#fromState, x#nextState);
                let x1Box = Map.getWithDefault(x#fromState, padX, statePositions);
                let x2Box = Map.getWithDefault(targetSt, padX, statePositions);
                let strokeCol = if (x#passed) "var(--muted)" else "var(--fail)";
                if (x1Box == x2Box) {
                    let cx = x1Box + (boxW / 2);
                    let topY = boxY - 22;
                    StringBuilder.appendString(
                        "<path d=\"M ${cx - 16} ${boxY} C ${cx - 22} ${topY}, ${cx + 22} ${topY}, ${cx + 16} ${boxY}\" fill=\"none\" stroke=\"${strokeCol}\" stroke-width=\"1.15\" marker-end=\"url(#st-arr)\"/>" +
                        "<text x=\"${cx}\" y=\"${topY - 2}\" text-anchor=\"middle\" font-size=\"10.5\" fill=\"var(--muted)\">${escapeXml(x#command)}</text>",
                        sb
                    )
                } else if (x1Box < x2Box) {
                    let startX = x1Box + boxW;
                    let endX = x2Box;
                    let midX = (startX + endX) / 2;
                    if (endX - startX <= gapX + 4) {
                        let yLine = boxY + (boxH / 2);
                        StringBuilder.appendString(
                            "<line x1=\"${startX}\" y1=\"${yLine}\" x2=\"${endX - 2}\" y2=\"${yLine}\" stroke=\"${strokeCol}\" stroke-width=\"1.15\" marker-end=\"url(#st-arr)\"/>" +
                            "<text x=\"${midX}\" y=\"${yLine - 6}\" text-anchor=\"middle\" font-size=\"10.5\" fill=\"var(--muted)\">${escapeXml(x#command)}</text>",
                            sb
                        )
                    } else {
                        let c1 = x1Box + (boxW / 2) + 10;
                        let c2 = x2Box + (boxW / 2) - 10;
                        let arcY = Int32.max(12, boxY - 24 - (idx * 6));
                        StringBuilder.appendString(
                            "<path d=\"M ${c1} ${boxY} Q ${(c1 + c2) / 2} ${arcY} ${c2} ${boxY - 2}\" fill=\"none\" stroke=\"${strokeCol}\" stroke-width=\"1.15\" marker-end=\"url(#st-arr)\"/>" +
                            "<text x=\"${(c1 + c2) / 2}\" y=\"${arcY + 2}\" text-anchor=\"middle\" font-size=\"10.5\" fill=\"var(--muted)\">${escapeXml(x#command)}</text>",
                            sb
                        )
                    }
                } else {
                    let c1 = x1Box + (boxW / 2) - 10;
                    let c2 = x2Box + (boxW / 2) + 10;
                    let arcY = boxY + boxH + 24;
                    StringBuilder.appendString(
                        "<path d=\"M ${c1} ${boxY + boxH} Q ${(c1 + c2) / 2} ${arcY} ${c2} ${boxY + boxH + 2}\" fill=\"none\" stroke=\"${strokeCol}\" stroke-width=\"1.15\" marker-end=\"url(#st-arr)\"/>" +
                        "<text x=\"${(c1 + c2) / 2}\" y=\"${arcY + 4}\" text-anchor=\"middle\" font-size=\"10.5\" fill=\"var(--muted)\">${escapeXml(x#command)}</text>",
                        sb
                    )
                }
            }, List.zipWithIndex(allowedRows));

            StringBuilder.appendString("</svg>", sb);
            StringBuilder.toString(sb)
        }
    }

    def escapeXml(s: String): String =
        s
            |> String.replace({src = "&"}, {dst = "&amp;"})
            |> String.replace({src = "<"}, {dst = "&lt;"})
            |> String.replace({src = ">"}, {dst = "&gt;"})
            |> String.replace({src = "\""}, {dst = "&quot;"})

    // =========================================================================
    // 5. Narrative E2E Journeys (`Spec.journey` / `Spec.captureJourney`)
    // =========================================================================

    pub def journey(
        feature: String,
        title: String,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord) =
        journeyInternal(feature, None, title, false, body)

    pub def journeyUnder(
        feature: String,
        rule: String,
        title: String,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord) =
        journeyInternal(feature, Some(rule), title, false, body)

    def journeyInternal(
        feature: String,
        ruleOpt: Option[String],
        title: String,
        requireFacts: Bool,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord) =
        region rc {
            let stepsRef: Ref[List[StepReport], rc] = Ref.fresh(rc, Nil);
            let clauseFactsRef: Ref[List[Fact], rc] = Ref.fresh(rc, Nil);
            let invEventsRef: Ref[List[(String, Bool, Option[String])], rc] = Ref.fresh(rc, Nil);
            let descRef: Ref[Option[String], rc] = Ref.fresh(rc, None);
            let tagsRef: Ref[List[String], rc] = Ref.fresh(rc, Nil);

            let _ = run {
                body()
            } with handler SpecRecord {
                def recordStep(kind, label, passed, detail, facts, exchanges, k) = {
                    let st = StepReport.StepReport({
                        kind      = kind,
                        label     = label,
                        passed    = passed,
                        detail    = detail,
                        facts     = facts,
                        exchanges = exchanges
                    });
                    Ref.transform(xs -> st :: xs, stepsRef);
                    k()
                }
                def recordFact(f, k) = {
                    Ref.transform(xs -> f :: xs, clauseFactsRef);
                    k()
                }
                def recordInvariant(name, passed, detail, k) = {
                    Ref.transform(xs -> (name, passed, detail) :: xs, invEventsRef);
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

            let invReports = summarizeInvariantEvents(List.reverse(Ref.get(invEventsRef)));
            buildJourneyReport(
                feature,
                ruleOpt,
                title,
                Ref.get(descRef),
                List.reverse(Ref.get(tagsRef)),
                List.reverse(Ref.get(clauseFactsRef)),
                List.reverse(Ref.get(stepsRef)),
                invReports,
                requireFacts
            )
        }

    pub def captureJourney(
        feature: String,
        title: String,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) =
        captureJourneyInternal(feature, None, title, false, body)

    pub def captureJourneyUnder(
        feature: String,
        rule: String,
        title: String,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) =
        captureJourneyInternal(feature, Some(rule), title, false, body)

    def captureJourneyInternal(
        feature: String,
        ruleOpt: Option[String],
        title: String,
        requireFacts: Bool,
        body: Unit -> Unit \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) =
        region rc {
            let stepsRef: Ref[List[StepReport], rc] = Ref.fresh(rc, Nil);
            let clauseFactsRef: Ref[List[Fact], rc] = Ref.fresh(rc, Nil);
            let invEventsRef: Ref[List[(String, Bool, Option[String])], rc] = Ref.fresh(rc, Nil);
            let descRef: Ref[Option[String], rc] = Ref.fresh(rc, None);
            let tagsRef: Ref[List[String], rc] = Ref.fresh(rc, Nil);
            let failMsgRef: Ref[Option[String], rc] = Ref.fresh(rc, None);

            let _ = run {
                run {
                    body()
                } with handler Assert {
                    def assert(cond, msg, k) =
                        if (cond) k()
                        else {
                            Ref.put(Some(RichString.toString(msg)), failMsgRef);
                            ()
                        }
                }
            } with handler SpecRecord {
                def recordStep(kind, label, passed, detail, facts, exchanges, k) = {
                    let st = StepReport.StepReport({
                        kind      = kind,
                        label     = label,
                        passed    = passed,
                        detail    = detail,
                        facts     = facts,
                        exchanges = exchanges
                    });
                    Ref.transform(xs -> st :: xs, stepsRef);
                    k()
                }
                def recordFact(f, k) = {
                    Ref.transform(xs -> f :: xs, clauseFactsRef);
                    k()
                }
                def recordInvariant(name, passed, detail, k) = {
                    Ref.transform(xs -> (name, passed, detail) :: xs, invEventsRef);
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
            let clauseFacts = List.reverse(Ref.get(clauseFactsRef));
            let hasFailedFact = List.exists(f -> not factPassed(f), clauseFacts) or
                List.exists(s -> { let StepReport.StepReport(sr) = s; List.exists(f -> not factPassed(f), sr#facts) }, recordedSteps);
            let finalSteps = match Ref.get(failMsgRef) {
                case None => recordedSteps
                case Some(errMsg) =>
                    if (hasFailedFact) recordedSteps
                    else {
                        let failStep = StepReport.StepReport({
                            kind      = StepKind.Then,
                            label     = "Assertion failed",
                            passed    = false,
                            detail    = Some(errMsg),
                            facts     = Nil,
                            exchanges = Nil
                        });
                        List.append(recordedSteps, failStep :: Nil)
                    }
            };
            let invReports = summarizeInvariantEvents(List.reverse(Ref.get(invEventsRef)));
            buildJourneyReport(
                feature,
                ruleOpt,
                title,
                Ref.get(descRef),
                List.reverse(Ref.get(tagsRef)),
                clauseFacts,
                finalSteps,
                invReports,
                requireFacts
            )
        }

    def buildJourneyReport(
        feature: String,
        ruleOpt: Option[String],
        title: String,
        descOpt: Option[String],
        tags: List[String],
        clauseFacts: List[Fact],
        steps: List[StepReport],
        invariants: List[InvariantReport],
        requireFacts: Bool
    ): JourneyReport = {
        let stepFacts = List.flatMap(s -> { let StepReport.StepReport(x) = s; x#facts }, steps);
        let allFacts = List.append(clauseFacts, stepFacts);
        let failedFacts = List.filter(f -> not factPassed(f), allFacts);
        let failedSteps = List.filter(s -> { let StepReport.StepReport(x) = s; not x#passed }, steps);
        let failedInvs = List.filter(inv -> not invariantPassed(inv), invariants);
        let missingRequiredFacts = requireFacts and List.isEmpty(allFacts);

        let passed =
            (not missingRequiredFacts) and
            List.isEmpty(failedFacts) and
            List.isEmpty(failedSteps) and
            List.isEmpty(failedInvs);

        let failureSummary = if (passed) None
        else if (missingRequiredFacts and List.isEmpty(failedSteps) and List.isEmpty(failedInvs))
            Some("Unverified specification: zero expectations (Spec.expect*) were recorded")
        else {
            let factMsgs = List.map(f -> {
                let Fact.Fact(x) = f;
                "${x#label}: expected '${x#expected}', got '${x#actual}'"
            }, failedFacts);
            let stepMsgs = List.map(s -> {
                let StepReport.StepReport(x) = s;
                match x#detail {
                    case Some(d) => "${x#label}: ${d}"
                    case None    => x#label
                }
            }, failedSteps);
            let invMsgs = List.map(inv -> {
                let InvariantReport.InvariantReport(x) = inv;
                match x#failureDetail {
                    case Some(d) => "Invariant '${x#name}': ${d}"
                    case None    => "Invariant '${x#name}' violated"
                }
            }, failedInvs);
            Some(String.intercalate(" | ", List.append(factMsgs, List.append(stepMsgs, invMsgs))))
        };

        let verifiedCount = Int32.max(List.length(allFacts), List.length(steps));
        JourneyReport.JourneyReport({
            feature        = feature,
            rule           = ruleOpt,
            title          = title,
            description    = descOpt,
            tags           = List.distinct(tags),
            passed         = passed,
            facts          = clauseFacts,
            table          = None,
            transitions    = Nil,
            steps          = steps,
            invariants     = invariants,
            verifiedCount  = verifiedCount,
            failureSummary = failureSummary
        })
    }

    // =========================================================================
    // 6. Executable Domain Invariants (`Spec.invariant` + `Spec.withInvariants`)
    // =========================================================================

    pub def invariant(name: String, checkFn: Unit -> Unit \ ef): Invariant[ef] =
        Invariant.Invariant(name, checkFn)

    ///
    /// Runs `body` while automatically verifying every executable `Invariant` in `invs`
    /// after each recorded step AND upon completion of `body` (zero extra effect variables!).
    ///
    pub def withInvariants(
        invs: List[Invariant[ef1]],
        body: Unit -> a \ ef2
    ): a \ (ef1 + ef2 + {SpecRecord, Assert}) = region rc {
        let stepCheckedRef = Ref.fresh(rc, false);
        let result = run {
            body()
        } with handler SpecRecord {
            def recordStep(kind, label, passed, detail, facts, exchanges, k) = {
                SpecRecord.recordStep(kind, label, passed, detail, facts, exchanges);
                Ref.put(true, stepCheckedRef);
                if (passed) verifyInvariantList(label, invs) else ();
                k()
            }
            def recordFact(f, k) = {
                SpecRecord.recordFact(f);
                k()
            }
            def recordInvariant(name, ok, det, k) = {
                SpecRecord.recordInvariant(name, ok, det);
                k()
            }
            def setDescription(d, k) = {
                SpecRecord.setDescription(d);
                k()
            }
            def addTag(t, k) = {
                SpecRecord.addTag(t);
                k()
            }
        };
        if (not Ref.get(stepCheckedRef))
            verifyInvariantList("clause postcondition", invs)
        else ();
        result
    }

    pub def checkInvariants(contextLabel: String, invs: List[Invariant[ef]]): Unit \ ef + {SpecRecord, Assert} =
        verifyInvariantList(contextLabel, invs)

    def verifyInvariantList(stepLabel: String, invs: List[Invariant[ef]]): Unit \ ef + {SpecRecord, Assert} =
        List.forEach(inv -> {
            let Invariant.Invariant(name, fn) = inv;
            match captureAssertFailure(fn) {
                case None =>
                    SpecRecord.recordInvariant(name, true, None)
                case Some(errMsg) =>
                    let fullMsg = "after '${stepLabel}': ${errMsg}";
                    SpecRecord.recordInvariant(name, false, Some(fullMsg));
                    Assert.fail("Invariant '${name}' violated ${fullMsg}")
            }
        }, invs)

    def captureAssertFailure(fn: Unit -> Unit \ ef): Option[String] \ (ef - Assert) =
        region rc {
            let failedRef: Ref[Option[String], rc] = Ref.fresh(rc, None);
            run {
                fn()
            } with handler Assert {
                def assert(cond, msg, k) =
                    if (cond) k()
                    else {
                        Ref.put(Some(RichString.toString(msg)), failedRef);
                        ()
                    }
            };
            Ref.get(failedRef)
        }

    // =========================================================================
    // 7. Generative Boundary & Stateful Model-Based Property Specs
    // =========================================================================

    pub def fuzzContracts(
        cfg: FuzzConfig,
        app: App[ef],
        cr: ContractRouter[efCr]
    ): JourneyReport \ (ef - SpecRecord - Assert) =
        captureJourneyUnder(
            "Boundary & Generative Contracts",
            "Every endpoint enforces auth guards, rejects invalid inputs, and satisfies its output Codec across generated payloads",
            "Generative fuzzing & negative boundary verification across all declared endpoints",
            () -> {
                tag("fuzz");
                tag("contracts");
                region rc {
                    let sess = TestSession.make(rc) |> TestSession.withRecording(true);
                    let summary = ContractRouter.fuzzWith(
                        cfg,
                        req -> TestSession.send(req, app, sess),
                        cr
                    );
                    let allExchanges = TestSession.drainExchanges(sess);
                    // Preserve 1 representative exchange per distinct (method, path, status) for 100% accurate branch coverage!
                    let distinctExchanges = dedupExchangesByOutcome(allExchanges);
                    let passed = ContractRouter.fuzzPassed(summary);
                    let f1 = Fact.Fact({
                        label    = "Auth guard checks",
                        expected = "${ContractRouter.fuzzAuthChecks(summary)} protected endpoint(s) reject anonymous callers",
                        actual   = "${ContractRouter.fuzzAuthChecks(summary)} verified",
                        passed   = passed
                    });
                    let f2 = Fact.Fact({
                        label    = "Negative boundary payloads",
                        expected = "${ContractRouter.fuzzNegativeChecks(summary)} invalid payloads rejected with 400/422",
                        actual   = "${ContractRouter.fuzzNegativeChecks(summary)} verified",
                        passed   = passed
                    });
                    let f3 = Fact.Fact({
                        label    = "Generated valid payloads",
                        expected = "${ContractRouter.fuzzValidSamples(summary)} samples (< 500 & match output Codec)",
                        actual   = if (passed) "${ContractRouter.fuzzValidSamples(summary)} verified" else String.intercalate("; ", ContractRouter.fuzzFailures(summary)),
                        passed   = passed
                    });
                    let detail = "${ContractRouter.fuzzTotalRequests(summary)} requests across ${ContractRouter.fuzzEndpointsChecked(summary)} endpoint(s)";
                    SpecRecord.recordStep(
                        StepKind.When,
                        "Fuzzed ${ContractRouter.fuzzEndpointsChecked(summary)} endpoint contract(s)",
                        passed,
                        Some(detail),
                        f1 :: f2 :: f3 :: Nil,
                        distinctExchanges
                    );
                    if (passed) ()
                    else Assert.fail(String.intercalate("; ", ContractRouter.fuzzFailures(summary)))
                }
            }
        )

    def dedupExchangesByOutcome(exs: List[HttpExchange]): List[HttpExchange] = {
        def loop(rem: List[HttpExchange], seen: Set[String], acc: List[HttpExchange]): List[HttpExchange] =
            match rem {
                case Nil => List.reverse(acc)
                case ex :: rest =>
                    let key = "${TestSession.exchangeMethod(ex)} ${TestSession.exchangePath(ex)} ${TestSession.exchangeStatus(ex)}";
                    if (Set.memberOf(key, seen))
                        loop(rest, seen, acc)
                    else
                        loop(rest, Set.insert(key, seen), ex :: acc)
            };
        loop(exs, Set.empty(), Nil)
    }

    pub def runModelSteps(
        runSeed: Int64,
        steps: Int32,
        initialModel: m,
        genAction: (Int64, m) -> act,
        applyAction: (act, m) -> m \ ef
    ): List[String] \ ef + Assert with ToString[act] = {
        let total = Int32.max(0, steps);
        def loop(idx: Int32, model: m, traceRev: List[String]): List[String] \ ef + Assert =
            if (idx >= total)
                List.reverse(traceRev)
            else {
                let stepSeed = Codec.mixSeed(runSeed, Int32.toInt64(idx + 1));
                let act = genAction(stepSeed, model);
                let actName = "${act}";
                let nextTraceRev = actName :: traceRev;
                let stepOutcome: (Option[m], Option[String]) = region rc {
                    let nextModelRef: Ref[Option[m], rc] = Ref.fresh(rc, None);
                    let errRef: Ref[Option[String], rc] = Ref.fresh(rc, None);
                    run {
                        let nm = applyAction(act, model);
                        Ref.put(Some(nm), nextModelRef)
                    } with handler Assert {
                        def assert(cond, msg, k) =
                            if (cond) k()
                            else {
                                Ref.put(Some(RichString.toString(msg)), errRef);
                                ()
                            }
                    };
                    (Ref.get(nextModelRef), Ref.get(errRef))
                };
                match stepOutcome {
                    case (Some(nextModel), None) =>
                        loop(idx + 1, nextModel, nextTraceRev)
                    case (_, Some(errMsg)) =>
                        let traceStr = String.intercalate(" -> ", List.reverse(nextTraceRev));
                        Assert.fail("Transition #${idx + 1} (${actName}) failed after [${traceStr}]: ${errMsg}");
                        List.reverse(nextTraceRev)
                    case (None, None) =>
                        List.reverse(nextTraceRev)
                }
            };
        loop(0, initialModel, Nil)
    }

    pub def stateMachine(
        feature: String,
        title: String,
        seed: Int64,
        runs: Int32,
        stepsPerRun: Int32,
        executeRun: (Int32, Int64) -> List[String] \ ef
    ): JourneyReport \ (ef - SpecRecord - Assert) =
        captureJourneyUnder(
            feature,
            "Stateful model-based property specification (${runs} runs × ${stepsPerRun} transitions)",
            title,
            () -> {
                tag("property");
                tag("state-machine");
                let totalRuns = Int32.max(1, runs);
                let perRun = Int32.max(1, stepsPerRun);

                def runLoop(runIdx: Int32, sampleTraceOpt: Option[String]): Option[String] \ ef + {SpecRecord, Assert} =
                    if (runIdx > totalRuns)
                        sampleTraceOpt
                    else {
                        let runSeed = Codec.mixSeed(seed, Int32.toInt64(runIdx * 977));
                        let outcome: (List[String], Option[String]) = region rc {
                            let traceRef: Ref[List[String], rc] = Ref.fresh(rc, Nil);
                            let errRef: Ref[Option[String], rc] = Ref.fresh(rc, None);
                            run {
                                let tr = executeRun(runIdx, runSeed);
                                Ref.put(tr, traceRef)
                            } with handler Assert {
                                def assert(cond, msg, k) =
                                    if (cond) k()
                                    else {
                                        Ref.put(Some(RichString.toString(msg)), errRef);
                                        ()
                                    }
                            };
                            (Ref.get(traceRef), Ref.get(errRef))
                        };
                        match outcome {
                            case (tr, None) =>
                                let nextSample = match sampleTraceOpt {
                                    case Some(s) => Some(s)
                                    case None    => Some(String.intercalate(" -> ", tr))
                                };
                                runLoop(runIdx + 1, nextSample)
                            case (_, Some(errMsg)) =>
                                Assert.fail("State machine failed on run #${runIdx}/${totalRuns} (masterSeed=${seed}): ${errMsg}");
                                sampleTraceOpt
                        }
                    };

                let sampleOpt = runLoop(1, None);
                let totalTransitions = totalRuns * perRun;
                let fact = Fact.Fact({
                    label    = "Model equivalence",
                    expected = "${totalRuns} runs × ${perRun} transitions (${totalTransitions} actions, seed=${seed})",
                    actual   = "${totalTransitions} transitions matched reference model",
                    passed   = true
                });
                let detail = match sampleOpt {
                    case Some(tr) if not String.isEmpty(tr) => Some("sample sequence: ${tr}")
                    case _                                  => None
                };
                SpecRecord.recordStep(
                    StepKind.Then,
                    "Verified ${totalTransitions} random stateful transitions against pure reference model",
                    true,
                    detail,
                    fact :: Nil,
                    Nil
                )
            }
        )

    // =========================================================================
    // 8. Step & Context Helpers (Capture Nested `Fact`s Automatically!)
    // =========================================================================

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
    ): a \ ef + {SpecRecord, r} = region stepRc {
        let stepFactsRef: Ref[List[Fact], stepRc] = Ref.fresh(stepRc, Nil);
        let _ = TestSession.withRecording(true, session);
        TestSession.clearExchanges(session);
        let result = run {
            body()
        } with handler SpecRecord {
            def recordStep(k2, l2, p2, d2, f2, e2, cont) = {
                SpecRecord.recordStep(k2, l2, p2, d2, f2, e2);
                cont()
            }
            def recordFact(f, cont) = {
                Ref.transform(xs -> f :: xs, stepFactsRef);
                cont()
            }
            def recordInvariant(n, ok, det, cont) = {
                SpecRecord.recordInvariant(n, ok, det);
                cont()
            }
            def setDescription(d, cont) = { SpecRecord.setDescription(d); cont() }
            def addTag(t, cont) = { SpecRecord.addTag(t); cont() }
        };
        let exs = TestSession.drainExchanges(session);
        let stepFacts = List.reverse(Ref.get(stepFactsRef));
        let stepOk = List.forAll(factPassed, stepFacts);
        let autoDetail = match detailOpt {
            case Some(d) => Some(d)
            case None => match List.last(exs) {
                case Some(lastEx) =>
                    Some("${TestSession.exchangeMethod(lastEx)} ${TestSession.exchangePath(lastEx)} -> HTTP ${TestSession.exchangeStatus(lastEx)}")
                case None => None
            }
        };
        SpecRecord.recordStep(kind, label, stepOk, autoDetail, stepFacts, exs);
        result
    }

    pub def check(label: String, body: Unit -> a \ ef): a \ ef + SpecRecord = region stepRc {
        let stepFactsRef: Ref[List[Fact], stepRc] = Ref.fresh(stepRc, Nil);
        let res = run {
            body()
        } with handler SpecRecord {
            def recordStep(k2, l2, p2, d2, f2, e2, cont) = {
                SpecRecord.recordStep(k2, l2, p2, d2, f2, e2);
                cont()
            }
            def recordFact(f, cont) = {
                Ref.transform(xs -> f :: xs, stepFactsRef);
                cont()
            }
            def recordInvariant(n, ok, det, cont) = {
                SpecRecord.recordInvariant(n, ok, det);
                cont()
            }
            def setDescription(d, cont) = { SpecRecord.setDescription(d); cont() }
            def addTag(t, cont) = { SpecRecord.addTag(t); cont() }
        };
        let stepFacts = List.reverse(Ref.get(stepFactsRef));
        let stepOk = List.forAll(factPassed, stepFacts);
        SpecRecord.recordStep(StepKind.Then, label, stepOk, None, stepFacts, Nil);
        res
    }

    pub def setup(label: String, body: Unit -> a \ ef): a \ ef + SpecRecord = {
        let res = body();
        SpecRecord.recordStep(StepKind.Given, label, true, None, Nil, Nil);
        res
    }

    pub def givenContext(label: String, value: String): Unit \ SpecRecord =
        SpecRecord.recordStep(StepKind.Given, "${label}: ${value}", true, None, Nil, Nil)

    pub def note(label: String): Unit \ SpecRecord =
        SpecRecord.recordStep(StepKind.Step, label, true, None, Nil, Nil)

    pub def describe(desc: String): Unit \ SpecRecord =
        SpecRecord.setDescription(desc)

    pub def tag(t: String): Unit \ SpecRecord =
        SpecRecord.addTag(t)

    // =========================================================================
    // 9. Report Assembly, Route + Status-Branch Coverage & Assertions
    // =========================================================================

    pub def report(title: String, version: String, journeys: List[JourneyReport]): SpecReport = {
        let totalJourneys = List.length(journeys);
        let passedJourneys = List.count(j -> { let JourneyReport.JourneyReport(x) = j; x#passed }, journeys);
        let failedJourneys = totalJourneys - passedJourneys;
        let allSteps = List.flatMap(j -> { let JourneyReport.JourneyReport(x) = j; x#steps }, journeys);
        let totalSteps = List.length(allSteps);
        let passedSteps = List.count(s -> { let StepReport.StepReport(x) = s; x#passed }, allSteps);
        let failedSteps = totalSteps - passedSteps;
        let totalChecks = List.foldLeft((acc, j) -> {
            let JourneyReport.JourneyReport(x) = j;
            acc + Int32.max(1, x#verifiedCount)
        }, 0, journeys);
        let mergedInvs = mergeInvariantReports(
            List.flatMap(j -> { let JourneyReport.JourneyReport(x) = j; x#invariants }, journeys)
        );
        SpecReport.SpecReport({
            title          = title,
            version        = version,
            description    = None,
            journeys       = journeys,
            invariants     = mergedInvs,
            coverage       = Nil,
            totalJourneys  = totalJourneys,
            passedJourneys = passedJourneys,
            failedJourneys = failedJourneys,
            totalSteps     = totalSteps,
            passedSteps    = passedSteps,
            failedSteps    = failedSteps,
            totalChecks    = totalChecks
        })
    }

    pub def withReportDescription(desc: String, r: SpecReport): SpecReport = {
        let SpecReport.SpecReport(x) = r;
        SpecReport.SpecReport({ description = Some(desc) | x })
    }

    ///
    /// Computes both **route coverage** AND **HTTP status-branch coverage** (matching recorded
    /// HTTP exchanges against each endpoint's declared success status and declared `ErrorSpec` statuses).
    ///
    pub def withRouteCoverage(endpoints: List[EndpointMeta], r: SpecReport): SpecReport = {
        let SpecReport.SpecReport(x) = r;
        let allExs = List.flatMap(journeyExchanges, x#journeys);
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

            let matchingStatuses = allExs
                |> List.filterMap(ex ->
                    if (Endpoint.matchesRequest(TestSession.exchangeMethod(ex), TestSession.exchangePath(ex), em))
                        Some(TestSession.exchangeStatus(ex))
                    else None
                )
                |> List.distinct
                |> List.sort;

            let primaryStatus = Status.code(Endpoint.metaResponseStatus(em));
            let errStatuses = List.map(es -> Status.code(Endpoint.errorStatus(es)), Endpoint.metaErrors(em));
            let expectedStatuses = (primaryStatus :: errStatuses) |> List.distinct |> List.sort;
            let missingStatuses = List.filter(code -> not List.memberOf(code, matchingStatuses), expectedStatuses);

            EndpointCoverage.EndpointCoverage({
                endpoint         = em,
                covered          = not List.isEmpty(matchingJourneys),
                journeys         = matchingJourneys,
                expectedStatuses = expectedStatuses,
                observedStatuses = matchingStatuses,
                missingStatuses  = missingStatuses
            })
        }, endpoints);
        SpecReport.SpecReport({ coverage = cov | x })
    }

    pub def withContractRouterCoverage(cr: ContractRouter[ef], r: SpecReport): SpecReport =
        withRouteCoverage(ContractRouter.endpoints(cr), r)

    pub def withRouterCoverage(router: Router[ef], r: SpecReport): SpecReport =
        withRouteCoverage(Router.endpoints(router), r)

    pub def isPassing(r: SpecReport): Bool = {
        let SpecReport.SpecReport(x) = r;
        x#failedJourneys == 0 and List.forAll(invariantPassed, x#invariants)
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

    ///
    /// Percentage of all declared `(Endpoint, Status)` contract outcomes (success + declared error statuses)
    /// that were observed across HTTP exchanges in `r`.
    ///
    pub def outcomeCoveragePercent(r: SpecReport): Int32 = {
        let SpecReport.SpecReport(x) = r;
        let totalDeclared = List.foldLeft((acc, c) -> {
            let EndpointCoverage.EndpointCoverage(y) = c;
            acc + List.length(y#expectedStatuses)
        }, 0, x#coverage);
        if (totalDeclared == 0) 100
        else {
            let totalVerified = List.foldLeft((acc, c) -> {
                let EndpointCoverage.EndpointCoverage(y) = c;
                acc + (List.length(y#expectedStatuses) - List.length(y#missingStatuses))
            }, 0, x#coverage);
            (totalVerified * 100) / totalDeclared
        }
    }

    pub def assertAll(r: SpecReport): Unit \ Assert = {
        let SpecReport.SpecReport(x) = r;
        if (isPassing(r))
            ()
        else {
            let failures = x#journeys
                |> List.filterMap(j -> {
                    let JourneyReport.JourneyReport(jr) = j;
                    if (jr#passed) None
                    else Some("  - [${jr#feature}] ${jr#title}: ${Option.getWithDefault("failed", jr#failureSummary)}")
                })
                |> String.intercalate("\n");
            Assert.fail("Spec '${x#title}' failed (${x#failedJourneys}/${x#totalJourneys} specifications failed):\n${failures}")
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

    ///
    /// Asserts that EVERY declared HTTP status branch (success + every declared `errorResponse`)
    /// on every endpoint in `r` was exercised and observed.
    ///
    pub def assertFullOutcomeCoverage(r: SpecReport): Unit \ Assert = {
        let SpecReport.SpecReport(x) = r;
        let missing = List.filterMap(c -> {
            let EndpointCoverage.EndpointCoverage(y) = c;
            if (List.isEmpty(y#missingStatuses)) None
            else {
                let codes = String.intercalate("/", List.map(n -> "${n}", y#missingStatuses));
                Some("${Endpoint.metaKey(y#endpoint)} [untested HTTP ${codes}]")
            }
        }, x#coverage);
        if (List.isEmpty(missing))
            ()
        else
            Assert.fail("Spec '${x#title}' has untested endpoint status branch(es): " + String.intercalate(", ", missing))
    }

    // =========================================================================
    // 10. Grouping & Introspection Accessors
    // =========================================================================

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

    pub def factLabel(f: Fact): String    = let Fact.Fact(x) = f; x#label
    pub def factExpected(f: Fact): String = let Fact.Fact(x) = f; x#expected
    pub def factActual(f: Fact): String   = let Fact.Fact(x) = f; x#actual
    pub def factPassed(f: Fact): Bool     = let Fact.Fact(x) = f; x#passed

    pub def journeyPassed(j: JourneyReport): Bool                          = let JourneyReport.JourneyReport(jr) = j; jr#passed
    pub def journeyFacts(j: JourneyReport): List[Fact]                     = let JourneyReport.JourneyReport(jr) = j; jr#facts
    pub def journeyTable(j: JourneyReport): Option[TableReport]            = let JourneyReport.JourneyReport(jr) = j; jr#table
    pub def journeyTransitions(j: JourneyReport): List[TransitionRowReport] = let JourneyReport.JourneyReport(jr) = j; jr#transitions
    pub def journeyInvariants(j: JourneyReport): List[InvariantReport]     = let JourneyReport.JourneyReport(jr) = j; jr#invariants
    pub def journeyVerifiedCount(j: JourneyReport): Int32                  = let JourneyReport.JourneyReport(jr) = j; jr#verifiedCount

    pub def journeyExchanges(j: JourneyReport): List[HttpExchange] = {
        let JourneyReport.JourneyReport(jr) = j;
        List.flatMap(s -> { let StepReport.StepReport(sr) = s; sr#exchanges }, jr#steps)
    }

    pub def invariantName(inv: InvariantReport): String                  = let InvariantReport.InvariantReport(x) = inv; x#name
    pub def invariantChecksRun(inv: InvariantReport): Int32              = let InvariantReport.InvariantReport(x) = inv; x#checksRun
    pub def invariantPassed(inv: InvariantReport): Bool                  = let InvariantReport.InvariantReport(x) = inv; x#passed
    pub def invariantFailureDetail(inv: InvariantReport): Option[String] = let InvariantReport.InvariantReport(x) = inv; x#failureDetail

    pub def reportTitle(r: SpecReport): String                     = let SpecReport.SpecReport(x) = r; x#title
    pub def reportVersion(r: SpecReport): String                   = let SpecReport.SpecReport(x) = r; x#version
    pub def reportDescription(r: SpecReport): Option[String]       = let SpecReport.SpecReport(x) = r; x#description
    pub def reportJourneys(r: SpecReport): List[JourneyReport]     = let SpecReport.SpecReport(x) = r; x#journeys
    pub def reportInvariants(r: SpecReport): List[InvariantReport] = let SpecReport.SpecReport(x) = r; x#invariants
    pub def reportCoverage(r: SpecReport): List[EndpointCoverage]  = let SpecReport.SpecReport(x) = r; x#coverage
    pub def reportTotalJourneys(r: SpecReport): Int32              = let SpecReport.SpecReport(x) = r; x#totalJourneys
    pub def reportPassedJourneys(r: SpecReport): Int32             = let SpecReport.SpecReport(x) = r; x#passedJourneys
    pub def reportFailedJourneys(r: SpecReport): Int32             = let SpecReport.SpecReport(x) = r; x#failedJourneys
    pub def reportTotalSteps(r: SpecReport): Int32                 = let SpecReport.SpecReport(x) = r; x#totalSteps
    pub def reportPassedSteps(r: SpecReport): Int32                = let SpecReport.SpecReport(x) = r; x#passedSteps
    pub def reportFailedSteps(r: SpecReport): Int32                = let SpecReport.SpecReport(x) = r; x#failedSteps
    pub def reportTotalChecks(r: SpecReport): Int32                = let SpecReport.SpecReport(x) = r; x#totalChecks

    pub def reportTotalInvariantChecks(r: SpecReport): Int32 =
        List.foldLeft((acc, inv) -> acc + invariantChecksRun(inv), 0, reportInvariants(r))

    def summarizeInvariantEvents(events: List[(String, Bool, Option[String])]): List[InvariantReport] = {
        let names = events |> List.map(match (n, _, _) -> n) |> List.distinct;
        List.map(n -> {
            let matching = List.filter(match (en, _, _) -> en == n, events);
            let total = List.length(matching);
            let firstFailure = List.findMap(match (_, ok, det) ->
                if (ok) None else Some(Option.getWithDefault("violated", det)),
                matching
            );
            InvariantReport.InvariantReport({
                name          = n,
                checksRun     = total,
                passed        = Option.isEmpty(firstFailure),
                failureDetail = firstFailure
            })
        }, names)
    }

    def mergeInvariantReports(reports: List[InvariantReport]): List[InvariantReport] = {
        let names = reports |> List.map(invariantName) |> List.distinct;
        List.map(n -> {
            let matching = List.filter(ir -> invariantName(ir) == n, reports);
            let checks = List.foldLeft((acc, ir) -> acc + invariantChecksRun(ir), 0, matching);
            let firstFailure = List.findMap(ir ->
                if (invariantPassed(ir)) None
                else Some(Option.getWithDefault("violated", invariantFailureDetail(ir))),
                matching
            );
            InvariantReport.InvariantReport({
                name          = n,
                checksRun     = checks,
                passed        = Option.isEmpty(firstFailure),
                failureDetail = firstFailure
            })
        }, names)
    }

    // =========================================================================
    // 11. Diffable Markdown (`SPEC.md`) & Machine-Readable JSON Exports
    // =========================================================================

    ///
    /// Writes a deterministic, PR-diffable Markdown specification (`SPEC.md`) to `filePath`.
    ///
    pub def writeMarkdown(filePath: String, r: SpecReport): Result[String, Unit] \ IO =
        try {
            let md = toMarkdown(r);
            let file = new File(filePath);
            let parent = file.getParentFile();
            if (not Object.isNull(parent)) {
                let _ = parent.mkdirs();
                ()
            } else ();
            let fos = new FileOutputStream(file);
            fos.write(md.getBytes(StandardCharsets.UTF_8));
            fos.close();
            Ok(())
        } catch {
            case ex: Exception => Err("Failed to write spec Markdown '${filePath}': ${ex.getMessage()}")
        }

    pub def toMarkdown(r: SpecReport): String = region rc {
        let SpecReport.SpecReport(x) = r;
        let sb = StringBuilder.empty(rc);
        let badge = if (isPassing(r)) "VERIFIED" else "FAILING";
        StringBuilder.appendLine("# ${x#title} (v${x#version}) — ${badge}", sb);
        StringBuilder.appendLine("", sb);
        match x#description {
            case Some(d) =>
                StringBuilder.appendLine(d, sb);
                StringBuilder.appendLine("", sb)
            case None => ()
        };
        let invChecks = reportTotalInvariantChecks(r);
        let invNote = if (invChecks > 0) " | **Invariant Checks:** ${invChecks}" else "";
        let covNote = if (List.isEmpty(x#coverage)) ""
                      else " | **Route Coverage:** ${coveragePercent(r)}% | **Status-Branch Coverage:** ${outcomeCoveragePercent(r)}%";
        StringBuilder.appendLine(
            "**Specifications:** ${x#passedJourneys}/${x#totalJourneys} passing | **Verified Checks:** ${x#totalChecks}${covNote}${invNote}",
            sb
        );
        StringBuilder.appendLine("", sb);

        if (not List.isEmpty(x#invariants)) {
            StringBuilder.appendLine("## Verified Domain Invariants", sb);
            StringBuilder.appendLine("", sb);
            List.forEach(inv -> {
                let InvariantReport.InvariantReport(ir) = inv;
                let mark = if (ir#passed) "VERIFIED" else "VIOLATED";
                let det = match ir#failureDetail {
                    case Some(d) => " — ${d}"
                    case None    => ""
                };
                StringBuilder.appendLine("- **[${mark} · ${ir#checksRun} checks]** ${ir#name}${det}", sb)
            }, x#invariants);
            StringBuilder.appendLine("", sb)
        } else ();

        List.forEach(f -> {
            let FeatureSummary.FeatureSummary(fs) = f;
            let fMark = if (fs#passed) "PASS" else "FAIL";
            StringBuilder.appendLine("## ${fs#title} [${fMark}]", sb);
            StringBuilder.appendLine("", sb);
            List.forEach(j -> {
                let JourneyReport.JourneyReport(jr) = j;
                let jMark = if (jr#passed) "PASS" else "FAIL";
                StringBuilder.appendLine("### ${jr#title} [${jMark}]", sb);
                match jr#rule {
                    case Some(rl) => StringBuilder.appendLine("> **Rule:** ${rl}", sb)
                    case None     => ()
                };
                match jr#description {
                    case Some(d) => StringBuilder.appendLine("${d}", sb)
                    case None    => ()
                };
                StringBuilder.appendLine("", sb);

                // 1. Decision Table
                match jr#table {
                    case None => ()
                    case Some(TableReport.TableReport(tbl)) =>
                        let allHeaders = List.append(tbl#inputHeaders, tbl#outputHeader :: "Status" :: Nil);
                        StringBuilder.appendLine("| " + String.intercalate(" | ", allHeaders) + " |", sb);
                        StringBuilder.appendLine("|" + String.intercalate("|", List.map(_ -> "---", allHeaders)) + "|", sb);
                        List.forEach(tr -> {
                            let TableRowReport.TableRowReport(row) = tr;
                            let outCell = if (row#passed) "`${row#actual}`"
                                          else "expected `${row#expected}`, got `${row#actual}`";
                            let stCell = if (row#passed) "✓" else "✕";
                            let cells = List.append(row#inputs, outCell :: stCell :: Nil);
                            StringBuilder.appendLine("| " + String.intercalate(" | ", cells) + " |", sb)
                        }, tbl#rows);
                        StringBuilder.appendLine("", sb)
                };

                // 2. State Lifecycle Matrix + Mermaid stateDiagram-v2
                if (not List.isEmpty(jr#transitions)) {
                    StringBuilder.appendLine("| State | Command | Policy | Outcome | Status |", sb);
                    StringBuilder.appendLine("|---|---|---|---|---|", sb);
                    List.forEach(tr -> {
                        let TransitionRowReport.TransitionRowReport(row) = tr;
                        let pol = if (row#isAllowed) "Allowed" else "Forbidden";
                        let outCell = if (row#passed) "`${row#actual}`"
                                      else "expected `${row#expected}`, got `${row#actual}`";
                        let stCell = if (row#passed) "✓" else "✕";
                        StringBuilder.appendLine("| `${row#fromState}` | `${row#command}` | ${pol} | ${outCell} | ${stCell} |", sb)
                    }, jr#transitions);
                    StringBuilder.appendLine("", sb);
                    StringBuilder.appendLine("```mermaid", sb);
                    StringBuilder.appendString(transitionsToMermaid(jr#transitions), sb);
                    StringBuilder.appendLine("```", sb);
                    StringBuilder.appendLine("", sb)
                } else ();

                // 3. Top-level Fact Sheet
                if (not List.isEmpty(jr#facts)) {
                    StringBuilder.appendLine("| Specification Fact | Expected | Observed | Status |", sb);
                    StringBuilder.appendLine("|---|---|---|---|", sb);
                    List.forEach(fc -> {
                        let Fact.Fact(fx) = fc;
                        let stCell = if (fx#passed) "✓" else "✕";
                        StringBuilder.appendLine("| ${fx#label} | `${fx#expected}` | `${fx#actual}` | ${stCell} |", sb)
                    }, jr#facts);
                    StringBuilder.appendLine("", sb)
                } else ();

                // 4. Steps (+ per-step Facts)
                if (not List.isEmpty(jr#steps)) {
                    List.forEach(s -> {
                        let StepReport.StepReport(sr) = s;
                        let sMark = if (sr#passed) "[x]" else "[ ]";
                        let det = match sr#detail {
                            case Some(d) => " _(${d})_"
                            case None    => ""
                        };
                        StringBuilder.appendLine("- ${sMark} **${sr#kind}** ${sr#label}${det}", sb);
                        List.forEach(fc -> {
                            let Fact.Fact(fx) = fc;
                            let factMark = if (fx#passed) "✓" else "✕";
                            StringBuilder.appendLine("  - ${factMark} **${fx#label}**: `${fx#actual}` _(expected `${fx#expected}`)_", sb)
                        }, sr#facts)
                    }, jr#steps);
                    let exs = journeyExchanges(j);
                    if (not List.isEmpty(exs)) {
                        StringBuilder.appendLine("", sb);
                        StringBuilder.appendLine("```mermaid", sb);
                        StringBuilder.appendString(TestSession.exchangesToMermaid(exs), sb);
                        StringBuilder.appendLine("```", sb)
                    } else ();
                    StringBuilder.appendLine("", sb)
                } else ()
            }, fs#journeys)
        }, groupByFeature(x#journeys));

        if (not List.isEmpty(x#coverage)) {
            StringBuilder.appendLine("## Endpoint & Status-Branch Coverage", sb);
            StringBuilder.appendLine("", sb);
            StringBuilder.appendLine("| Endpoint | Covered | Verified HTTP Statuses | Missing Branches |", sb);
            StringBuilder.appendLine("|---|---|---|---|", sb);
            List.forEach(c -> {
                let EndpointCoverage.EndpointCoverage(y) = c;
                let mark = if (y#covered) "Yes" else "**NO**";
                let obs = if (List.isEmpty(y#observedStatuses)) "—"
                          else String.intercalate(", ", List.map(n -> "`${n}`", y#observedStatuses));
                let miss = if (List.isEmpty(y#missingStatuses)) "—"
                           else String.intercalate(", ", List.map(n -> "**`${n}`**", y#missingStatuses));
                StringBuilder.appendLine("| `${Endpoint.metaKey(y#endpoint)}` | ${mark} | ${obs} | ${miss} |", sb)
            }, x#coverage);
            StringBuilder.appendLine("", sb)
        } else ();

        StringBuilder.toString(sb)
    }

    pub def toJson(r: SpecReport): Json = {
        let SpecReport.SpecReport(x) = r;
        let factToJson = fc -> {
            let Fact.Fact(fx) = fc;
            Json.obj(
                ("label",    Json.str(fx#label)) ::
                ("expected", Json.str(fx#expected)) ::
                ("actual",   Json.str(fx#actual)) ::
                ("passed",   Json.bool(fx#passed)) ::
                Nil
            )
        };
        let journeysJson = List.map(j -> {
            let JourneyReport.JourneyReport(jr) = j;
            let stepsJson = List.map(s -> {
                let StepReport.StepReport(sr) = s;
                let base =
                    ("kind",      Json.str("${sr#kind}")) ::
                    ("label",     Json.str(sr#label)) ::
                    ("passed",    Json.bool(sr#passed)) ::
                    ("facts",     Json.arr(List.map(factToJson, sr#facts))) ::
                    ("exchanges", Json.arr(List.map(TestSession.exchangeToJson, sr#exchanges))) ::
                    Nil;
                let withDet = match sr#detail {
                    case Some(d) => List.append(base, ("detail", Json.str(d)) :: Nil)
                    case None    => base
                };
                Json.obj(withDet)
            }, jr#steps);
            let tableJson = match jr#table {
                case None => Json.nullValue()
                case Some(TableReport.TableReport(tbl)) =>
                    Json.obj(
                        ("inputHeaders", Json.arr(List.map(Json.str, tbl#inputHeaders))) ::
                        ("outputHeader", Json.str(tbl#outputHeader)) ::
                        ("rows", Json.arr(List.map(tr -> {
                            let TableRowReport.TableRowReport(row) = tr;
                            Json.obj(
                                ("inputs",   Json.arr(List.map(Json.str, row#inputs))) ::
                                ("expected", Json.str(row#expected)) ::
                                ("actual",   Json.str(row#actual)) ::
                                ("passed",   Json.bool(row#passed)) ::
                                Nil
                            )
                        }, tbl#rows))) ::
                        Nil
                    )
            };
            let transitionsJson = List.map(tr -> {
                let TransitionRowReport.TransitionRowReport(row) = tr;
                Json.obj(
                    ("fromState", Json.str(row#fromState)) ::
                    ("command",   Json.str(row#command)) ::
                    ("expected",  Json.str(row#expected)) ::
                    ("actual",    Json.str(row#actual)) ::
                    ("isAllowed", Json.bool(row#isAllowed)) ::
                    ("passed",    Json.bool(row#passed)) ::
                    Nil
                )
            }, jr#transitions);

            Json.obj(
                ("feature",       Json.str(jr#feature)) ::
                ("title",         Json.str(jr#title)) ::
                ("passed",        Json.bool(jr#passed)) ::
                ("verifiedCount", Json.int(jr#verifiedCount)) ::
                ("tags",          Json.arr(List.map(Json.str, jr#tags))) ::
                ("facts",         Json.arr(List.map(factToJson, jr#facts))) ::
                ("table",         tableJson) ::
                ("transitions",   Json.arr(transitionsJson)) ::
                ("steps",         Json.arr(stepsJson)) ::
                Nil
            )
        }, x#journeys);

        let invsJson = List.map(inv -> {
            let InvariantReport.InvariantReport(ir) = inv;
            let base =
                ("name",      Json.str(ir#name)) ::
                ("checksRun", Json.int(ir#checksRun)) ::
                ("passed",    Json.bool(ir#passed)) ::
                Nil;
            let withFail = match ir#failureDetail {
                case Some(d) => List.append(base, ("failureDetail", Json.str(d)) :: Nil)
                case None    => base
            };
            Json.obj(withFail)
        }, x#invariants);

        let covJson = List.map(c -> {
            let EndpointCoverage.EndpointCoverage(y) = c;
            Json.obj(
                ("method",           Json.str("${Endpoint.metaMethod(y#endpoint)}")) ::
                ("pattern",          Json.str(Endpoint.metaPattern(y#endpoint))) ::
                ("covered",          Json.bool(y#covered)) ::
                ("expectedStatuses", Json.arr(List.map(Json.int, y#expectedStatuses))) ::
                ("observedStatuses", Json.arr(List.map(Json.int, y#observedStatuses))) ::
                ("missingStatuses",  Json.arr(List.map(Json.int, y#missingStatuses))) ::
                ("journeys",         Json.arr(List.map(Json.str, y#journeys))) ::
                Nil
            )
        }, x#coverage);

        Json.obj(
            ("title",                  Json.str(x#title)) ::
            ("version",                Json.str(x#version)) ::
            ("passed",                 Json.bool(isPassing(r))) ::
            ("totalJourneys",          Json.int(x#totalJourneys)) ::
            ("passedJourneys",         Json.int(x#passedJourneys)) ::
            ("failedJourneys",         Json.int(x#failedJourneys)) ::
            ("totalSteps",             Json.int(x#totalSteps)) ::
            ("passedSteps",            Json.int(x#passedSteps)) ::
            ("failedSteps",            Json.int(x#failedSteps)) ::
            ("totalChecks",            Json.int(x#totalChecks)) ::
            ("totalInvariantChecks",   Json.int(reportTotalInvariantChecks(r))) ::
            ("invariants",             Json.arr(invsJson)) ::
            ("coveragePercent",        Json.int(coveragePercent(r))) ::
            ("outcomeCoveragePercent", Json.int(outcomeCoveragePercent(r))) ::
            ("coverage",               Json.arr(covJson)) ::
            ("journeys",               Json.arr(journeysJson)) ::
            Nil
        )
    }

}
