pub mod Weft.SpecUi {
    use Weft.ContractRouter
    use Weft.Endpoint
    use Weft.Endpoint.EndpointMeta
    use Weft.HtmlDoc
    use Weft.Json
    use Weft.OpenApi
    use Weft.Response
    use Weft.Router
    use Weft.Spec
    use Weft.Spec.EndpointCoverage
    use Weft.Spec.FeatureSummary
    use Weft.Spec.JourneyReport
    use Weft.Spec.SpecReport
    use Weft.Spec.StepKind
    use Weft.Spec.StepReport
    use Weft.SpecUi
    use Weft.SpecUi.ReportSource
    use Weft.TestSession
    use Weft.TestSession.HttpExchange
    use Weft.Url
    use Weft.View

    import java.io.File
    import java.io.FileOutputStream
    import java.lang.Exception
    import java.nio.charset.StandardCharsets

    ///
    /// Editorial Monograph Specification UI (`Router[{}]` + static HTML file exporter)
    /// rendered from real E2E test journeys (`Weft.Spec`) via `Weft.View`.
    ///
    /// Supports both:
    /// - Static HTML export (`SpecUi.writeHtml("build/spec-report.html", ui)`) for CI & stakeholder sharing
    /// - Mountable dev portal (`SpecUi.mountAt("/_specs", ui)`) with Swagger UI / OpenAPI 3.1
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

    // --- Static HTML Rendering & CI File Export ---

    ///
    /// Renders the complete, self-contained Editorial Monograph HTML document purely.
    ///
    pub def renderHtml(ui: SpecUi): HtmlDoc =
        renderMonographPage(ui, false)

    ///
    /// Writes a standalone, self-contained Editorial Monograph HTML file (e.g. `"build/spec-report.html"`)
    /// directly from `flix test` or CI so PMs, QAs, and engineers can open it without running a server.
    ///
    pub def writeHtml(filePath: String, ui: SpecUi): Result[String, Unit] \ IO =
        try {
            let html = HtmlDoc.toHtmlString(renderMonographPage(ui, true));
            let file = new File(filePath);
            let parent = file.getParentFile();
            if (not Object.isNull(parent)) {
                let _ = parent.mkdirs();
                ()
            } else ();
            let fos = new FileOutputStream(file);
            fos.write(html.getBytes(StandardCharsets.UTF_8));
            fos.close();
            Ok(())
        } catch {
            case ex: Exception => Err("Failed to write spec HTML '${filePath}': ${ex.getMessage()}")
        }

    // --- Router Mounting ---

    ///
    /// Returns a pure `Router[{}]` mounted at `basePath` (e.g. `"/_specs"`).
    ///
    pub def mountAt(basePath: String, ui: SpecUi): Router[{}] = {
        let normalized = normalizeBasePath(basePath);
        let configured = withBasePath(normalized, ui);
        Router.prefix(normalized, routes(configured))
    }

