pub mod Weft.SpecUi {
    use Weft.ContractRouter
    use Weft.Endpoint
    use Weft.Endpoint.EndpointMeta
    use Weft.HtmlDoc
    use Weft.Json
    use Weft.Method
    use Weft.OpenApi
    use Weft.Response
    use Weft.Router
    use Weft.Spec
    use Weft.Spec.EndpointCoverage
    use Weft.Spec.FeatureReport
    use Weft.Spec.RuleReport
    use Weft.Spec.ScenarioReport
    use Weft.Spec.SpecReport
    use Weft.Spec.StepKind
    use Weft.Spec.StepResult
    use Weft.SpecTrace
    use Weft.SpecTrace.TraceEvent
    use Weft.SpecUi
    use Weft.SpecUi.ReportSource
    use Weft.Url
    use Weft.View

    ///
    /// Editorial Monograph Specification UI (`Router[{}]`) rendered via `Weft.View`.
    ///
    /// Designed like a living technical publication (archival paper & ink, serif headings,
    /// numbered `§` specification clauses, 1px structural hairlines, zero SaaS card clutter),
    /// tailored for Product Managers, QAs, and Engineers alike:
    /// - Audience perspective tabs (`Product` / `QA` / `Engineering`)
    /// - Numbered behavioral scenarios with plain-English Given/When/Then clauses
    /// - Business Guarantees appendix derived from `Endpoint.invariant`
    /// - QA request/response evidence & API route coverage ledger
    /// - Native, causally-ordered SVG Sequence Diagrams + one-click Copy Mermaid
    /// - Direct links to Swagger UI / OpenAPI 3.1 for endpoint & schema reference
    ///
    pub enum SpecUi {
        case SpecUi({
            title        = String,
            version      = String,
            description  = Option[String],
            basePath     = String,
            endpoints    = List[EndpointMeta],
            reportSource = ReportSource
        })
    }

    ///
    /// How behavioral spec reports are supplied to `SpecUi`:
    /// - `NoReport`: Empty behavioral view (OpenAPI / Swagger still served)
    /// - `StaticReport`: Precomputed `SpecReport` snapshot
    /// - `LiveRunner`: Pure `Unit -> SpecReport` thunk re-executed in-memory on demand
    ///
    pub enum ReportSource {
        case NoReport
        case StaticReport(SpecReport)
        case LiveRunner(Unit -> SpecReport)
    }

    // --- Builders ---

    pub def make(title: String, version: String): SpecUi =
        SpecUi.SpecUi({
            title        = title,
            version      = version,
            description  = None,
            basePath     = "/_specs",
            endpoints    = Nil,
            reportSource = ReportSource.NoReport
        })

    pub def withDescription(desc: String, ui: SpecUi): SpecUi = {
        let SpecUi.SpecUi(r) = ui;
        SpecUi.SpecUi({ description = Some(desc) | r })
    }

    pub def withBasePath(basePath: String, ui: SpecUi): SpecUi = {
        let SpecUi.SpecUi(r) = ui;
        SpecUi.SpecUi({ basePath = normalizeBasePath(basePath) | r })
    }