    ///
    /// Returns a relative pure `Router[{}]` serving:
    /// - `GET /`             — Editorial monograph specification UI
    /// - `GET /swagger`      — Interactive Swagger UI for endpoints & schemas
    /// - `GET /openapi.json` — Zero-drift OpenAPI 3.1 JSON
    /// - `GET /spec.md`      — Living Markdown specification export
    /// - `GET /report.json`  — Machine-readable `SpecReport` JSON
    ///
    pub def routes(ui: SpecUi): Router[{}] = {
        let SpecUi.SpecUi(r) = ui;
        let oaDoc = Endpoint.toOpenApi(r#title, r#version, r#endpoints);
        let oaJsonStr = Json.encode(OpenApi.toJson(oaDoc));
        let swaggerDoc = OpenApi.swaggerUiHtml(r#title, joinBase(r#basePath, "/openapi.json"));

        Router.empty()
            |> Router.get("/", () -> HtmlDoc.toResponse(renderMonographPage(ui, false)))
            |> Router.get("/openapi.json", () ->
                Response.jsonString(oaJsonStr)
                    |> Response.withHeader("Cache-Control", "no-cache")
            )
            |> Router.get("/swagger", () -> HtmlDoc.toResponse(swaggerDoc))
            |> Router.get("/report.json", () -> {
                let body = match evalReport(r#reportSource) {
                    case Some(rep) => Json.encode(Spec.toJson(rep))
                    case None      => Json.encode(Json.obj(("status", Json.str("no-e2e-report")) :: Nil))
                };
                Response.jsonString(body) |> Response.withHeader("Cache-Control", "no-cache")
            })
            |> Router.get("/spec.md", () -> {
                let md = match evalReport(r#reportSource) {
                    case Some(rep) => Spec.toMarkdown(rep)
                    case None      => "# ${r#title} (v${r#version})\n\nNo E2E spec report configured.\n"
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

    def featureCounts(f: FeatureSummary): (Int32, Int32) = {
        let FeatureSummary.FeatureSummary(fs) = f;
        let tot = List.length(fs#journeys);
        let fails = List.count(j -> { let JourneyReport.JourneyReport(x) = j; not x#passed }, fs#journeys);
        (tot, fails)
    }

    def collectAllTags(journeys: List[JourneyReport]): List[String] =
        journeys
            |> List.flatMap(j -> { let JourneyReport.JourneyReport(x) = j; x#tags })
            |> List.distinct

    def renderMonographPage(ui: SpecUi, standaloneFile: Bool): HtmlDoc = {
        let SpecUi.SpecUi(r) = ui;
        let base = r#basePath;
        let repOpt = evalReport(r#reportSource);
        let journeys = match repOpt {
            case Some(rep) => Spec.reportJourneys(rep)
            case None      => Nil
        };
        let features = Spec.groupByFeature(journeys);
        let indexedFeatures = List.zipWithIndex(features);
        let totalJourneys = match repOpt {
            case Some(rep) => Spec.reportTotalJourneys(rep)
            case None      => 0
        };
        let failedJourneys = match repOpt {
            case Some(rep) => Spec.reportFailedJourneys(rep)
            case None      => 0
        };
        let compactDefault = totalJourneys > 8;
        let allTags = collectAllTags(journeys);
        let invariants = collectInvariants(r#endpoints);
        let hasCov = match repOpt {
            case Some(rep) => not List.isEmpty(Spec.reportCoverage(rep))
            case None      => false
        };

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
                    View.div(Vector#{
                        View.cls("index-heading-row"),
                        View.span(Vector#{ View.cls("index-heading-txt"), View.text("Features (${List.length(indexedFeatures)})") })
                    }),
                    View.when(List.length(indexedFeatures) > 6, View.input(Vector#{
                        View.id("toc-filter"),
                        View.type_("search"),
                        View.cls("toc-search"),
                        View.placeholder("Jump to feature…"),
                        View.aria("label", "Filter features in table of contents")
                    })),
                    View.nav(Vector#{
                        View.cls("index-nav"),
                        View.button(Vector#{
                            View.type_("button"),
                            View.cls("idx-link idx-all active"),
                            View.data("scope", "all"),
                            View.span(Vector#{ View.cls("idx-num"), View.text("All") }),
                            View.span(Vector#{ View.cls("idx-title"), View.text("All Features") }),
                            View.span(Vector#{ View.cls("idx-count"), View.text("${totalJourneys}") })
                        }),
                        View.each(indexedFeatures, match (idx, f) -> {
                            let FeatureSummary.FeatureSummary(fs) = f;
                            let num = idx + 1;
                            let (fTot, fFail) = featureCounts(f);
                            let countCls = if (fFail > 0) "idx-count idx-fail" else "idx-count";
                            let countTxt = if (fFail > 0) "${fFail}!/${fTot}" else "${fTot}";
                            View.button(Vector#{
                                View.type_("button"),
                                View.cls("idx-link idx-feat"),
                                View.data("scope", "sec-${num}"),
                                View.data("feat-name", String.toLowerCase(fs#title)),
                                View.span(Vector#{ View.cls("idx-num"), View.text("§${num}") }),
                                View.span(Vector#{ View.cls("idx-title"), View.text(fs#title) }),
                                View.span(Vector#{ View.cls(countCls), View.text(countTxt) })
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
                            View.span(Vector#{ View.cls("idx-title"), View.text("Business Guarantees") }),
                            View.span(Vector#{ View.cls("idx-count"), View.text("${List.length(invariants)}") })
                        })),
                        View.when(hasCov, View.a(Vector#{
                            View.href("#route-coverage"),
                            View.cls("idx-link only-qa-dev"),
                            View.span(Vector#{ View.cls("idx-num"), View.text("B") }),
                            View.span(Vector#{ View.cls("idx-title"), View.text("Route Coverage") }),
                            View.span(Vector#{ View.cls("idx-count"), View.text("${List.length(r#endpoints)}") })
                        }))
                    })
                })),

                View.when(not standaloneFile, View.div(Vector#{
                    View.cls("index-group index-exports"),
                    View.div(Vector#{ View.cls("index-heading"), View.text("Editions & API") }),
                    View.nav(Vector#{
                        View.cls("export-nav"),
                        exportItem(joinBase(base, "/swagger"),      "OpenAPI Reference ↗"),
                        exportItem(joinBase(base, "/spec.md"),      "Markdown Edition"),
                        exportItem(joinBase(base, "/openapi.json"), "openapi.json"),
                        exportItem(joinBase(base, "/report.json"),  "report.json")
                    })
                }))
            })
        });

        let statusStamp = match repOpt {
            case None => View.span(Vector#{ View.cls("stamp stamp-muted"), View.text("DRAFT") })
            case Some(rep) =>
                if (Spec.isPassing(rep))
                    View.span(Vector#{ View.cls("stamp stamp-pass"), View.text("VERIFIED") })
                else
                    View.span(Vector#{ View.cls("stamp stamp-fail"), View.text("${failedJourneys} FAILING") })
        };

        let modeTag = if (standaloneFile) "E2E TEST REPORT"
                      else if (isLive(r#reportSource)) "LIVE VERIFICATION"
                      else "SNAPSHOT";

        let masthead = View.header(Vector#{
            View.cls("masthead"),
            View.div(Vector#{
                View.cls("masthead-meta"),
                View.span(Vector#{ View.cls("edition"), View.text("EDITION v${r#version}") }),
                View.span(Vector#{ View.cls("meta-sep"), View.text("/") }),
                View.span(Vector#{ View.cls("edition"), View.text(modeTag) }),
                View.div(Vector#{
                    View.cls("masthead-actions"),
                    View.button(Vector#{
                        View.id("btn-print"),
                        View.type_("button"),
                        View.cls("action-link"),
                        View.text("Print / PDF")
                    }),
                    View.when((not standaloneFile) and isLive(r#reportSource), View.a(Vector#{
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

        let ledgerStrip = match repOpt {
            case None =>
                View.div(Vector#{
                    View.cls("ledger-strip"),
                    View.span(Vector#{ View.cls("muted"), View.text("No E2E journeys recorded yet.") })
                })
            case Some(rep) =>
                let passed = Spec.reportPassedJourneys(rep);
                let total = Spec.reportTotalJourneys(rep);
                let stepsPassed = Spec.reportPassedSteps(rep);
                let stepsTotal = Spec.reportTotalSteps(rep);
                let cov = Spec.coveragePercent(rep);
                let modeLabel = if (standaloneFile) "Static Report"
                                else if (isLive(r#reportSource)) "Live"
                                else "Snapshot";
                View.div(Vector#{
                    View.cls("ledger-strip"),
                    ledgerCell("E2E Journeys", "${passed} / ${total}", "${passed}/${total} journeys passing"),
                    ledgerCell("Verified Steps", "${stepsPassed} / ${stepsTotal}", "Real test outcomes"),
                    View.when(hasCov, ledgerCell("Route Coverage", "${cov}%", "${cov}% route coverage")),
                    ledgerCell("Source", modeLabel, if (Spec.isPassing(rep)) "All tests passing" else "${failedJourneys} failing")
                })
        };

        let failureTriage = View.when(failedJourneys > 0, View.div(Vector#{
            View.cls("triage-banner"),
            View.span(Vector#{ View.text("${failedJourneys} journey(s) require attention.") }),
            View.button(Vector#{
                View.id("btn-jump-fail"),
                View.type_("button"),
                View.cls("triage-btn"),
                View.text("Show failing only →")
            })
        }));

        let failTabLabel = if (failedJourneys > 0) "Failing (${failedJourneys})" else "Failing";
        let controlBar = View.div(Vector#{
            View.cls("control-wrap"),
            View.div(Vector#{
                View.cls("control-bar"),
                View.div(Vector#{
                    View.cls("perspective-tabs"),
                    View.role("tablist"),
                    View.span(Vector#{ View.cls("control-label"), View.text("Read as") }),
                    roleTab("product", "Product", "Plain-English user journeys & guarantees"),
                    roleTab("qa",      "QA",      "Steps, HTTP payloads & route coverage"),
                    roleTab("dev",     "Engineering", "HTTP sequence diagrams & request logs")
                }),
                View.when(not List.isEmpty(indexedFeatures), View.div(Vector#{
                    View.cls("filter-controls"),
                    View.div(Vector#{
                        View.cls("filter-tabs"),
                        View.button(Vector#{ View.type_("button"), View.cls("flt-tab active"), View.data("filter", "all"),  View.text("All") }),
                        View.button(Vector#{ View.type_("button"), View.cls("flt-tab"),        View.data("filter", "pass"), View.text("Passing") }),
                        View.button(Vector#{ View.type_("button"), View.cls(if (failedJourneys > 0) "flt-tab flt-has-fail" else "flt-tab"), View.data("filter", "fail"), View.text(failTabLabel) })
                    }),
                    View.input(Vector#{
                        View.id("spec-search"),
                        View.type_("search"),
                        View.cls("line-search"),
                        View.placeholder("Search specs… (/)"),
                        View.aria("label", "Search specifications")
                    }),
                    View.button(Vector#{
                        View.id("btn-toggle-all"),
                        View.type_("button"),
                        View.cls("density-btn"),
                        View.data("expanded", if (compactDefault) "false" else "true"),
                        View.text(if (compactDefault) "Expand all" else "Collapse all")
                    })
                }))
            }),
            View.when(not List.isEmpty(allTags), View.div(Vector#{
                View.cls("tag-bar"),
                View.span(Vector#{ View.cls("control-label"), View.text("Tags") }),
                View.button(Vector#{ View.type_("button"), View.cls("tag-flt active"), View.data("tag", "all"), View.text("All") }),
                View.each(allTags, t ->
                    View.button(Vector#{ View.type_("button"), View.cls("tag-flt"), View.data("tag", t), View.text("#${t}") })
                )
            })),
            View.div(Vector#{
                View.id("filter-status"),
                View.cls("filter-status"),
                View.hidden(),
                View.span(Vector#{ View.id("filter-status-txt"), View.text("") }),
                View.button(Vector#{
                    View.id("btn-reset-filters"),
                    View.type_("button"),
                    View.cls("reset-btn"),
                    View.text("Reset filters")
                })
            })
        });

        let journeysBody = match repOpt {
            case None =>
                View.div(Vector#{
                    View.cls("empty-note"),
                    View.pText("Attach an E2E SpecReport via SpecUi.withReport or SpecUi.withLiveRunner.")
                })
            case Some(_) if List.isEmpty(indexedFeatures) =>
                View.div(Vector#{
                    View.cls("empty-note"),
                    View.pText("No E2E journeys recorded in this report yet.")
                })
            case Some(_) =>
                View.frag(Vector#{
                    View.each(indexedFeatures, match (idx, f) -> renderFeatureSection(idx + 1, compactDefault, f)),
                    View.div(Vector#{
                        View.id("empty-search"),
                        View.cls("empty-note"),
                        View.hidden(),
                        View.pText("No journeys match the active filters.")
                    })
                })
        };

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
                            let jCount = List.length(x#journeys);
                            let stCls = if (x#covered) "cov-state cov-ok" else "cov-state cov-miss";
                            let stTxt = if (x#covered) "covered · ${jCount}" else "uncovered";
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
                View.data("total", "${totalJourneys}"),
                indexCol,
                View.main_(Vector#{
                    View.cls("sheet"),
                    View.div(Vector#{
                        View.cls("sheet-inner"),
                        masthead,
                        ledgerStrip,
                        failureTriage,
                        controlBar,
                        journeysBody,
                        guaranteesAppendix,
                        coverageAppendix
                    })
                }),
                View.raw(monographScript())
            })
        )
    }

    def renderFeatureSection(secNum: Int32, compactDefault: Bool, f: FeatureSummary): View = {
        let FeatureSummary.FeatureSummary(fs) = f;
        let (fTot, fFail) = featureCounts(f);
        let tally = if (fFail > 0) "${fTot - fFail}/${fTot} passing" else "${fTot} journeys";
        View.section(Vector#{
            View.id("sec-${secNum}"),
            View.cls("chapter"),
            View.data("chapter-id", "sec-${secNum}"),
            View.div(Vector#{
                View.cls("chapter-head"),
                View.div(Vector#{
                    View.cls("chapter-title-wrap"),
                    View.span(Vector#{ View.cls("chapter-num"), View.text("§ ${secNum}") }),
                    View.h2(Vector#{ View.cls("chapter-title"), View.text(fs#title) })
                }),
                View.div(Vector#{
                    View.cls("chapter-right"),
                    View.span(Vector#{ View.cls("chapter-meta"), View.text(tally) }),
                    View.span(Vector#{
                        View.cls(if (fs#passed) "chapter-stamp stamp-pass" else "chapter-stamp stamp-fail"),
                        View.text(if (fs#passed) "PASS" else "FAIL")
                    })
                })
            }),
            View.div(Vector#{
                View.cls("clauses"),
                View.each(List.zipWithIndex(fs#journeys), match (jIdx, j) ->
                    renderJourneyClause("${secNum}.${jIdx + 1}", compactDefault, j)
                )
            })
        })
    }

    def renderJourneyClause(clauseId: String, compactDefault: Bool, j: JourneyReport): View = {
        let JourneyReport.JourneyReport(jr) = j;
        let stateVal = if (jr#passed) "pass" else "fail";
        let cls = if (jr#passed) "clause is-pass" else "clause is-fail";
        let startOpen = (not compactDefault) or (not jr#passed);
        let tagAttr = String.intercalate(",", jr#tags);
        let stepCount = List.length(jr#steps);
        let exs = Spec.journeyExchanges(j);

        View.details(Vector#{
            View.cls(cls),
            View.boolAttr("open", startOpen),
            View.data("status", stateVal),
            View.data("tags", tagAttr),
            View.summary(Vector#{
                View.cls("clause-head"),
                View.span(Vector#{ View.cls("clause-chev"), View.text("▸") }),
                View.span(Vector#{ View.cls("clause-id"), View.text("§ ${clauseId}") }),
                View.span(Vector#{ View.cls("clause-title"), View.text(jr#title) }),
                View.span(Vector#{
                    View.cls("clause-margin"),
                    View.each(jr#tags, t -> View.span(Vector#{ View.cls("margin-tag"), View.text("#${t}") })),
                    View.span(Vector#{ View.cls("clause-steps-tally only-qa-dev"), View.text("${stepCount} steps") }),
                    View.span(Vector#{
                        View.cls(if (jr#passed) "clause-status st-pass" else "clause-status st-fail"),
                        View.text(if (jr#passed) "✓ Verified" else "✕ Failed")
                    })
                })
            }),
            View.div(Vector#{
                View.cls("clause-body"),
                View.whenSome(jr#rule, rTxt -> View.div(Vector#{ View.cls("clause-rule"), View.text(rTxt) })),
                View.whenSome(jr#description, d -> View.p(Vector#{ View.cls("clause-desc"), View.text(d) })),
                View.ul(Vector#{
                    View.cls("spec-lines"),
                    View.each(jr#steps, renderStepLine)
                }),
                View.when(not List.isEmpty(exs), renderHttpEvidenceDisclosure(exs))
            })
        })
    }

    def renderStepLine(st: StepReport): View = {
        let StepReport.StepReport(x) = st;
        let rowCls = if (x#passed) "spec-line line-pass" else "spec-line line-fail";
        let kwCls = match x#kind {
            case StepKind.Step  => "line-kw kw-step"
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

    ///
    /// Wraps HTTP evidence & native SVG sequence diagram inside an inert `<template class="trace-tpl">`
    /// so hundreds of E2E journeys incur zero initial SVG DOM / layout cost until expanded.
    ///
    def renderHttpEvidenceDisclosure(exs: List[HttpExchange]): View = {
        let reqCount = List.length(exs);
        let mermaidSrc = TestSession.exchangesToMermaid(exs);
        let svgDiagram = TestSession.exchangesToSvg(exs);

        View.details(Vector#{
            View.cls("trace-block only-qa-dev"),
            View.summary(Vector#{
                View.cls("trace-toggle"),
                View.span(Vector#{ View.cls("toggle-arrow"), View.text("▸") }),
                View.span(Vector#{ View.text("HTTP evidence & flow") }),
                View.span(Vector#{ View.cls("trace-tally"), View.text("${reqCount} request(s)") })
            }),
            View.el("template", Vector#{
                View.cls("trace-tpl"),
                View.div(Vector#{
                    View.cls("trace-content"),
                    View.figure(Vector#{
                        View.cls("figure-diagram only-dev"),
                        View.div(Vector#{
                            View.cls("figure-bar"),
                            View.span(Vector#{ View.cls("figure-cap"), View.text("HTTP Sequence") }),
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
                    View.ol(Vector#{
                        View.cls("ev-ledger"),
                        View.each(exs, ex -> {
                            let status = TestSession.exchangeStatus(ex);
                            let stCls = if (status >= 400) "ev-code code-fail" else "ev-code code-pass";
                            let reqP = TestSession.exchangeReqPreview(ex);
                            let resP = TestSession.exchangeResPreview(ex);
                            View.li(Vector#{
                                View.cls("ev-entry"),
                                View.div(Vector#{
                                    View.cls("ev-line"),
                                    View.span(Vector#{ View.cls("http-verb"), View.text("${TestSession.exchangeMethod(ex)}") }),
                                    View.code(Vector#{ View.cls("ev-path"), View.text(TestSession.exchangePath(ex)) }),
                                    View.span(Vector#{ View.cls(stCls), View.text("${status}") })
                                }),
                                View.when(
                                    Option.nonEmpty(reqP) or Option.nonEmpty(resP),
                                    View.div(Vector#{
                                        View.cls("ev-io"),
                                        View.whenSome(reqP, p ->
                                            View.div(Vector#{
                                                View.cls("io-row"),
                                                View.span(Vector#{ View.cls("io-key"), View.text("Req") }),
                                                View.code(Vector#{ View.cls("io-val"), View.text(p) })
                                            })
                                        ),
                                        View.whenSome(resP, p ->
                                            View.div(Vector#{
                                                View.cls("io-row"),
                                                View.span(Vector#{ View.cls("io-key"), View.text("Res") }),
                                                View.code(Vector#{ View.cls("io-val"), View.text(p) })
                                            })
                                        )
                                    })
                                )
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
        "var totalAll=parseInt((root&&root.dataset.total)||'0',10);" +
        "var roleBtns=[].slice.call(document.querySelectorAll('.role-tab'));" +
        "var scopeBtns=[].slice.call(document.querySelectorAll('[data-scope]'));" +
        "var statusBtns=[].slice.call(document.querySelectorAll('.flt-tab'));" +
        "var tagBtns=[].slice.call(document.querySelectorAll('.tag-flt'));" +
        "var chapters=[].slice.call(document.querySelectorAll('.chapter'));" +
        "var clauses=[].slice.call(document.querySelectorAll('.clause'));" +
        "var searchInp=document.getElementById('spec-search');" +
        "var tocInp=document.getElementById('toc-filter');" +
        "var toggleAllBtn=document.getElementById('btn-toggle-all');" +
        "var statusLine=document.getElementById('filter-status');" +
        "var statusTxt=document.getElementById('filter-status-txt');" +
        "var emptyBox=document.getElementById('empty-search');" +
        "var searchIndex=clauses.map(function(c){return (c.textContent||'').toLowerCase();});" +
        "var state={scope:'all',status:'all',tag:'all',q:''};" +
        "function setRole(role){" +
        "if(!root)return;root.setAttribute('data-view',role);" +
        "roleBtns.forEach(function(b){b.classList.toggle('active',b.dataset.role===role);});" +
        "try{localStorage.setItem('weft_spec_view',role);}catch(e){}" +
        "}" +
        "try{var saved=localStorage.getItem('weft_spec_view');if(saved==='product'||saved==='qa'||saved==='dev')setRole(saved);}catch(e){}" +
        "roleBtns.forEach(function(b){b.addEventListener('click',function(){setRole(b.dataset.role);});});" +
        "function hydrateTrace(det){" +
        "var tpl=det.querySelector('template.trace-tpl');" +
        "if(tpl){det.appendChild(tpl.content.cloneNode(true));tpl.remove();}" +
        "}" +
        "document.addEventListener('toggle',function(e){" +
        "if(e.target&&e.target.classList&&e.target.classList.contains('trace-block')&&e.target.open){hydrateTrace(e.target);}" +
        "},true);" +
        "document.addEventListener('click',function(e){" +
        "var btn=e.target&&e.target.closest&&e.target.closest('.copy-link');" +
        "if(btn){var m=btn.getAttribute('data-mermaid');if(navigator.clipboard&&m){navigator.clipboard.writeText(m);btn.textContent='Copied';setTimeout(function(){btn.textContent='Copy Mermaid';},1400);}}" +
        "});" +
        "function apply(){" +
        "var shown=0;" +
        "chapters.forEach(function(ch){" +
        "var chId=ch.dataset.chapterId;" +
        "var inScope=(state.scope==='all'||state.scope===chId);" +
        "if(!inScope){ch.style.display='none';return;}" +
        "var chVisible=0;" +
        "[].forEach.call(ch.querySelectorAll('.clause'),function(c){" +
        "var idx=clauses.indexOf(c);" +
        "var okS=(state.status==='all'||c.dataset.status===state.status);" +
        "var okT=(state.tag==='all'||((','+(c.dataset.tags||'')+',').indexOf(','+state.tag+',')!==-1));" +
        "var okQ=(!state.q||searchIndex[idx].indexOf(state.q)!==-1);" +
        "var vis=(okS&&okT&&okQ);" +
        "c.style.display=vis?'':'none';" +
        "if(vis){chVisible++;shown++;}" +
        "});" +
        "ch.style.display=chVisible>0?'':'none';" +
        "});" +
        "var filtered=(state.scope!=='all'||state.status!=='all'||state.tag!=='all'||!!state.q);" +
        "if(statusLine&&statusTxt){statusLine.hidden=!filtered;statusTxt.textContent='Showing '+shown+' of '+totalAll+' journeys';}" +
        "if(emptyBox){emptyBox.hidden=(shown>0||totalAll===0);}" +
        "}" +
        "function setScope(sc,pushHash){" +
        "state.scope=sc;" +
        "scopeBtns.forEach(function(b){b.classList.toggle('active',b.dataset.scope===sc);});" +
        "if(pushHash){try{history.replaceState(null,'',sc==='all'?location.pathname:'#'+sc);}catch(e){}}" +
        "apply();" +
        "if(sc!=='all'){window.scrollTo({top:0,behavior:'smooth'});}" +
        "}" +
        "scopeBtns.forEach(function(b){b.addEventListener('click',function(){setScope(b.dataset.scope,true);});});" +
        "statusBtns.forEach(function(b){b.addEventListener('click',function(){" +
        "statusBtns.forEach(function(x){x.classList.remove('active');});b.classList.add('active');" +
        "state.status=b.dataset.filter;apply();});});" +
        "tagBtns.forEach(function(b){b.addEventListener('click',function(){" +
        "tagBtns.forEach(function(x){x.classList.remove('active');});b.classList.add('active');" +
        "state.tag=b.dataset.tag;apply();});});" +
        "if(searchInp){var timer=null;searchInp.addEventListener('input',function(e){" +
        "clearTimeout(timer);var val=e.target.value;timer=setTimeout(function(){state.q=val.trim().toLowerCase();apply();},80);});}" +
        "if(tocInp){tocInp.addEventListener('input',function(e){" +
        "var tq=e.target.value.trim().toLowerCase();" +
        "[].forEach.call(document.querySelectorAll('.idx-feat'),function(b){" +
        "b.style.display=(!tq||(b.dataset.featName||'').indexOf(tq)!==-1)?'':'none';});});}" +
        "if(toggleAllBtn){toggleAllBtn.addEventListener('click',function(){" +
        "var isExp=(toggleAllBtn.dataset.expanded==='true');" +
        "var next=!isExp;toggleAllBtn.dataset.expanded=next?'true':'false';" +
        "toggleAllBtn.textContent=next?'Collapse all':'Expand all';" +
        "clauses.forEach(function(c){if(c.style.display!=='none'){c.open=next;}});" +
        "});}" +
        "var jumpFail=document.getElementById('btn-jump-fail');" +
        "if(jumpFail){jumpFail.addEventListener('click',function(){" +
        "statusBtns.forEach(function(x){x.classList.toggle('active',x.dataset.filter==='fail');});" +
        "state.status='fail';setScope('all',false);});}" +
        "var resetBtn=document.getElementById('btn-reset-filters');" +
        "if(resetBtn){resetBtn.addEventListener('click',function(){" +
        "state={scope:'all',status:'all',tag:'all',q:''};" +
        "if(searchInp)searchInp.value='';" +
        "scopeBtns.forEach(function(b){b.classList.toggle('active',b.dataset.scope==='all');});" +
        "statusBtns.forEach(function(b){b.classList.toggle('active',b.dataset.filter==='all');});" +
        "tagBtns.forEach(function(b){b.classList.toggle('active',b.dataset.tag==='all');});" +
        "try{history.replaceState(null,'',location.pathname);}catch(e){}" +
        "apply();});}" +
        "document.addEventListener('keydown',function(e){" +
        "if(e.key==='/'&&document.activeElement!==searchInp&&document.activeElement!==tocInp&&!/INPUT|TEXTAREA/.test(document.activeElement.tagName)){" +
        "e.preventDefault();if(searchInp)searchInp.focus();}" +
        "else if(e.key==='Escape'&&document.activeElement===searchInp){searchInp.value='';state.q='';searchInp.blur();apply();}" +
        "});" +
        "var printBtn=document.getElementById('btn-print');" +
        "if(printBtn){printBtn.addEventListener('click',function(){clauses.forEach(function(c){if(c.style.display!=='none')c.open=true;});window.print();});}" +
        "window.addEventListener('beforeprint',function(){clauses.forEach(function(c){if(c.style.display!=='none')c.open=true;});});" +
        "if(location.hash&&/^#sec-\\d+$/.test(location.hash)){setScope(location.hash.slice(1),false);}" +
        "})();</script>"

    def monographCss(): String =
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
        "*{box-sizing:border-box;}html{scroll-behavior:smooth;}" +
        "body{margin:0;background:var(--bg);color:var(--text);font-family:var(--font-sans);font-size:15px;line-height:1.65;-webkit-font-smoothing:antialiased;}" +
        "[data-view='product'] .only-qa-dev{display:none !important;}" +
        "[data-view='product'] .only-dev{display:none !important;}" +
        "[data-view='qa'] .only-dev{display:none !important;}" +
        ".monograph{display:grid;grid-template-columns:256px minmax(0,1fr);max-width:1160px;margin:0 auto;min-height:100vh;}" +
        ".index-col{border-right:1px solid var(--border);padding:38px 20px 48px 24px;}" +
        ".index-sticky{position:sticky;top:28px;max-height:calc(100vh - 56px);overflow-y:auto;display:flex;flex-direction:column;gap:24px;padding-right:4px;}" +
        ".colophon-mark{display:flex;align-items:center;gap:8px;font-family:var(--font-mono);font-size:10.5px;letter-spacing:0.12em;color:var(--muted);}" +
        ".weft-mark{font-family:var(--font-serif);font-size:16px;color:var(--accent);font-weight:700;line-height:1;}" +
        ".index-group{display:flex;flex-direction:column;gap:8px;}" +
        ".index-heading,.index-heading-row{font-family:var(--font-mono);font-size:10px;letter-spacing:0.12em;text-transform:uppercase;color:var(--muted);padding-bottom:6px;border-bottom:1px solid var(--border);}" +
        ".toc-search{appearance:none;width:100%;background:none;border:none;border-bottom:1px solid var(--border);padding:4px 2px;font-family:inherit;font-size:12.5px;color:var(--text);outline:none;}" +
        ".toc-search:focus{border-bottom-color:var(--accent);}.toc-search::placeholder{color:var(--muted);font-style:italic;}" +
        ".index-nav,.export-nav{display:flex;flex-direction:column;gap:1px;}" +
        ".idx-link{appearance:none;background:none;border:none;border-left:2px solid transparent;text-align:left;width:100%;font-family:inherit;display:grid;grid-template-columns:28px minmax(0,1fr) auto;align-items:baseline;gap:6px;padding:5px 0 5px 7px;margin-left:-9px;text-decoration:none;color:var(--text-2);font-size:13px;cursor:pointer;transition:color .12s,border-color .12s;}" +
        ".idx-link:hover{color:var(--text);}.idx-link.active{color:var(--text);font-weight:600;border-left-color:var(--accent);}" +
        ".idx-num{font-family:var(--font-mono);font-size:11px;color:var(--muted);}.idx-title{overflow:hidden;text-overflow:ellipsis;white-space:nowrap;}" +
        ".idx-count{font-family:var(--font-mono);font-size:10.5px;color:var(--muted);font-variant-numeric:tabular-nums;}.idx-fail{color:var(--fail);font-weight:700;}" +
        ".index-exports{margin-top:4px;}.exp-link{padding:4px 0;text-decoration:none;color:var(--text-2);font-size:13px;transition:color .12s;}.exp-link:hover{color:var(--accent);}" +
        ".sheet{min-width:0;}.sheet-inner{max-width:780px;padding:40px 48px 96px 50px;}" +
        ".masthead{padding-bottom:22px;border-bottom:2px solid var(--rule-heavy);}" +
        ".masthead-meta{display:flex;align-items:center;gap:8px;flex-wrap:wrap;margin-bottom:12px;font-family:var(--font-mono);font-size:11px;letter-spacing:0.08em;color:var(--muted);}" +
        ".meta-sep{opacity:0.45;}.masthead-actions{margin-left:auto;display:flex;align-items:center;gap:14px;}" +
        ".action-link{appearance:none;background:none;border:none;padding:0;font-family:var(--font-mono);font-size:11px;letter-spacing:0.06em;text-transform:uppercase;color:var(--text-2);text-decoration:none;cursor:pointer;border-bottom:1px solid transparent;}" +
        ".action-link:hover{color:var(--text);border-bottom-color:var(--border-strong);}.action-accent{color:var(--accent);}.action-accent:hover{border-bottom-color:var(--accent);}" +
        ".masthead-title-row{display:flex;justify-content:space-between;align-items:baseline;gap:16px;flex-wrap:wrap;}" +
        ".doc-title{margin:0;font-family:var(--font-serif);font-size:2.15rem;font-weight:600;letter-spacing:-0.025em;line-height:1.15;}" +
        ".stamp{font-family:var(--font-mono);font-size:11px;font-weight:700;letter-spacing:0.12em;padding:3px 9px;border:1.5px solid currentColor;}" +
        ".stamp-pass{color:var(--pass);}.stamp-fail{color:var(--fail);}.stamp-muted{color:var(--muted);}" +
        ".doc-lede{margin:10px 0 0;font-family:var(--font-serif);font-style:italic;font-size:1.02rem;color:var(--text-2);line-height:1.55;}" +
        ".ledger-strip{display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));border-bottom:1px solid var(--border);}" +
        ".ledger-cell{padding:15px 16px 15px 0;border-right:1px solid var(--border);}.ledger-cell:not(:first-child){padding-left:18px;}.ledger-cell:last-child{border-right:none;}" +
        ".ledger-k{font-family:var(--font-mono);font-size:10px;letter-spacing:0.1em;text-transform:uppercase;color:var(--muted);}" +
        ".ledger-v{font-family:var(--font-serif);font-size:1.42rem;font-weight:600;font-variant-numeric:tabular-nums;line-height:1.25;margin-top:2px;}" +
        ".ledger-s{font-size:12px;color:var(--muted);margin-top:1px;}" +
        ".triage-banner{display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap;padding:10px 14px;margin-top:14px;border-left:2.5px solid var(--fail);background:var(--paper-tint);font-size:13.5px;color:var(--fail);font-weight:500;}" +
        ".triage-btn{appearance:none;background:none;border:none;padding:0;font-family:var(--font-mono);font-size:11.5px;font-weight:600;color:var(--fail);cursor:pointer;text-decoration:underline;text-underline-offset:3px;}" +
        ".control-wrap{margin-bottom:32px;}" +
        ".control-bar{display:flex;justify-content:space-between;align-items:center;gap:14px;flex-wrap:wrap;padding:13px 0;border-bottom:1px solid var(--border);}" +
        ".perspective-tabs,.filter-controls,.filter-tabs{display:flex;align-items:center;gap:12px;flex-wrap:wrap;}" +
        ".control-label{font-family:var(--font-mono);font-size:10px;letter-spacing:0.09em;text-transform:uppercase;color:var(--muted);}" +
        ".role-tab,.flt-tab{appearance:none;background:none;border:none;border-bottom:2px solid transparent;padding:3px 0;font-family:inherit;font-size:13.5px;font-weight:500;color:var(--muted);cursor:pointer;}" +
        ".role-tab:hover,.flt-tab:hover{color:var(--text);}.role-tab.active{color:var(--text);font-weight:600;border-bottom-color:var(--accent);}" +
        ".flt-tab{font-size:12.5px;}.flt-tab.active{color:var(--text);font-weight:600;border-bottom-color:var(--rule-heavy);}.flt-has-fail{color:var(--fail);}" +
        ".line-search{appearance:none;background:none;border:none;border-bottom:1px solid var(--border-strong);padding:3px 2px;width:155px;font-family:inherit;font-size:13px;color:var(--text);outline:none;}" +
        ".line-search:focus{border-bottom-color:var(--accent);width:185px;}.line-search::placeholder{color:var(--muted);font-style:italic;}" +
        ".density-btn,.reset-btn{appearance:none;background:none;border:none;padding:2px 0;font-family:var(--font-mono);font-size:11px;color:var(--muted);cursor:pointer;text-decoration:underline;text-underline-offset:3px;}" +
        ".density-btn:hover,.reset-btn:hover{color:var(--text);}" +
        ".tag-bar{display:flex;align-items:center;gap:10px;flex-wrap:wrap;padding:9px 0;border-bottom:1px solid var(--border);}" +
        ".tag-flt{appearance:none;background:none;border:none;padding:1px 0;font-family:var(--font-mono);font-size:11.5px;color:var(--muted);cursor:pointer;border-bottom:1.5px solid transparent;}" +
        ".tag-flt:hover{color:var(--text);}.tag-flt.active{color:var(--accent);font-weight:600;border-bottom-color:var(--accent);}" +
        ".filter-status{display:flex;justify-content:space-between;align-items:center;padding:8px 0 0;font-family:var(--font-mono);font-size:11.5px;color:var(--muted);}" +
        ".chapter,.appendix{margin-bottom:42px;}" +
        ".chapter-head{display:flex;justify-content:space-between;align-items:baseline;gap:12px;padding-bottom:10px;border-bottom:1.5px solid var(--rule-heavy);}" +
        ".chapter-title-wrap,.chapter-right{display:flex;align-items:baseline;gap:12px;flex-wrap:wrap;}" +
        ".chapter-num{font-family:var(--font-mono);font-size:12px;font-weight:600;color:var(--accent);letter-spacing:0.04em;}" +
        ".chapter-title{margin:0;font-family:var(--font-serif);font-size:1.4rem;font-weight:600;letter-spacing:-0.015em;line-height:1.25;}" +
        ".chapter-stamp{font-family:var(--font-mono);font-size:10.5px;font-weight:700;letter-spacing:0.1em;}.chapter-meta{font-family:var(--font-mono);font-size:11.5px;color:var(--muted);}" +
        ".clauses{display:flex;flex-direction:column;}" +
        ".clause{border-bottom:1px solid var(--border);}.clause:last-child{border-bottom:none;}" +
        ".clause.is-fail{padding-left:14px;border-left:2px solid var(--fail);}" +
        ".clause-head{display:grid;grid-template-columns:12px auto minmax(0,1fr) auto;align-items:baseline;gap:10px;padding:13px 0;cursor:pointer;list-style:none;user-select:none;}" +
        ".clause-head::-webkit-details-marker{display:none;}.clause-head:hover .clause-title{color:var(--accent);}" +
        ".clause-chev{font-size:11px;color:var(--muted);transition:transform .12s;display:inline-block;}" +
        ".clause[open] > .clause-head .clause-chev{transform:rotate(90deg);color:var(--text);}" +
        ".clause-id{font-family:var(--font-mono);font-size:11.5px;color:var(--muted);font-variant-numeric:tabular-nums;}" +
        ".clause-title{font-size:14.8px;font-weight:600;letter-spacing:-0.01em;line-height:1.35;}" +
        ".clause-margin{display:flex;align-items:baseline;gap:10px;flex-shrink:0;}" +
        ".margin-tag,.clause-steps-tally{font-family:var(--font-mono);font-size:11px;color:var(--muted);}" +
        ".clause-status{font-family:var(--font-mono);font-size:11px;font-weight:600;letter-spacing:0.03em;}.st-pass{color:var(--pass);}.st-fail{color:var(--fail);}" +
        ".clause-body{padding:0 0 18px 22px;}" +
        ".clause-rule{font-family:var(--font-serif);font-style:italic;font-size:13.5px;color:var(--text-2);margin-bottom:8px;}" +
        ".clause-desc{margin:0 0 10px;font-size:13.5px;color:var(--text-2);}" +
        ".spec-lines{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:6px;}" +
        ".spec-line{display:grid;grid-template-columns:14px 48px minmax(0,1fr);align-items:baseline;gap:10px;font-size:14px;}" +
        ".line-mark{font-size:11px;font-weight:700;text-align:center;}.line-pass .line-mark{color:var(--pass);}.line-fail .line-mark{color:var(--fail);}" +
        ".line-kw{font-family:var(--font-mono);font-size:11px;font-weight:600;text-transform:uppercase;letter-spacing:0.05em;}" +
        ".kw-step{color:var(--text-2);}.kw-given{color:var(--muted);}.kw-when{color:var(--accent);}.kw-then{color:var(--text-2);}.line-fail .kw-then{color:var(--fail);}" +
        ".line-body{display:flex;align-items:baseline;gap:10px;flex-wrap:wrap;}.line-text{color:var(--text);}" +
        ".line-note{font-family:var(--font-mono);font-size:11.5px;color:var(--muted);background:var(--paper-tint);padding:0 6px;border-radius:2px;}.note-fail{color:var(--fail);}" +
        ".trace-block{margin-top:12px;}" +
        ".trace-toggle{display:inline-flex;align-items:center;gap:7px;cursor:pointer;list-style:none;font-family:var(--font-mono);font-size:11.5px;color:var(--muted);user-select:none;padding:2px 0;}" +
        ".trace-toggle::-webkit-details-marker{display:none;}.trace-toggle:hover{color:var(--text);}" +
        ".trace-block[open] .toggle-arrow{transform:rotate(90deg);display:inline-block;}.trace-tally{opacity:0.75;}" +
        ".trace-content{margin-top:12px;padding-left:16px;border-left:1px solid var(--border-strong);display:flex;flex-direction:column;gap:14px;}" +
        ".figure-diagram{margin:0;border:1px solid var(--border);background:var(--paper-tint);}" +
        ".figure-bar{display:flex;justify-content:space-between;align-items:center;padding:7px 12px;border-bottom:1px solid var(--border);}" +
        ".figure-cap{font-family:var(--font-mono);font-size:10.5px;letter-spacing:0.08em;text-transform:uppercase;color:var(--muted);}" +
        ".copy-link{appearance:none;background:none;border:none;padding:0;font-family:var(--font-mono);font-size:11px;color:var(--text-2);cursor:pointer;text-decoration:underline;text-underline-offset:3px;}.copy-link:hover{color:var(--accent);}" +
        ".figure-canvas{padding:12px 10px 6px;overflow-x:auto;display:flex;justify-content:center;}" +
        ".seq-svg{width:100%;height:auto;display:block;font-family:var(--font-sans);}" +
        ".ev-ledger{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:10px;}" +
        ".ev-entry{padding:10px 0;border-bottom:1px solid var(--border);display:flex;flex-direction:column;gap:6px;}.ev-entry:last-child{border-bottom:none;padding-bottom:0;}" +
        ".ev-line{display:flex;align-items:baseline;gap:10px;flex-wrap:wrap;}" +
        ".http-verb{font-family:var(--font-mono);font-size:11px;font-weight:700;letter-spacing:0.05em;color:var(--accent);min-width:44px;}" +
        ".ev-path{font-family:var(--font-mono);font-size:12.5px;color:var(--text);}" +
        ".ev-code{font-family:var(--font-mono);font-size:11.5px;font-weight:600;margin-left:auto;}.code-pass{color:var(--pass);}.code-fail{color:var(--fail);}" +
        ".ev-io{margin-top:4px;padding:8px 10px;background:var(--paper-tint);display:flex;flex-direction:column;gap:4px;}" +
        ".io-row{display:grid;grid-template-columns:34px minmax(0,1fr);gap:8px;align-items:baseline;}" +
        ".io-key{font-family:var(--font-mono);font-size:10.5px;text-transform:uppercase;color:var(--muted);}" +
        ".io-val{font-family:var(--font-mono);font-size:11.5px;color:var(--text-2);word-break:break-all;}" +
        ".guarantee-ledger{list-style:none;margin:0;padding:0;}" +
        ".g-row{display:grid;grid-template-columns:52px minmax(0,1fr);align-items:baseline;gap:12px;padding:11px 0;border-bottom:1px solid var(--border);}.g-row:last-child{border-bottom:none;}" +
        ".g-code{font-family:var(--font-mono);font-size:11.5px;font-weight:600;color:var(--accent);}.g-text{font-size:14.5px;color:var(--text);}" +
        ".g-ctx{font-size:12.5px;color:var(--muted);font-style:italic;font-family:var(--font-serif);margin-top:2px;}" +
        ".cov-bar-track{height:3px;background:var(--border);margin:14px 0 10px;}.cov-bar-fill{height:100%;background:var(--pass);}" +
        ".cov-ledger{display:flex;flex-direction:column;}" +
        ".cov-row{display:grid;grid-template-columns:54px minmax(140px,auto) minmax(0,1fr) auto;align-items:baseline;gap:12px;padding:9px 0;border-bottom:1px solid var(--border);font-size:13.5px;}.cov-row:last-child{border-bottom:none;}" +
        ".cov-path{font-family:var(--font-mono);font-size:12.5px;color:var(--text);}.cov-summary{color:var(--muted);font-size:13px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;}" +
        ".cov-state{font-family:var(--font-mono);font-size:11px;font-weight:600;}.cov-ok{color:var(--pass);}.cov-miss{color:var(--fail);}" +
        ".empty-note{padding:28px 0;color:var(--muted);font-family:var(--font-serif);font-style:italic;}.muted{color:var(--muted);}" +
        "@media(max-width:860px){.monograph{grid-template-columns:1fr;}.index-col{border-right:none;border-bottom:1px solid var(--border);padding:24px 20px;}.index-sticky{position:static;max-height:none;gap:18px;}.sheet-inner{padding:28px 20px 64px;}.cov-row{grid-template-columns:50px minmax(0,1fr) auto;}.cov-summary{display:none;}}" +
        "@media print{.index-col,.control-wrap,.masthead-actions,.triage-banner,.copy-link{display:none !important;}.monograph{display:block;max-width:none;}.sheet-inner{max-width:none;padding:0;}.clause{break-inside:avoid;}}"

}