    pub def withEndpoints(eps: List[EndpointMeta], ui: SpecUi): SpecUi = {
        let SpecUi.SpecUi(r) = ui;
        SpecUi.SpecUi({ endpoints = List.append(r#endpoints, eps) | r })
    }

    pub def withContractRouter(cr: ContractRouter[ef], ui: SpecUi): SpecUi =
        withEndpoints(ContractRouter.endpoints(cr), ui)

    pub def withReport(report: SpecReport, ui: SpecUi): SpecUi = {
        let SpecUi.SpecUi(r) = ui;
        SpecUi.SpecUi({ reportSource = ReportSource.StaticReport(report) | r })
    }

    pub def withLiveRunner(runner: Unit -> SpecReport, ui: SpecUi): SpecUi = {
        let SpecUi.SpecUi(r) = ui;
        SpecUi.SpecUi({ reportSource = ReportSource.LiveRunner(runner) | r })
    }

    // --- Router Mounting ---

    ///
    /// Returns a pure `Router[{}]` mounted at `basePath` (e.g. `"/_specs"`), ensuring
    /// internal links and route prefixes always stay in sync.
    ///
    pub def mountAt(basePath: String, ui: SpecUi): Router[{}] = {
        let normalized = normalizeBasePath(basePath);
        let configured = withBasePath(normalized, ui);
        Router.prefix(normalized, routes(configured))
    }

    ///
    /// Returns a relative pure `Router[{}]` serving:
    /// - `GET /`             — Editorial monograph specification UI (Product / QA / Engineering)
    /// - `GET /swagger`      — Interactive Swagger UI for endpoints & schemas
    /// - `GET /openapi.json` — Zero-drift OpenAPI 3.1 JSON
    /// - `GET /spec.md`      — Living Markdown + Mermaid specification export
    /// - `GET /report.json`  — Machine-readable `SpecReport` JSON
    ///
    pub def routes(ui: SpecUi): Router[{}] = {
        let SpecUi.SpecUi(r) = ui;
        let oaDoc = Endpoint.toOpenApi(r#title, r#version, r#endpoints);
        let oaJsonStr = Json.encode(OpenApi.toJson(oaDoc));
        let swaggerDoc = OpenApi.swaggerUiHtml(r#title, joinBase(r#basePath, "/openapi.json"));

        Router.empty()
            |> Router.get("/", () -> HtmlDoc.toResponse(renderMonographPage(ui)))
            |> Router.get("/openapi.json", () ->
                Response.jsonString(oaJsonStr)
                    |> Response.withHeader("Cache-Control", "no-cache")
            )
            |> Router.get("/swagger", () -> HtmlDoc.toResponse(swaggerDoc))
            |> Router.get("/report.json", () -> {
                let body = match evalReport(r#reportSource) {
                    case Some(rep) => Json.encode(Spec.toJson(rep))
                    case None      => Json.encode(Json.obj(("status", Json.str("no-behavioral-report")) :: Nil))
                };
                Response.jsonString(body) |> Response.withHeader("Cache-Control", "no-cache")
            })
            |> Router.get("/spec.md", () -> {
                let md = match evalReport(r#reportSource) {
                    case Some(rep) => Spec.toMarkdown(rep)
                    case None      => "# ${r#title} (v${r#version})\n\nNo behavioral spec report configured.\n"
                };
                Response.text(md)
                    |> Response.withHeader("Content-Type", "text/markdown; charset=utf-8")
                    |> Response.withHeader("Cache-Control", "no-cache")
            })
    }

    // --- Page Rendering ---

    def evalReport(src: ReportSource): Option[SpecReport] = match src {
        case ReportSource.NoReport        => None
        case ReportSource.StaticReport(r) => Some(r)
        case ReportSource.LiveRunner(f)   => Some(f())
    }

    def isLive(src: ReportSource): Bool = match src {
        case ReportSource.LiveRunner(_) => true
        case _                          => false
    }

    def collectInvariants(eps: List[EndpointMeta]): List[(String, String)] =
        List.flatMap(em -> {
            let ctx = Endpoint.metaSummary(em);
            List.map(inv -> (ctx, inv), Endpoint.metaInvariants(em))
        }, eps)

    def renderMonographPage(ui: SpecUi): HtmlDoc = {
        let SpecUi.SpecUi(r) = ui;
        let base = r#basePath;
        let repOpt = evalReport(r#reportSource);
        let features = match repOpt {
            case Some(rep) => Spec.reportFeatures(rep)
            case None      => Nil
        };
        let indexedFeatures = List.zipWithIndex(features);
        let invariants = collectInvariants(r#endpoints);
        let hasCov = match repOpt {
            case Some(rep) => not List.isEmpty(Spec.reportCoverage(rep))
            case None      => false
        };

        // Quiet left index column (book contents & colophon)
        let indexCol = View.aside(Vector#{
            View.cls("index-col"),
            View.div(Vector#{
                View.cls("index-sticky"),
                View.div(Vector#{
                    View.cls("colophon-mark"),
                    View.span(Vector#{ View.cls("weft-mark"), View.text("§") }),
                    View.span(Vector#{ View.text("WEFT SPECIFICATION") })
                }),

                View.when(not List.isEmpty(indexedFeatures), View.div(Vector#{
                    View.cls("index-group"),
                    View.div(Vector#{ View.cls("index-heading"), View.text("Contents") }),
                    View.nav(Vector#{
                        View.cls("index-nav"),
                        View.each(indexedFeatures, match (idx, f) -> {
                            let FeatureReport.FeatureReport(fr) = f;
                            let num = idx + 1;
                            let markCls = if (fr#passed) "idx-state idx-pass" else "idx-state idx-fail";
                            let markTxt = if (fr#passed) "·" else "!";
                            View.a(Vector#{
                                View.href("#sec-${num}"),
                                View.cls("idx-link"),
                                View.span(Vector#{ View.cls("idx-num"), View.text("§${num}") }),
                                View.span(Vector#{ View.cls("idx-title"), View.text(fr#title) }),
                                View.span(Vector#{ View.cls(markCls), View.text(markTxt) })
                            })
                        })
                    })
                })),

                View.when(not List.isEmpty(invariants) or hasCov, View.div(Vector#{
                    View.cls("index-group"),
                    View.div(Vector#{ View.cls("index-heading"), View.text("Appendices") }),
                    View.nav(Vector#{
                        View.cls("index-nav"),
                        View.when(not List.isEmpty(invariants), View.a(Vector#{
                            View.href("#business-rules"),
                            View.cls("idx-link"),
                            View.span(Vector#{ View.cls("idx-num"), View.text("A") }),
                            View.span(Vector#{ View.cls("idx-title"), View.text("Business Guarantees") })
                        })),
                        View.when(hasCov, View.a(Vector#{
                            View.href("#route-coverage"),
                            View.cls("idx-link only-qa-dev"),
                            View.span(Vector#{ View.cls("idx-num"), View.text("B") }),
                            View.span(Vector#{ View.cls("idx-title"), View.text("Route Coverage") })
                        }))
                    })
                })),

                View.div(Vector#{
                    View.cls("index-group index-exports"),
                    View.div(Vector#{ View.cls("index-heading"), View.text("Editions & API") }),
                    View.nav(Vector#{
                        View.cls("export-nav"),
                        exportItem(joinBase(base, "/swagger"),      "OpenAPI Reference ↗"),
                        exportItem(joinBase(base, "/spec.md"),      "Markdown Edition"),
                        exportItem(joinBase(base, "/openapi.json"), "openapi.json"),
                        exportItem(joinBase(base, "/report.json"),  "report.json")
                    })
                })
            })
        });

        // Editorial Masthead (no card, no box — typography + double rule)
        let statusStamp = match repOpt {
            case None => View.span(Vector#{ View.cls("stamp stamp-muted"), View.text("DRAFT") })
            case Some(rep) =>
                if (Spec.isPassing(rep))
                    View.span(Vector#{ View.cls("stamp stamp-pass"), View.text("VERIFIED") })
                else
                    View.span(Vector#{ View.cls("stamp stamp-fail"), View.text("FAILING") })
        };

        let masthead = View.header(Vector#{
            View.cls("masthead"),
            View.div(Vector#{
                View.cls("masthead-meta"),
                View.span(Vector#{ View.cls("edition"), View.text("EDITION v${r#version}") }),
                View.span(Vector#{ View.cls("meta-sep"), View.text("/") }),
                View.span(Vector#{ View.cls("edition"), View.text(if (isLive(r#reportSource)) "LIVE VERIFICATION" else "SNAPSHOT") }),
                View.div(Vector#{
                    View.cls("masthead-actions"),
                    View.button(Vector#{
                        View.id("btn-print"),
                        View.type_("button"),
                        View.cls("action-link"),
                        View.text("Print / PDF")
                    }),
                    View.when(isLive(r#reportSource), View.a(Vector#{
                        View.href(joinBase(base, "/")),
                        View.cls("action-link action-accent"),
                        View.text("Re-run ↻")
                    }))
                })
            }),
            View.div(Vector#{
                View.cls("masthead-title-row"),
                View.h1(Vector#{ View.cls("doc-title"), View.text(r#title) }),
                statusStamp
            }),
            View.whenSome(r#description, d -> View.p(Vector#{ View.cls("doc-lede"), View.text(d) }))
        });

        // Ruled Ledger Summary Strip (replaces SaaS KPI cards)
        let ledgerStrip = match repOpt {
            case None =>
                View.div(Vector#{
                    View.cls("ledger-strip"),
                    View.span(Vector#{ View.cls("muted"), View.text("No behavioral specification suite attached.") })
                })
            case Some(rep) =>
                let passed = Spec.reportPassedScenarios(rep);
                let total = Spec.reportTotalScenarios(rep);
                let stepsPassed = Spec.reportPassedSteps(rep);
                let stepsTotal = Spec.reportTotalSteps(rep);
                let cov = Spec.coveragePercent(rep);
                let modeLabel = if (isLive(r#reportSource)) "Live" else "Snapshot";
                View.div(Vector#{
                    View.cls("ledger-strip"),
                    ledgerCell("Scenarios", "${passed} / ${total}", "${passed}/${total} scenarios passing"),
                    ledgerCell("Assertions", "${stepsPassed} / ${stepsTotal}", "Verified clauses"),
                    View.when(hasCov, ledgerCell("Route Coverage", "${cov}%", "${cov}% route coverage")),
                    ledgerCell("Edition Mode", modeLabel, if (Spec.isPassing(rep)) "All checks green" else "${Spec.reportFailedScenarios(rep)} failing")
                })
        };

        // Editorial Control Bar: Perspective Tabs (underlined) + Filter + Hairline Search
        let controlBar = View.div(Vector#{
            View.cls("control-bar"),
            View.div(Vector#{
                View.cls("perspective-tabs"),
                View.role("tablist"),
                View.span(Vector#{ View.cls("control-label"), View.text("Read as") }),
                roleTab("product", "Product", "Plain-English acceptance criteria & guarantees"),
                roleTab("qa",      "QA",      "Verification checks, payloads & route coverage"),
                roleTab("dev",     "Engineering", "Sequence diagrams & algebraic effect traces")
            }),
            View.when(not List.isEmpty(indexedFeatures), View.div(Vector#{
                View.cls("filter-controls"),
                View.div(Vector#{
                    View.cls("filter-tabs"),
                    View.button(Vector#{ View.type_("button"), View.cls("flt-tab active"), View.data("filter", "all"),  View.text("All") }),
                    View.button(Vector#{ View.type_("button"), View.cls("flt-tab"),        View.data("filter", "pass"), View.text("Passing") }),
                    View.button(Vector#{ View.type_("button"), View.cls("flt-tab"),        View.data("filter", "fail"), View.text("Failing") })
                }),
                View.input(Vector#{
                    View.id("spec-search"),
                    View.type_("search"),
                    View.cls("line-search"),
                    View.placeholder("Filter clauses…"),
                    View.aria("label", "Filter specification clauses")
                })
            }))
        });

        let scenariosBody = match repOpt {
            case None =>
                View.div(Vector#{
                    View.cls("empty-note"),
                    View.pText("Attach a behavioral suite with SpecUi.withLiveRunner or SpecUi.withReport.")
                })
            case Some(_) if List.isEmpty(indexedFeatures) =>
                View.div(Vector#{
                    View.cls("empty-note"),
                    View.pText("No behavioral scenarios defined in this specification yet.")
                })
            case Some(_) =>
                View.each(indexedFeatures, match (idx, f) -> renderFeatureSection(idx + 1, f))
        };

        // Appendix A — Business Guarantees
        let guaranteesAppendix = View.when(
            not List.isEmpty(invariants),
            View.section(Vector#{
                View.id("business-rules"),
                View.cls("appendix"),
                View.div(Vector#{
                    View.cls("chapter-head"),
                    View.div(Vector#{
                        View.cls("chapter-title-wrap"),
                        View.span(Vector#{ View.cls("chapter-num"), View.text("Appendix A") }),
                        View.h2(Vector#{ View.cls("chapter-title"), View.text("Business Guarantees") })
                    })
                }),
                View.ol(Vector#{
                    View.cls("guarantee-ledger"),
                    View.each(List.zipWithIndex(invariants), match (idx, pair) -> {
                        let (ctx, inv) = pair;
                        let code = if (idx + 1 < 10) "G-0${idx + 1}" else "G-${idx + 1}";
                        View.li(Vector#{
                            View.cls("g-row"),
                            View.span(Vector#{ View.cls("g-code"), View.text(code) }),
                            View.div(Vector#{
                                View.cls("g-body"),
                                View.div(Vector#{ View.cls("g-text"), View.text(inv) }),
                                View.div(Vector#{ View.cls("g-ctx"), View.text(ctx) })
                            })
                        })
                    })
                })
            })
        );

        // Appendix B — Route Coverage Ledger (QA & Engineering views)
        let coverageAppendix = match repOpt {
            case Some(rep) if not List.isEmpty(Spec.reportCoverage(rep)) =>
                let covList = Spec.reportCoverage(rep);
                let covPct = Spec.coveragePercent(rep);
                let coveredCount = List.count(c -> { let EndpointCoverage.EndpointCoverage(x) = c; x#covered }, covList);
                let totalEps = List.length(covList);
                View.section(Vector#{
                    View.id("route-coverage"),
                    View.cls("appendix only-qa-dev"),
                    View.div(Vector#{
                        View.cls("chapter-head"),
                        View.div(Vector#{
                            View.cls("chapter-title-wrap"),
                            View.span(Vector#{ View.cls("chapter-num"), View.text("Appendix B") }),
                            View.h2(Vector#{ View.cls("chapter-title"), View.text("API Route Coverage") })
                        }),
                        View.span(Vector#{ View.cls("chapter-meta"), View.text("${coveredCount} of ${totalEps} routes (${covPct}%)") })
                    }),
                    View.div(Vector#{
                        View.cls("cov-bar-track"),
                        View.div(Vector#{
                            View.cls("cov-bar-fill"),
                            View.styleAttr("width:${covPct}%")
                        })
                    }),
                    View.div(Vector#{
                        View.cls("cov-ledger"),
                        View.each(covList, c -> {
                            let EndpointCoverage.EndpointCoverage(x) = c;
                            let scCount = List.length(x#scenarios);
                            let stCls = if (x#covered) "cov-state cov-ok" else "cov-state cov-miss";
                            let stTxt = if (x#covered) "covered · ${scCount}" else "uncovered";
                            View.div(Vector#{
                                View.cls("cov-row"),
                                View.span(Vector#{ View.cls("http-verb"), View.text("${Endpoint.metaMethod(x#endpoint)}") }),
                                View.code(Vector#{ View.cls("cov-path"), View.text(Endpoint.metaPattern(x#endpoint)) }),
                                View.span(Vector#{ View.cls("cov-summary"), View.text(Endpoint.metaSummary(x#endpoint)) }),
                                View.span(Vector#{ View.cls(stCls), View.text(stTxt) })
                            })
                        })
                    })
                })
            case _ => View.empty()
        };

        View.pageWithHead(
            "${r#title} — Specification",
            View.inlineStyle(monographCss()),
            View.div(Vector#{
                View.id("spec-root"),
                View.cls("monograph"),
                View.data("view", "qa"),
                indexCol,
                View.main_(Vector#{
                    View.cls("sheet"),
                    View.div(Vector#{
                        View.cls("sheet-inner"),
                        masthead,
                        ledgerStrip,
                        controlBar,
                        scenariosBody,
                        guaranteesAppendix,
                        coverageAppendix
                    })
                }),
                View.raw(monographScript())
            })
        )
    }

    def renderFeatureSection(secNum: Int32, f: FeatureReport): View = {
        let FeatureReport.FeatureReport(fr) = f;
        let indexedRules = List.zipWithIndex(fr#rules);
        View.section(Vector#{
            View.id("sec-${secNum}"),
            View.cls("chapter"),
            View.div(Vector#{
                View.cls("chapter-head"),
                View.div(Vector#{
                    View.cls("chapter-title-wrap"),
                    View.span(Vector#{ View.cls("chapter-num"), View.text("§ ${secNum}") }),
                    View.h2(Vector#{ View.cls("chapter-title"), View.text(fr#title) })
                }),
                View.span(Vector#{
                    View.cls(if (fr#passed) "chapter-stamp stamp-pass" else "chapter-stamp stamp-fail"),
                    View.text(if (fr#passed) "PASS" else "FAIL")
                })
            }),
            View.whenSome(fr#description, d -> View.p(Vector#{ View.cls("chapter-desc"), View.text(d) })),
            View.each(indexedRules, match (rIdx, ru) -> renderRuleBlock(secNum, rIdx + 1, ru))
        })
    }

    def renderRuleBlock(secNum: Int32, ruleNum: Int32, ru: RuleReport): View = {
        let RuleReport.RuleReport(rr) = ru;
        let isDefault = rr#title == "Default";
        let indexedScenarios = List.zipWithIndex(rr#scenarios);
        View.div(Vector#{
            View.cls("rule-block"),
            View.when(not isDefault, View.div(Vector#{
                View.cls("rule-head"),
                View.span(Vector#{ View.cls("rule-num"), View.text("${secNum}.${ruleNum}") }),
                View.h3(Vector#{ View.cls("rule-title"), View.text(rr#title) })
            })),
            View.whenSome(rr#description, d -> View.p(Vector#{ View.cls("rule-desc"), View.text(d) })),
            View.div(Vector#{
                View.cls("clauses"),
                View.each(indexedScenarios, match (sIdx, sc) -> {
                    let clauseId = if (isDefault) "${secNum}.${sIdx + 1}" else "${secNum}.${ruleNum}.${sIdx + 1}";
                    renderScenarioClause(clauseId, sc)
                })
            })
        })
    }

    def renderScenarioClause(clauseId: String, sc: ScenarioReport): View = {
        let ScenarioReport.ScenarioReport(sr) = sc;
        let stateVal = if (sr#passed) "pass" else "fail";
        let cls = if (sr#passed) "clause is-pass" else "clause is-fail";
        View.article(Vector#{
            View.cls(cls),
            View.data("status", stateVal),
            View.div(Vector#{
                View.cls("clause-head"),
                View.span(Vector#{ View.cls("clause-id"), View.text("§ ${clauseId}") }),
                View.h4(Vector#{ View.cls("clause-title"), View.text(sr#title) }),
                View.div(Vector#{
                    View.cls("clause-margin"),
                    View.each(sr#tags, t -> View.span(Vector#{ View.cls("margin-tag"), View.text("#${t}") })),
                    View.span(Vector#{
                        View.cls(if (sr#passed) "clause-status st-pass" else "clause-status st-fail"),
                        View.text(if (sr#passed) "✓ Verified" else "✕ Failed")
                    })
                })
            }),
            View.whenSome(sr#description, d -> View.p(Vector#{ View.cls("clause-desc"), View.text(d) })),
            View.ul(Vector#{
                View.cls("spec-lines"),
                View.each(sr#steps, renderSpecLine)
            }),
            View.when(not List.isEmpty(sr#trace), renderTraceDisclosure(sr#trace))
        })
    }

    def renderSpecLine(st: StepResult): View = {
        let StepResult.StepResult(x) = st;
        let rowCls = if (x#passed) "spec-line line-pass" else "spec-line line-fail";
        let kwCls = match x#kind {
            case StepKind.Given => "line-kw kw-given"
            case StepKind.When  => "line-kw kw-when"
            case StepKind.Then  => "line-kw kw-then"
        };
        let detailCls = if (x#passed) "line-note only-qa-dev" else "line-note note-fail";
        let mark = if (x#passed) "✓" else "✕";
        View.li(Vector#{
            View.cls(rowCls),
            View.span(Vector#{ View.cls("line-mark"), View.text(mark) }),
            View.span(Vector#{ View.cls(kwCls), View.text("${x#kind}") }),
            View.div(Vector#{
                View.cls("line-body"),
                View.span(Vector#{ View.cls("line-text"), View.text(x#label) }),
                View.whenSome(x#detail, d -> View.code(Vector#{ View.cls(detailCls), View.text(d) }))
            })
        })
    }

    def renderTraceDisclosure(events: List[TraceEvent]): View = {
        let reqCount = List.length(SpecTrace.httpExchanges(events));
        let effCount = List.length(SpecTrace.effectCalls(events));
        let mermaidSrc = SpecTrace.toMermaid(events);
        let svgDiagram = SpecTrace.toSvg(events);

        View.details(Vector#{
            View.cls("trace-block only-qa-dev"),
            View.summary(Vector#{
                View.cls("trace-toggle"),
                View.span(Vector#{ View.cls("toggle-arrow"), View.text("▸") }),
                View.span(Vector#{ View.text("Execution evidence & sequence") }),
                View.span(Vector#{ View.cls("trace-tally"), View.text("${reqCount} HTTP · ${effCount} effects") })
            }),
            View.div(Vector#{
                View.cls("trace-content"),

                // Native SVG Sequence Diagram (Engineering view)
                View.figure(Vector#{
                    View.cls("figure-diagram only-dev"),
                    View.div(Vector#{
                        View.cls("figure-bar"),
                        View.span(Vector#{ View.cls("figure-cap"), View.text("Sequence Flow") }),
                        View.button(Vector#{
                            View.type_("button"),
                            View.cls("copy-link"),
                            View.data("mermaid", mermaidSrc),
                            View.text("Copy Mermaid")
                        })
                    }),
                    View.div(Vector#{
                        View.cls("figure-canvas"),
                        View.raw(svgDiagram)
                    })
                }),

                // Causally ordered Request -> Effects -> Response evidence table
                View.ol(Vector#{
                    View.cls("ev-ledger"),
                    View.each(events, ev -> match ev {
                        case TraceEvent.HttpExchange(h) =>
                            let stCls = if (h#status >= 400) "ev-code code-fail" else "ev-code code-pass";
                            View.li(Vector#{
                                View.cls("ev-entry"),
                                View.div(Vector#{
                                    View.cls("ev-line"),
                                    View.span(Vector#{ View.cls("http-verb"), View.text("${h#method}") }),
                                    View.code(Vector#{ View.cls("ev-path"), View.text(h#path) }),
                                    View.span(Vector#{ View.cls(stCls), View.text("${h#status}") })
                                }),
                                View.when(not List.isEmpty(h#effects), View.ul(Vector#{
                                    View.cls("ev-sublist"),
                                    View.each(h#effects, match (dom, act, det) ->
                                        View.li(Vector#{
                                            View.cls("ev-subrow"),
                                            View.span(Vector#{ View.cls("eff-sym"), View.text("↳ ${dom}.${act}") }),
                                            View.code(Vector#{ View.cls("eff-arg"), View.text(det) })
                                        })
                                    )
                                })),
                                View.when(
                                    Option.nonEmpty(h#reqPreview) or Option.nonEmpty(h#resPreview),
                                    View.div(Vector#{
                                        View.cls("ev-io"),
                                        View.whenSome(h#reqPreview, reqP ->
                                            View.div(Vector#{
                                                View.cls("io-row"),
                                                View.span(Vector#{ View.cls("io-key"), View.text("Req") }),
                                                View.code(Vector#{ View.cls("io-val"), View.text(reqP) })
                                            })
                                        ),
                                        View.whenSome(h#resPreview, resP ->
                                            View.div(Vector#{
                                                View.cls("io-row"),
                                                View.span(Vector#{ View.cls("io-key"), View.text("Res") }),
                                                View.code(Vector#{ View.cls("io-val"), View.text(resP) })
                                            })
                                        )
                                    })
                                )
                            })
                        case TraceEvent.EffectCall(e) =>
                            View.li(Vector#{
                                View.cls("ev-entry"),
                                View.div(Vector#{
                                    View.cls("ev-subrow"),
                                    View.span(Vector#{ View.cls("eff-sym"), View.text("↳ ${e#domain}.${e#action}") }),
                                    View.code(Vector#{ View.cls("eff-arg"), View.text(e#detail) })
                                })
                            })
                    })
                })
            })
        })
    }

    def roleTab(roleId: String, labelText: String, hint: String): View =
        View.button(Vector#{
            View.type_("button"),
            View.cls("role-tab"),
            View.clsIf(roleId == "qa", "active"),
            View.data("role", roleId),
            View.titleAttr(hint),
            View.text(labelText)
        })

    def ledgerCell(labelText: String, bigVal: String, sub: String): View =
        View.div(Vector#{
            View.cls("ledger-cell"),
            View.div(Vector#{ View.cls("ledger-k"), View.text(labelText) }),
            View.div(Vector#{ View.cls("ledger-v"), View.text(bigVal) }),
            View.div(Vector#{ View.cls("ledger-s"), View.text(sub) })
        })

    def exportItem(url: String, labelText: String): View =
        View.a(Vector#{
            View.href(url),
            View.cls("exp-link"),
            View.text(labelText)
        })

    // --- Path, Script & Editorial CSS ---

    def normalizeBasePath(p: String): String = {
        let trimmed = String.trim(p);
        if (String.isEmpty(trimmed) or trimmed == "/") ""
        else {
            let withLead = if (String.startsWith({prefix = "/"}, trimmed)) trimmed else "/${trimmed}";
            if (String.endsWith({suffix = "/"}, withLead))
                String.sliceLeft({end = String.length(withLead) - 1}, withLead)
            else
                withLead
        }
    }

    def joinBase(base: String, sub: String): String =
        if (String.isEmpty(base)) sub
        else if (sub == "/") base
        else Url.joinPaths(base, sub)

    def monographScript(): String =
        "<script>(function(){" +
        "var root=document.getElementById('spec-root');" +
        "var roleBtns=[].slice.call(document.querySelectorAll('.role-tab'));" +
        "function setRole(role){" +
        "if(!root)return;" +
        "root.setAttribute('data-view',role);" +
        "roleBtns.forEach(function(b){b.classList.toggle('active',b.dataset.role===role);});" +
        "try{localStorage.setItem('weft_spec_view',role);}catch(e){}" +
        "}" +
        "try{var saved=localStorage.getItem('weft_spec_view');if(saved==='product'||saved==='qa'||saved==='dev')setRole(saved);}catch(e){}" +
        "roleBtns.forEach(function(b){b.addEventListener('click',function(){setRole(b.dataset.role);});});" +
        "var status='all',q='';" +
        "var clauses=[].slice.call(document.querySelectorAll('.clause'));" +
        "function apply(){" +
        "clauses.forEach(function(c){" +
        "var okS=(status==='all'||c.dataset.status===status);" +
        "var okQ=(!q||c.textContent.toLowerCase().indexOf(q)!==-1);" +
        "c.style.display=(okS&&okQ)?'':'none';" +
        "});" +
        "}" +
        "[].forEach.call(document.querySelectorAll('.flt-tab'),function(b){" +
        "b.addEventListener('click',function(){" +
        "[].forEach.call(document.querySelectorAll('.flt-tab'),function(x){x.classList.remove('active');});" +
        "b.classList.add('active');status=b.dataset.filter;apply();" +
        "});" +
        "});" +
        "var inp=document.getElementById('spec-search');" +
        "if(inp){inp.addEventListener('input',function(e){q=e.target.value.trim().toLowerCase();apply();});}" +
        "var printBtn=document.getElementById('btn-print');" +
        "if(printBtn){printBtn.addEventListener('click',function(){window.print();});}" +
        "[].forEach.call(document.querySelectorAll('.copy-link'),function(btn){" +
        "btn.addEventListener('click',function(){" +
        "var m=btn.getAttribute('data-mermaid');" +
        "if(navigator.clipboard&&m){navigator.clipboard.writeText(m);btn.textContent='Copied';setTimeout(function(){btn.textContent='Copy Mermaid';},1400);}" +
        "});" +
        "});" +
        "})();</script>"

    def monographCss(): String =
        // Archival Paper & Ink palette (zero SaaS neon, zero card shadows)
        ":root{" +
        "--bg:#f7f5f0;--surface:#f7f5f0;--paper-tint:#efece4;" +
        "--border:rgba(22,22,20,0.13);--border-strong:rgba(22,22,20,0.28);--rule-heavy:#161614;" +
        "--text:#161614;--text-2:#4c4943;--muted:#7a756c;" +
        "--accent:#b43a20;--pass:#1f6e43;--fail:#b43a20;" +
        "--font-serif:'Iowan Old Style','Charter','Palatino Linotype','Book Antiqua',Georgia,serif;" +
        "--font-sans:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;" +
        "--font-mono:'SF Mono','JetBrains Mono',ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;" +
        "}" +
        "@media(prefers-color-scheme:dark){:root{" +
        "--bg:#131311;--surface:#131311;--paper-tint:#1b1a17;" +
        "--border:rgba(236,233,225,0.12);--border-strong:rgba(236,233,225,0.26);--rule-heavy:#ece9e1;" +
        "--text:#ece9e1;--text-2:#b5b0a5;--muted:#858076;" +
        "--accent:#df6b4f;--pass:#58b683;--fail:#e06b54;" +
        "}}" +
        "*{box-sizing:border-box;}" +
        "html{scroll-behavior:smooth;}" +
        "body{margin:0;background:var(--bg);color:var(--text);font-family:var(--font-sans);font-size:15px;line-height:1.65;-webkit-font-smoothing:antialiased;}" +
        // Perspective visibility rules
        "[data-view='product'] .only-qa-dev{display:none !important;}" +
        "[data-view='product'] .only-dev{display:none !important;}" +
        "[data-view='qa'] .only-dev{display:none !important;}" +
        // Asymmetric Monograph Grid
        ".monograph{display:grid;grid-template-columns:236px minmax(0,1fr);max-width:1120px;margin:0 auto;min-height:100vh;}" +
        ".index-col{border-right:1px solid var(--border);padding:44px 24px 48px 28px;}" +
        ".index-sticky{position:sticky;top:40px;display:flex;flex-direction:column;gap:28px;}" +
        ".colophon-mark{display:flex;align-items:center;gap:8px;font-family:var(--font-mono);font-size:10.5px;letter-spacing:0.12em;color:var(--muted);}" +
        ".weft-mark{font-family:var(--font-serif);font-size:16px;color:var(--accent);font-weight:700;line-height:1;}" +
        ".index-group{display:flex;flex-direction:column;gap:8px;}" +
        ".index-heading{font-family:var(--font-mono);font-size:10px;letter-spacing:0.12em;text-transform:uppercase;color:var(--muted);padding-bottom:6px;border-bottom:1px solid var(--border);}" +
        ".index-nav,.export-nav{display:flex;flex-direction:column;gap:2px;}" +
        ".idx-link{display:grid;grid-template-columns:26px minmax(0,1fr) 12px;align-items:baseline;gap:6px;padding:5px 0;text-decoration:none;color:var(--text-2);font-size:13.5px;transition:color .12s;}" +
        ".idx-link:hover{color:var(--text);}" +
        ".idx-num{font-family:var(--font-mono);font-size:11px;color:var(--muted);}" +
        ".idx-title{overflow:hidden;text-overflow:ellipsis;white-space:nowrap;}" +
        ".idx-state{font-family:var(--font-mono);font-size:13px;font-weight:700;text-align:right;}" +
        ".idx-pass{color:var(--pass);}.idx-fail{color:var(--fail);}" +
        ".index-exports{margin-top:4px;}" +
        ".exp-link{padding:4px 0;text-decoration:none;color:var(--text-2);font-size:13px;transition:color .12s;}" +
        ".exp-link:hover{color:var(--accent);}" +
        // Main Reading Sheet
        ".sheet{min-width:0;}" +
        ".sheet-inner{max-width:760px;padding:44px 48px 96px 52px;}" +
        // Masthead
        ".masthead{padding-bottom:24px;border-bottom:2px solid var(--rule-heavy);}" +
        ".masthead-meta{display:flex;align-items:center;gap:8px;flex-wrap:wrap;margin-bottom:14px;font-family:var(--font-mono);font-size:11px;letter-spacing:0.08em;color:var(--muted);}" +
        ".meta-sep{opacity:0.45;}" +
        ".masthead-actions{margin-left:auto;display:flex;align-items:center;gap:14px;}" +
        ".action-link{appearance:none;background:none;border:none;padding:0;font-family:var(--font-mono);font-size:11px;letter-spacing:0.06em;text-transform:uppercase;color:var(--text-2);text-decoration:none;cursor:pointer;border-bottom:1px solid transparent;transition:color .12s,border-color .12s;}" +
        ".action-link:hover{color:var(--text);border-bottom-color:var(--border-strong);}" +
        ".action-accent{color:var(--accent);}" +
        ".action-accent:hover{color:var(--accent);border-bottom-color:var(--accent);}" +
        ".masthead-title-row{display:flex;justify-content:space-between;align-items:baseline;gap:16px;flex-wrap:wrap;}" +
        ".doc-title{margin:0;font-family:var(--font-serif);font-size:2.25rem;font-weight:600;letter-spacing:-0.025em;line-height:1.15;}" +
        ".stamp{font-family:var(--font-mono);font-size:11px;font-weight:700;letter-spacing:0.12em;padding:3px 9px;border:1.5px solid currentColor;}" +
        ".stamp-pass{color:var(--pass);}.stamp-fail{color:var(--fail);}.stamp-muted{color:var(--muted);}" +
        ".doc-lede{margin:12px 0 0;font-family:var(--font-serif);font-style:italic;font-size:1.05rem;color:var(--text-2);line-height:1.55;}" +
        // Ruled Ledger Strip (no cards)
        ".ledger-strip{display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));border-bottom:1px solid var(--border);margin-bottom:0;}" +
        ".ledger-cell{padding:16px 16px 16px 0;border-right:1px solid var(--border);}" +
        ".ledger-cell:not(:first-child){padding-left:18px;}" +
        ".ledger-cell:last-child{border-right:none;}" +
        ".ledger-k{font-family:var(--font-mono);font-size:10px;letter-spacing:0.1em;text-transform:uppercase;color:var(--muted);}" +
        ".ledger-v{font-family:var(--font-serif);font-size:1.45rem;font-weight:600;font-variant-numeric:tabular-nums;line-height:1.25;margin-top:2px;}" +
        ".ledger-s{font-size:12px;color:var(--muted);margin-top:1px;}" +
        // Control Bar (Editorial Underlined Tabs)
        ".control-bar{display:flex;justify-content:space-between;align-items:center;gap:16px;flex-wrap:wrap;padding:14px 0;border-bottom:1px solid var(--border);margin-bottom:36px;}" +
        ".perspective-tabs,.filter-controls,.filter-tabs{display:flex;align-items:center;gap:14px;flex-wrap:wrap;}" +
        ".control-label{font-family:var(--font-mono);font-size:10.5px;letter-spacing:0.08em;text-transform:uppercase;color:var(--muted);}" +
        ".role-tab,.flt-tab{appearance:none;background:none;border:none;border-bottom:2px solid transparent;padding:3px 0;font-family:inherit;font-size:13.5px;font-weight:500;color:var(--muted);cursor:pointer;transition:color .12s,border-color .12s;}" +
        ".role-tab:hover,.flt-tab:hover{color:var(--text);}" +
        ".role-tab.active{color:var(--text);font-weight:600;border-bottom-color:var(--accent);}" +
        ".flt-tab{font-size:12.5px;}" +
        ".flt-tab.active{color:var(--text);font-weight:600;border-bottom-color:var(--rule-heavy);}" +
        ".line-search{appearance:none;background:none;border:none;border-bottom:1px solid var(--border-strong);padding:3px 2px;width:165px;font-family:inherit;font-size:13px;color:var(--text);outline:none;transition:border-color .15s;}" +
        ".line-search:focus{border-bottom-color:var(--accent);}" +
        ".line-search::placeholder{color:var(--muted);font-style:italic;}" +
        // Chapters (Features)
        ".chapter,.appendix{margin-bottom:44px;}" +
        ".chapter-head{display:flex;justify-content:space-between;align-items:baseline;gap:12px;padding-bottom:10px;border-bottom:1.5px solid var(--rule-heavy);}" +
        ".chapter-title-wrap{display:flex;align-items:baseline;gap:12px;flex-wrap:wrap;}" +
        ".chapter-num{font-family:var(--font-mono);font-size:12px;font-weight:600;color:var(--accent);letter-spacing:0.04em;}" +
        ".chapter-title{margin:0;font-family:var(--font-serif);font-size:1.45rem;font-weight:600;letter-spacing:-0.015em;line-height:1.25;}" +
        ".chapter-stamp{font-family:var(--font-mono);font-size:10.5px;font-weight:700;letter-spacing:0.1em;}" +
        ".chapter-meta{font-family:var(--font-mono);font-size:11.5px;color:var(--muted);}" +
        ".chapter-desc{margin:10px 0 0;color:var(--text-2);font-size:14.5px;}" +
        // Rules
        ".rule-block{margin-top:26px;}" +
        ".rule-head{display:flex;align-items:baseline;gap:10px;margin-bottom:6px;}" +
        ".rule-num{font-family:var(--font-mono);font-size:11.5px;color:var(--muted);}" +
        ".rule-title{margin:0;font-family:var(--font-serif);font-style:italic;font-weight:600;font-size:1.05rem;color:var(--text-2);}" +
        ".rule-desc{margin:4px 0 10px;font-size:13.5px;color:var(--muted);}" +
        // Scenario Clauses (Zero Boxes, Hairline Editorial Typography)
        ".clauses{display:flex;flex-direction:column;}" +
        ".clause{padding:20px 0;border-bottom:1px solid var(--border);}" +
        ".clause:last-child{border-bottom:none;}" +
        ".clause.is-fail{padding-left:14px;border-left:2px solid var(--fail);}" +
        ".clause-head{display:grid;grid-template-columns:auto minmax(0,1fr) auto;align-items:baseline;gap:10px;}" +
        ".clause-id{font-family:var(--font-mono);font-size:11.5px;color:var(--muted);font-variant-numeric:tabular-nums;}" +
        ".clause-title{margin:0;font-size:15.5px;font-weight:650;letter-spacing:-0.01em;line-height:1.35;}" +
        ".clause-margin{display:flex;align-items:baseline;gap:10px;}" +
        ".margin-tag{font-family:var(--font-mono);font-size:11px;color:var(--muted);}" +
        ".clause-status{font-family:var(--font-mono);font-size:11px;font-weight:600;letter-spacing:0.03em;}" +
        ".st-pass{color:var(--pass);}.st-fail{color:var(--fail);}" +
        ".clause-desc{margin:6px 0 0;font-size:13.5px;color:var(--text-2);}" +
        // Given / When / Then Specification Lines
        ".spec-lines{list-style:none;margin:12px 0 0;padding:0;display:flex;flex-direction:column;gap:6px;}" +
        ".spec-line{display:grid;grid-template-columns:14px 48px minmax(0,1fr);align-items:baseline;gap:10px;font-size:14px;}" +
        ".line-mark{font-size:11px;font-weight:700;text-align:center;}" +
        ".line-pass .line-mark{color:var(--pass);}.line-fail .line-mark{color:var(--fail);}" +
        ".line-kw{font-family:var(--font-mono);font-size:11px;font-weight:600;text-transform:uppercase;letter-spacing:0.05em;}" +
        ".kw-given{color:var(--muted);}.kw-when{color:var(--accent);}.kw-then{color:var(--text-2);}" +
        ".line-fail .kw-then{color:var(--fail);}" +
        ".line-body{display:flex;align-items:baseline;gap:10px;flex-wrap:wrap;}" +
        ".line-text{color:var(--text);}" +
        ".line-note{font-family:var(--font-mono);font-size:11.5px;color:var(--muted);background:var(--paper-tint);padding:0 6px;border-radius:2px;}" +
        ".note-fail{color:var(--fail);}" +
        // Execution Trace & Native SVG Sequence Figure
        ".trace-block{margin-top:14px;}" +
        ".trace-toggle{display:inline-flex;align-items:center;gap:7px;cursor:pointer;list-style:none;font-family:var(--font-mono);font-size:11.5px;color:var(--muted);user-select:none;padding:2px 0;}" +
        ".trace-toggle::-webkit-details-marker{display:none;}" +
        ".trace-toggle:hover{color:var(--text);}" +
        ".trace-block[open] .toggle-arrow{transform:rotate(90deg);display:inline-block;}" +
        ".trace-tally{opacity:0.75;}" +
        ".trace-content{margin-top:14px;padding-left:16px;border-left:1px solid var(--border-strong);display:flex;flex-direction:column;gap:16px;}" +
        ".figure-diagram{margin:0;border:1px solid var(--border);background:var(--paper-tint);}" +
        ".figure-bar{display:flex;justify-content:space-between;align-items:center;padding:7px 12px;border-bottom:1px solid var(--border);}" +
        ".figure-cap{font-family:var(--font-mono);font-size:10.5px;letter-spacing:0.08em;text-transform:uppercase;color:var(--muted);}" +
        ".copy-link{appearance:none;background:none;border:none;padding:0;font-family:var(--font-mono);font-size:11px;color:var(--text-2);cursor:pointer;text-decoration:underline;text-underline-offset:3px;}" +
        ".copy-link:hover{color:var(--accent);}" +
        ".figure-canvas{padding:12px 10px 6px;overflow-x:auto;display:flex;justify-content:center;}" +
        ".seq-svg{width:100%;height:auto;display:block;font-family:var(--font-sans);}" +
        // Evidence Ledger
        ".ev-ledger{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:10px;}" +
        ".ev-entry{padding:10px 0;border-bottom:1px solid var(--border);display:flex;flex-direction:column;gap:6px;}" +
        ".ev-entry:last-child{border-bottom:none;padding-bottom:0;}" +
        ".ev-line{display:flex;align-items:baseline;gap:10px;flex-wrap:wrap;}" +
        ".http-verb{font-family:var(--font-mono);font-size:11px;font-weight:700;letter-spacing:0.05em;color:var(--accent);min-width:44px;}" +
        ".ev-path{font-family:var(--font-mono);font-size:12.5px;color:var(--text);}" +
        ".ev-code{font-family:var(--font-mono);font-size:11.5px;font-weight:600;margin-left:auto;}" +
        ".code-pass{color:var(--pass);}.code-fail{color:var(--fail);}" +
        ".ev-sublist{list-style:none;margin:2px 0 0 12px;padding:0;display:flex;flex-direction:column;gap:3px;}" +
        ".ev-subrow{display:flex;align-items:baseline;gap:10px;flex-wrap:wrap;font-family:var(--font-mono);font-size:12px;}" +
        ".eff-sym{color:var(--pass);font-weight:600;}" +
        ".eff-arg{color:var(--text-2);}" +
        ".ev-io{margin-top:4px;padding:8px 10px;background:var(--paper-tint);display:flex;flex-direction:column;gap:4px;}" +
        ".io-row{display:grid;grid-template-columns:34px minmax(0,1fr);gap:8px;align-items:baseline;}" +
        ".io-key{font-family:var(--font-mono);font-size:10.5px;text-transform:uppercase;color:var(--muted);}" +
        ".io-val{font-family:var(--font-mono);font-size:11.5px;color:var(--text-2);word-break:break-all;}" +
        // Appendix A — Guarantees Ledger
        ".guarantee-ledger{list-style:none;margin:0;padding:0;}" +
        ".g-row{display:grid;grid-template-columns:52px minmax(0,1fr);align-items:baseline;gap:12px;padding:12px 0;border-bottom:1px solid var(--border);}" +
        ".g-row:last-child{border-bottom:none;}" +
        ".g-code{font-family:var(--font-mono);font-size:11.5px;font-weight:600;color:var(--accent);}" +
        ".g-text{font-size:14.5px;color:var(--text);}" +
        ".g-ctx{font-size:12.5px;color:var(--muted);font-style:italic;font-family:var(--font-serif);margin-top:2px;}" +
        // Appendix B — Route Coverage Ledger
        ".cov-bar-track{height:3px;background:var(--border);margin:14px 0 10px;}" +
        ".cov-bar-fill{height:100%;background:var(--pass);}" +
        ".cov-ledger{display:flex;flex-direction:column;}" +
        ".cov-row{display:grid;grid-template-columns:54px minmax(140px,auto) minmax(0,1fr) auto;align-items:baseline;gap:12px;padding:9px 0;border-bottom:1px solid var(--border);font-size:13.5px;}" +
        ".cov-row:last-child{border-bottom:none;}" +
        ".cov-path{font-family:var(--font-mono);font-size:12.5px;color:var(--text);}" +
        ".cov-summary{color:var(--muted);font-size:13px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;}" +
        ".cov-state{font-family:var(--font-mono);font-size:11px;font-weight:600;}" +
        ".cov-ok{color:var(--pass);}.cov-miss{color:var(--fail);}" +
        ".empty-note{padding:28px 0;color:var(--muted);font-family:var(--font-serif);font-style:italic;}" +
        ".muted{color:var(--muted);}" +
        "@media(max-width:860px){.monograph{grid-template-columns:1fr;}.index-col{border-right:none;border-bottom:1px solid var(--border);padding:24px 20px;}.index-sticky{position:static;gap:18px;}.sheet-inner{padding:28px 20px 64px;}.cov-row{grid-template-columns:50px minmax(0,1fr) auto;}.cov-summary{display:none;}}" +
        "@media print{.index-col,.control-bar,.masthead-actions,.copy-link{display:none !important;}.monograph{display:block;max-width:none;}.sheet-inner{max-width:none;padding:0;}.clause{break-inside:avoid;}}"

}
