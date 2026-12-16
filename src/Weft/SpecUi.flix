pub mod Weft.SpecUi {
    use Weft.App
    use Weft.ContractRouter
    use Weft.Endpoint
    use Weft.Endpoint.EndpointMeta
    use Weft.HtmlDoc
    use Weft.Json
    use Weft.Method
    use Weft.OpenApi
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Spec
    use Weft.Spec.EndpointCoverage
    use Weft.Spec.Fact
    use Weft.Spec.FeatureSummary
    use Weft.Spec.InvariantReport
    use Weft.Spec.JourneyReport
    use Weft.Spec.SpecReport
    use Weft.Spec.StepReport
    use Weft.Spec.TableReport
    use Weft.Spec.TableRowReport
    use Weft.Spec.TransitionRowReport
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
    import java.nio.file.Files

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

    pub def withRouter(router: Router[ef], ui: SpecUi): SpecUi =
        withEndpoints(Router.endpoints(router), ui)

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
        writeUtf8File(filePath, HtmlDoc.toHtmlString(renderMonographPage(ui, true)))

    ///
    /// Writes the full specification artifact bundle into `dirPath` (e.g. `"build"`):
    /// - `spec-report.html` — standalone self-contained Editorial Monograph HTML
    /// - `spec-portal.html` — server-mounted Monograph HTML (with Swagger / OpenAPI / Markdown links)
    /// - `SPEC.md`          — deterministic PR-diffable Markdown specification
    /// - `spec-report.json` — machine-readable `SpecReport` JSON
    ///
    /// Pairs with `SpecUi.serveDevAt("/_specs", "build", ui, ioApp)` so `http://127.0.0.1:8080/_specs`
    /// serves the latest `flix test` results live without duplicating tests in `src/` or running tests on startup.
    ///
    pub def writeArtifacts(dirPath: String, ui: SpecUi): Result[String, Unit] \ IO = {
        let SpecUi.SpecUi(r) = ui;
        let standaloneHtml = HtmlDoc.toHtmlString(renderMonographPage(ui, true));
        let portalHtml = HtmlDoc.toHtmlString(renderMonographPage(ui, false));
        match writeUtf8File("${dirPath}/spec-report.html", standaloneHtml) {
            case Err(e) => Err(e)
            case Ok(()) =>
                match writeUtf8File("${dirPath}/spec-portal.html", portalHtml) {
                    case Err(e) => Err(e)
                    case Ok(()) =>
                        match evalReport(r#reportSource) {
                            case None => Ok(())
                            case Some(rep) =>
                                match writeUtf8File("${dirPath}/SPEC.md", Spec.toMarkdown(rep)) {
                                    case Err(e) => Err(e)
                                    case Ok(()) =>
                                        writeUtf8File("${dirPath}/spec-report.json", Json.encode(Spec.toJson(rep)))
                                }
                        }
                }
        }
    }

    def writeUtf8File(filePath: String, content: String): Result[String, Unit] \ IO =
        try {
            let file = new File(filePath);
            let parent = file.getParentFile();
            if (not Object.isNull(parent)) {
                let _ = parent.mkdirs();
                ()
            } else ();
            let fos = new FileOutputStream(file);
            fos.write(content.getBytes(StandardCharsets.UTF_8));
            fos.close();
            Ok(())
        } catch {
            case ex: Exception => Err("Failed to write spec artifact '${filePath}': ${ex.getMessage()}")
        }

    def readUtf8FileIfExists(filePath: String): Option[String] \ IO =
        try {
            let file = new File(filePath);
            if (file.exists() and file.isFile())
                Some(Files.readString(file.toPath(), StandardCharsets.UTF_8))
            else
                None
        } catch {
            case _: Exception => None
        }

    // --- Router & Dev-Server Mounting ---

    ///
    /// Wraps an `App` so `GET <basePath>` (e.g. `http://127.0.0.1:8080/_specs`) serves the
    /// Editorial Monograph specification portal, Swagger UI (`/_specs/swagger`), OpenAPI 3.1 JSON
    /// (`/_specs/openapi.json`), Markdown (`/_specs/spec.md`), and JSON report (`/_specs/report.json`),
    /// automatically loading verified `flix test` artifacts from `artifactDir` (e.g. `"build"`) on each request.
    ///
    pub def serveDevAt(
        basePath: String,
        artifactDir: String,
        ui: SpecUi,
        app: App[ef]
    ): App[ef + IO] = {
        let base = normalizeBasePath(basePath);
        let configured = withBasePath(base, ui);
        let SpecUi.SpecUi(r) = configured;
        let oaDoc = Endpoint.toOpenApi(r#title, r#version, r#endpoints);
        let oaJsonStr = Json.encode(OpenApi.toJson(oaDoc));
        let swaggerDoc = OpenApi.swaggerUiHtml(r#title, joinBase(base, "/openapi.json"));

        req -> {
            let m = Request.method(req);
            let p = Request.path(req);
            if (m == Method.Get and (p == base or p == "${base}/")) {
                match readUtf8FileIfExists("${artifactDir}/spec-portal.html") {
                    case Some(html) =>
                        Response.html(html) |> Response.withHeader("Cache-Control", "no-cache")
                    case None =>
                        match readUtf8FileIfExists("${artifactDir}/spec-report.html") {
                            case Some(html) =>
                                Response.html(html) |> Response.withHeader("Cache-Control", "no-cache")
                            case None =>
                                HtmlDoc.toResponse(renderMonographPage(configured, false))
                                    |> Response.withHeader("Cache-Control", "no-cache")
                        }
                }
            } else if (m == Method.Get and p == joinBase(base, "/swagger")) {
                HtmlDoc.toResponse(swaggerDoc)
            } else if (m == Method.Get and p == joinBase(base, "/openapi.json")) {
                Response.jsonString(oaJsonStr) |> Response.withHeader("Cache-Control", "no-cache")
            } else if (m == Method.Get and p == joinBase(base, "/spec.md")) {
                let md = match readUtf8FileIfExists("${artifactDir}/SPEC.md") {
                    case Some(txt) => txt
                    case None =>
                        match evalReport(r#reportSource) {
                            case Some(rep) => Spec.toMarkdown(rep)
                            case None      => "# ${r#title} (v${r#version})\n\nRun `flix test` to generate verified specifications.\n"
                        }
                };
                Response.text(md)
                    |> Response.withHeader("Content-Type", "text/markdown; charset=utf-8")
                    |> Response.withHeader("Cache-Control", "no-cache")
            } else if (m == Method.Get and p == joinBase(base, "/report.json")) {
                let body = match readUtf8FileIfExists("${artifactDir}/spec-report.json") {
                    case Some(txt) => txt
                    case None =>
                        match evalReport(r#reportSource) {
                            case Some(rep) => Json.encode(Spec.toJson(rep))
                            case None      => Json.encode(Json.obj(("status", Json.str("run-flix-test")) :: Nil))
                        }
                };
                Response.jsonString(body) |> Response.withHeader("Cache-Control", "no-cache")
            } else {
                app(req)
            }
        }
    }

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

    // --- Page Rendering (Quiet, Minimal Editorial Sheet) ---

    def evalReport(src: ReportSource): Option[SpecReport] = match src {
        case ReportSource.NoReport        => None
        case ReportSource.StaticReport(r) => Some(r)
        case ReportSource.LiveRunner(f)   => Some(f())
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

    def splitPipeCols(s: String): List[String] =
        String.split({regex = " \\| "}, s) |> List.map(String.trim)

    def collectClauseFacts(jr: {
        facts = List[Fact],
        steps = List[StepReport] | r
    }): List[Fact] = {
        let stepFacts = List.flatMap(s -> {
            let StepReport.StepReport(sr) = s;
            sr#facts
        }, jr#steps);
        List.append(jr#facts, stepFacts)
    }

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
        let compactDefault = totalJourneys > 12;
        let showSidebar = List.length(indexedFeatures) > 2;
        let invariants = collectInvariants(r#endpoints);
        let runtimeInvariants = match repOpt {
            case Some(rep) => Spec.reportInvariants(rep)
            case None      => Nil
        };
        let totalGuarantees = List.length(runtimeInvariants) + List.length(invariants);
        let hasCov = match repOpt {
            case Some(rep) => not List.isEmpty(Spec.reportCoverage(rep))
            case None      => false
        };

        let indexCol = View.when(showSidebar, View.aside(Vector#{
            View.cls("index-col"),
            View.div(Vector#{
                View.cls("index-sticky"),
                View.when(List.length(indexedFeatures) > 6, View.input(Vector#{
                    View.id("toc-filter"),
                    View.type_("search"),
                    View.cls("toc-search"),
                    View.placeholder("Jump to section…"),
                    View.aria("label", "Filter sections")
                })),
                View.nav(Vector#{
                    View.cls("index-nav"),
                    View.button(Vector#{
                        View.type_("button"),
                        View.cls("idx-link idx-all active"),
                        View.data("scope", "all"),
                        View.span(Vector#{ View.cls("idx-title"), View.text("All Specifications") }),
                        View.span(Vector#{ View.cls("idx-count"), View.text("${totalJourneys}") })
                    }),
                    View.each(indexedFeatures, match (idx, f) -> {
                        let FeatureSummary.FeatureSummary(fs) = f;
                        let num = idx + 1;
                        let (fTot, fFail) = featureCounts(f);
                        let countCls = if (fFail > 0) "idx-count idx-fail" else "idx-count";
                        let countTxt = if (fFail > 0) "${fFail}!" else "${fTot}";
                        View.button(Vector#{
                            View.type_("button"),
                            View.cls("idx-link idx-feat"),
                            View.data("scope", "sec-${num}"),
                            View.data("feat-name", String.toLowerCase(fs#title)),
                            View.span(Vector#{ View.cls("idx-title"), View.text(fs#title) }),
                            View.span(Vector#{ View.cls(countCls), View.text(countTxt) })
                        })
                    })
                }),
                View.when(not standaloneFile, View.nav(Vector#{
                    View.cls("export-nav"),
                    exportItem(joinBase(base, "/swagger"), "OpenAPI ↗"),
                    exportItem(joinBase(base, "/spec.md"), "Markdown")
                }))
            })
        }));

        let statusStamp = match repOpt {
            case None => View.span(Vector#{ View.cls("stamp stamp-muted"), View.text("DRAFT") })
            case Some(rep) =>
                if (Spec.isPassing(rep))
                    View.span(Vector#{ View.cls("stamp stamp-pass"), View.text("VERIFIED") })
                else
                    View.span(Vector#{ View.cls("stamp stamp-fail"), View.text("${failedJourneys} FAILING") })
        };

        let summaryText = match repOpt {
            case None => "No specification report loaded"
            case Some(rep) =>
                let passed = Spec.reportPassedJourneys(rep);
                let total = Spec.reportTotalJourneys(rep);
                let baseTxt = "${passed}/${total} passing";
                let invPart = if (List.isEmpty(runtimeInvariants)) ""
                              else " · ${List.length(runtimeInvariants)} invariants";
                let covPart = if (not hasCov) ""
                              else " · ${Spec.coveragePercent(rep)}% route coverage";
                baseTxt + invPart + covPart
        };

        let masthead = View.header(Vector#{
            View.cls("masthead"),
            View.div(Vector#{
                View.cls("masthead-title-row"),
                View.h1(Vector#{ View.cls("doc-title"), View.text(r#title) }),
                statusStamp
            }),
            View.whenSome(r#description, d -> View.p(Vector#{ View.cls("doc-lede"), View.text(d) })),
            View.div(Vector#{
                View.cls("summary-bar"),
                View.span(Vector#{ View.cls("summary-stats"), View.text(summaryText) }),
                View.div(Vector#{
                    View.cls("summary-tools"),
                    View.when(failedJourneys > 0, View.button(Vector#{
                        View.id("btn-jump-fail"),
                        View.type_("button"),
                        View.cls("fail-filter-btn"),
                        View.data("only-fail", "false"),
                        View.text("${failedJourneys} failing")
                    })),
                    View.when(not List.isEmpty(indexedFeatures), View.input(Vector#{
                        View.id("spec-search"),
                        View.type_("search"),
                        View.cls("line-search"),
                        View.placeholder("Filter… (/)"),
                        View.aria("label", "Filter specifications")
                    })),
                    View.when(totalJourneys > 1, View.button(Vector#{
                        View.id("btn-toggle-all"),
                        View.type_("button"),
                        View.cls("quiet-btn"),
                        View.data("expanded", if (compactDefault) "false" else "true"),
                        View.text(if (compactDefault) "Expand all" else "Collapse all")
                    })),
                    View.when((not standaloneFile) and (not showSidebar), View.frag(Vector#{
                        exportItem(joinBase(base, "/swagger"), "OpenAPI ↗"),
                        exportItem(joinBase(base, "/spec.md"), "Markdown")
                    }))
                })
            }),
            View.div(Vector#{
                View.id("filter-status"),
                View.cls("filter-status"),
                View.hidden(),
                View.span(Vector#{ View.id("filter-status-txt"), View.text("") }),
                View.button(Vector#{
                    View.id("btn-reset-filters"),
                    View.type_("button"),
                    View.cls("quiet-btn"),
                    View.text("Reset")
                })
            })
        });

        let journeysBody = match repOpt {
            case None =>
                View.div(Vector#{
                    View.cls("empty-note"),
                    View.pText("Run `flix test` to execute the specification suite and populate verified results.")
                })
            case Some(_) if List.isEmpty(indexedFeatures) =>
                View.div(Vector#{
                    View.cls("empty-note"),
                    View.pText("No specifications recorded yet.")
                })
            case Some(_) =>
                View.frag(Vector#{
                    View.each(indexedFeatures, match (idx, f) -> renderFeatureSection(idx + 1, compactDefault, f)),
                    View.div(Vector#{
                        View.id("empty-search"),
                        View.cls("empty-note"),
                        View.hidden(),
                        View.pText("No specifications match the active filter.")
                    })
                })
        };

        let guaranteesAppendix = View.when(
            totalGuarantees > 0,
            View.details(Vector#{
                View.id("business-rules"),
                View.cls("appendix-fold"),
                View.summary(Vector#{
                    View.cls("appendix-summary"),
                    View.span(Vector#{ View.cls("clause-chev"), View.text("▸") }),
                    View.span(Vector#{ View.text("Business Guarantees & Invariant Checks") }),
                    View.span(Vector#{ View.cls("appendix-count"), View.text("${totalGuarantees}") })
                }),
                View.div(Vector#{
                    View.cls("appendix-body"),
                    View.div(Vector#{
                        View.cls("kv-sheet"),
                        View.each(runtimeInvariants, invRep -> {
                            let InvariantReport.InvariantReport(ir) = invRep;
                            let valCls = if (ir#passed) "kv-val" else "kv-val val-bad";
                            let valTxt = match ir#failureDetail {
                                case Some(det) => "Violated ${det}"
                                case None      => "Verified (${ir#checksRun} checks)"
                            };
                            View.div(Vector#{
                                View.cls("kv-row"),
                                View.span(Vector#{ View.cls("kv-key"), View.text(ir#name) }),
                                View.span(Vector#{ View.cls(valCls), View.text(valTxt) })
                            })
                        }),
                        View.each(invariants, pair -> {
                            let (ctx, inv) = pair;
                            View.div(Vector#{
                                View.cls("kv-row"),
                                View.span(Vector#{ View.cls("kv-key"), View.text(inv) }),
                                View.span(Vector#{ View.cls("kv-val muted"), View.text(ctx) })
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
                let outPct = Spec.outcomeCoveragePercent(rep);
                let coveredCount = List.count(c -> { let EndpointCoverage.EndpointCoverage(x) = c; x#covered }, covList);
                let totalEps = List.length(covList);
                View.details(Vector#{
                    View.id("route-coverage"),
                    View.cls("appendix-fold"),
                    View.summary(Vector#{
                        View.cls("appendix-summary"),
                        View.span(Vector#{ View.cls("clause-chev"), View.text("▸") }),
                        View.span(Vector#{ View.text("Route & Status Coverage") }),
                        View.span(Vector#{
                            View.cls("appendix-count"),
                            View.text("${coveredCount}/${totalEps} routes (${covPct}%) · ${outPct}% status branches")
                        })
                    }),
                    View.div(Vector#{
                        View.cls("appendix-body"),
                        View.div(Vector#{
                            View.cls("cov-ledger"),
                            View.each(covList, c -> {
                                let EndpointCoverage.EndpointCoverage(x) = c;
                                View.div(Vector#{
                                    View.cls("cov-row"),
                                    View.span(Vector#{ View.cls("http-verb"), View.text("${Endpoint.metaMethod(x#endpoint)}") }),
                                    View.code(Vector#{ View.cls("cov-path"), View.text(Endpoint.metaPattern(x#endpoint)) }),
                                    View.span(Vector#{
                                        View.cls("cov-branches"),
                                        if (not x#covered)
                                            View.span(Vector#{ View.cls("val-bad"), View.text("uncovered") })
                                        else
                                            View.each(x#expectedStatuses, code -> {
                                                let hit = List.memberOf(code, x#observedStatuses);
                                                let bCls = if (hit) "st-code" else "st-code val-bad";
                                                let txt = if (hit) "${code}" else "${code} missing";
                                                View.span(Vector#{ View.cls(bCls), View.text(txt) })
                                            })
                                    })
                                })
                            })
                        })
                    })
                })
            case _ => View.empty()
        };

        let rootCls = if (showSidebar) "monograph" else "monograph monograph-single";

        View.pageWithHead(
            "${r#title} — Specification",
            View.inlineStyle(monographCss()),
            View.div(Vector#{
                View.id("spec-root"),
                View.cls(rootCls),
                View.data("total", "${totalJourneys}"),
                indexCol,
                View.main_(Vector#{
                    View.cls("sheet"),
                    View.div(Vector#{
                        View.cls("sheet-inner"),
                        masthead,
                        journeysBody,
                        View.when((totalGuarantees > 0) or hasCov, View.div(Vector#{
                            View.cls("appendices"),
                            guaranteesAppendix,
                            coverageAppendix
                        }))
                    })
                }),
                View.raw(monographScript())
            })
        )
    }

    def renderFeatureSection(secNum: Int32, compactDefault: Bool, f: FeatureSummary): View = {
        let FeatureSummary.FeatureSummary(fs) = f;
        let (_fTot, fFail) = featureCounts(f);
        View.section(Vector#{
            View.id("sec-${secNum}"),
            View.cls("chapter"),
            View.data("chapter-id", "sec-${secNum}"),
            View.div(Vector#{
                View.cls("chapter-head"),
                View.h2(Vector#{ View.cls("chapter-title"), View.text(fs#title) }),
                View.when(fFail > 0, View.span(Vector#{
                    View.cls("chapter-fail"),
                    View.text("${fFail} failing")
                }))
            }),
            View.div(Vector#{
                View.cls("clauses"),
                View.each(fs#journeys, j -> renderJourneyClause(compactDefault, j))
            })
        })
    }

    def renderJourneyClause(compactDefault: Bool, j: JourneyReport): View = {
        let JourneyReport.JourneyReport(jr) = j;
        let stateVal = if (jr#passed) "pass" else "fail";
        let cls = if (jr#passed) "clause is-pass" else "clause is-fail";
        let startOpen = (not compactDefault) or (not jr#passed);
        let allFacts = collectClauseFacts(jr);
        let hasStructuredBody = Option.nonEmpty(jr#table) or (not List.isEmpty(jr#transitions)) or (not List.isEmpty(allFacts));
        let exs = Spec.journeyExchanges(j);

        View.details(Vector#{
            View.cls(cls),
            View.boolAttr("open", startOpen),
            View.data("status", stateVal),
            View.summary(Vector#{
                View.cls("clause-head"),
                View.span(Vector#{ View.cls("clause-chev"), View.text("▸") }),
                View.span(Vector#{ View.cls("clause-title"), View.text(jr#title) }),
                View.when(not jr#passed, View.span(Vector#{
                    View.cls("clause-status st-fail"),
                    View.text("Failed")
                }))
            }),
            View.div(Vector#{
                View.cls("clause-body"),
                View.whenSome(jr#rule, rTxt -> View.p(Vector#{ View.cls("clause-rule"), View.text(rTxt) })),
                View.whenSome(jr#description, d -> View.p(Vector#{ View.cls("clause-desc"), View.text(d) })),
                View.when((not jr#passed) and Option.nonEmpty(jr#failureSummary),
                    View.whenSome(jr#failureSummary, errTxt ->
                        View.div(Vector#{ View.cls("clause-fail-banner"), View.text(errTxt) })
                    )
                ),
                View.whenSome(jr#table, renderDecisionTable),
                View.when(not List.isEmpty(jr#transitions), renderStateLifecycle(jr#transitions)),
                View.when(not List.isEmpty(allFacts), renderFactSheet(allFacts)),
                View.when((not hasStructuredBody) and (not List.isEmpty(jr#steps)), View.ul(Vector#{
                    View.cls("plain-steps"),
                    View.each(jr#steps, renderPlainStep)
                })),
                View.when(not List.isEmpty(exs), renderHttpEvidenceDisclosure(exs))
            })
        })
    }

    def renderDecisionTable(tblRep: TableReport): View = {
        let TableReport.TableReport(tbl) = tblRep;
        let outHeaders = splitPipeCols(tbl#outputHeader);
        let multiOut = List.length(outHeaders) > 1;
        let anyFailed = List.exists(tr -> { let TableRowReport.TableRowReport(row) = tr; not row#passed }, tbl#rows);

        View.div(Vector#{
            View.cls("spec-table-wrap"),
            View.table(Vector#{
                View.cls("spec-table"),
                View.thead(Vector#{
                    View.tr(Vector#{
                        View.each(tbl#inputHeaders, h -> View.th(Vector#{ View.text(h) })),
                        if (multiOut)
                            View.each(outHeaders, oh -> View.th(Vector#{ View.cls("col-out"), View.text(oh) }))
                        else
                            View.th(Vector#{ View.cls("col-out"), View.text(tbl#outputHeader) }),
                        View.when(anyFailed, View.th(Vector#{ View.cls("col-mark"), View.text("") }))
                    })
                }),
                View.tbody(Vector#{
                    View.each(tbl#rows, tr -> {
                        let TableRowReport.TableRowReport(row) = tr;
                        let trCls = if (row#passed) "tr-pass" else "tr-fail";
                        let outCells = splitPipeCols(row#actual);
                        let canSplitRow = row#passed and multiOut and (List.length(outCells) == List.length(outHeaders));
                        View.tr(Vector#{
                            View.cls(trCls),
                            View.each(row#inputs, inp -> View.td(Vector#{ View.cls("td-in"), View.text(inp) })),
                            if (canSplitRow)
                                View.each(outCells, cell -> View.td(Vector#{ View.cls("td-out"), View.text(cell) }))
                            else
                                View.td(Vector#{
                                    View.cls("td-out"),
                                    View.attr("colspan", "${List.length(outHeaders)}"),
                                    if (row#passed)
                                        View.text(row#actual)
                                    else
                                        View.span(Vector#{
                                            View.cls("val-diff"),
                                            View.text("expected ${row#expected}, got ${row#actual}")
                                        })
                                }),
                            View.when(anyFailed, View.td(Vector#{
                                View.cls("td-mark"),
                                View.text(if (row#passed) "" else "✕")
                            }))
                        })
                    })
                })
            })
        })
    }

    def renderStateLifecycle(rows: List[TransitionRowReport]): View = {
        let svgDiagram = Spec.transitionsToSvg(rows);
        let mermaidSrc = Spec.transitionsToMermaid(rows);
        let anyFailed = List.exists(tr -> { let TransitionRowReport.TransitionRowReport(row) = tr; not row#passed }, rows);
        View.div(Vector#{
            View.cls("lifecycle-block"),
            View.when(not String.isEmpty(svgDiagram), View.figure(Vector#{
                View.cls("figure-diagram state-figure"),
                View.div(Vector#{
                    View.cls("figure-bar"),
                    View.span(Vector#{ View.cls("figure-cap"), View.text("State Lifecycle") }),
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
            })),
            View.div(Vector#{
                View.cls("spec-table-wrap"),
                View.table(Vector#{
                    View.cls("spec-table"),
                    View.thead(Vector#{
                        View.tr(Vector#{
                            View.th(Vector#{ View.text("State") }),
                            View.th(Vector#{ View.text("Action") }),
                            View.th(Vector#{ View.cls("col-out"), View.text("Outcome") }),
                            View.when(anyFailed, View.th(Vector#{ View.cls("col-mark"), View.text("") }))
                        })
                    }),
                    View.tbody(Vector#{
                        View.each(rows, tr -> {
                            let TransitionRowReport.TransitionRowReport(row) = tr;
                            let trCls = if (row#passed) "tr-pass" else "tr-fail";
                            let outCls = if (row#isAllowed) "td-out" else "td-out muted";
                            View.tr(Vector#{
                                View.cls(trCls),
                                View.td(Vector#{ View.cls("td-in"), View.text(row#fromState) }),
                                View.td(Vector#{ View.cls("td-in"), View.text(row#command) }),
                                View.td(Vector#{
                                    View.cls(outCls),
                                    if (row#passed)
                                        View.text(row#actual)
                                    else
                                        View.span(Vector#{
                                            View.cls("val-diff"),
                                            View.text("expected ${row#expected}, got ${row#actual}")
                                        })
                                }),
                                View.when(anyFailed, View.td(Vector#{
                                    View.cls("td-mark"),
                                    View.text(if (row#passed) "" else "✕")
                                }))
                            })
                        })
                    })
                })
            })
        })
    }

    ///
    /// Clean two-column key-value specification sheet (`Label` -> `Verified Value`).
    /// No duplicated Expected/Observed columns when passing, no green checkmarks on every row.
    ///
    def renderFactSheet(facts: List[Fact]): View =
        View.div(Vector#{
            View.cls("kv-sheet"),
            View.aria("label", "Specification Fact Sheet"),
            View.each(facts, fc -> {
                let Fact.Fact(fx) = fc;
                let rowCls = if (fx#passed) "kv-row" else "kv-row kv-fail";
                View.div(Vector#{
                    View.cls(rowCls),
                    View.span(Vector#{ View.cls("kv-key"), View.text(fx#label) }),
                    if (fx#passed)
                        View.span(Vector#{ View.cls("kv-val"), View.text(fx#actual) })
                    else
                        View.span(Vector#{
                            View.cls("kv-val val-bad"),
                            View.text("expected ${fx#expected}, got ${fx#actual}")
                        })
                })
            })
        })

    def renderPlainStep(st: StepReport): View = {
        let StepReport.StepReport(x) = st;
        let rowCls = if (x#passed) "plain-step" else "plain-step plain-step-fail";
        View.li(Vector#{
            View.cls(rowCls),
            View.span(Vector#{ View.text(x#label) }),
            View.when(not x#passed, View.whenSome(x#detail, d ->
                View.span(Vector#{ View.cls("val-diff"), View.text(" — ${d}") })
            ))
        })
    }

    ///
    /// Wraps HTTP trace & native SVG sequence diagram inside an inert `<template class="trace-tpl">`
    /// so hundreds of specifications incur zero initial SVG DOM / layout cost until clicked.
    ///
    def renderHttpEvidenceDisclosure(exs: List[HttpExchange]): View = {
        let reqCount = List.length(exs);
        let noun = if (reqCount == 1) "1 HTTP request" else "${reqCount} HTTP requests";
        let mermaidSrc = TestSession.exchangesToMermaid(exs);
        let svgDiagram = TestSession.exchangesToSvg(exs);

        View.details(Vector#{
            View.cls("trace-block"),
            View.summary(Vector#{
                View.cls("trace-toggle"),
                View.span(Vector#{ View.cls("toggle-arrow"), View.text("▸") }),
                View.span(Vector#{ View.text(noun) })
            }),
            View.el("template", Vector#{
                View.cls("trace-tpl"),
                View.div(Vector#{
                    View.cls("trace-content"),
                    View.details(Vector#{
                        View.cls("seq-fold"),
                        View.summary(Vector#{
                            View.cls("trace-toggle"),
                            View.span(Vector#{ View.cls("toggle-arrow"), View.text("▸") }),
                            View.span(Vector#{ View.text("Sequence diagram") })
                        }),
                        View.figure(Vector#{
                            View.cls("figure-diagram"),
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
                        })
                    }),
                    View.ol(Vector#{
                        View.cls("ev-ledger"),
                        View.each(exs, ex -> {
                            let status = TestSession.exchangeStatus(ex);
                            let stCls = if (status >= 400) "ev-code code-fail" else "ev-code";
                            View.li(Vector#{
                                View.cls("ev-entry"),
                                View.span(Vector#{ View.cls("http-verb"), View.text("${TestSession.exchangeMethod(ex)}") }),
                                View.code(Vector#{ View.cls("ev-path"), View.text(TestSession.exchangePath(ex)) }),
                                View.span(Vector#{ View.cls(stCls), View.text("${status}") })
                            })
                        })
                    })
                })
            })
        })
    }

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
        "var scopeBtns=[].slice.call(document.querySelectorAll('[data-scope]'));" +
        "var chapters=[].slice.call(document.querySelectorAll('.chapter'));" +
        "var clauses=[].slice.call(document.querySelectorAll('.clause'));" +
        "var searchInp=document.getElementById('spec-search');" +
        "var tocInp=document.getElementById('toc-filter');" +
        "var toggleAllBtn=document.getElementById('btn-toggle-all');" +
        "var jumpFail=document.getElementById('btn-jump-fail');" +
        "var statusLine=document.getElementById('filter-status');" +
        "var statusTxt=document.getElementById('filter-status-txt');" +
        "var emptyBox=document.getElementById('empty-search');" +
        "var searchIndex=clauses.map(function(c){return (c.textContent||'').toLowerCase();});" +
        "var state={scope:'all',onlyFail:false,q:''};" +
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
        "var okS=(!state.onlyFail||c.dataset.status==='fail');" +
        "var okQ=(!state.q||searchIndex[idx].indexOf(state.q)!==-1);" +
        "var vis=(okS&&okQ);" +
        "c.style.display=vis?'':'none';" +
        "if(vis){chVisible++;shown++;}" +
        "});" +
        "ch.style.display=chVisible>0?'':'none';" +
        "});" +
        "var filtered=(state.scope!=='all'||state.onlyFail||!!state.q);" +
        "if(statusLine&&statusTxt){statusLine.hidden=!filtered;statusTxt.textContent='Showing '+shown+' of '+totalAll;}" +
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
        "if(jumpFail){jumpFail.addEventListener('click',function(){" +
        "state.onlyFail=!state.onlyFail;jumpFail.classList.toggle('active',state.onlyFail);setScope('all',false);});}" +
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
        "var resetBtn=document.getElementById('btn-reset-filters');" +
        "if(resetBtn){resetBtn.addEventListener('click',function(){" +
        "state={scope:'all',onlyFail:false,q:''};" +
        "if(searchInp)searchInp.value='';" +
        "if(jumpFail)jumpFail.classList.remove('active');" +
        "scopeBtns.forEach(function(b){b.classList.toggle('active',b.dataset.scope==='all');});" +
        "try{history.replaceState(null,'',location.pathname);}catch(e){}" +
        "apply();});}" +
        "document.addEventListener('keydown',function(e){" +
        "if(e.key==='/'&&document.activeElement!==searchInp&&document.activeElement!==tocInp&&!/INPUT|TEXTAREA/.test(document.activeElement.tagName)){" +
        "e.preventDefault();if(searchInp)searchInp.focus();}" +
        "else if(e.key==='Escape'&&document.activeElement===searchInp){searchInp.value='';state.q='';searchInp.blur();apply();}" +
        "});" +
        "window.addEventListener('beforeprint',function(){clauses.forEach(function(c){if(c.style.display!=='none')c.open=true;});});" +
        "if(location.hash&&/^#sec-\\d+$/.test(location.hash)){setScope(location.hash.slice(1),false);}" +
        "})();</script>"

    def monographCss(): String =
        ":root{" +
        "--bg:#faf9f6;--paper-tint:#f2efe9;" +
        "--border:rgba(24,24,22,0.09);--border-strong:rgba(24,24,22,0.2);--rule-heavy:rgba(24,24,22,0.75);" +
        "--text:#181816;--text-2:#524f49;--muted:#858078;" +
        "--accent:#b43a20;--pass:#1f6e43;--fail:#b43a20;" +
        "--font-serif:'Iowan Old Style','Charter','Palatino Linotype',Georgia,serif;" +
        "--font-sans:-apple-system,BlinkMacSystemFont,'Inter','Segoe UI',Helvetica,Arial,sans-serif;" +
        "--font-mono:'SF Mono','JetBrains Mono',ui-monospace,SFMono-Regular,Menlo,monospace;" +
        "}" +
        "@media(prefers-color-scheme:dark){:root{" +
        "--bg:#131311;--paper-tint:#1b1a17;" +
        "--border:rgba(236,233,225,0.09);--border-strong:rgba(236,233,225,0.2);--rule-heavy:rgba(236,233,225,0.72);" +
        "--text:#ece9e1;--text-2:#b0aba0;--muted:#7d786f;" +
        "--accent:#df6b4f;--pass:#58b683;--fail:#e06b54;" +
        "}}" +
        "*{box-sizing:border-box;}html{scroll-behavior:smooth;}" +
        "body{margin:0;background:var(--bg);color:var(--text);font-family:var(--font-sans);font-size:14.5px;line-height:1.6;-webkit-font-smoothing:antialiased;}" +
        ".monograph{display:grid;grid-template-columns:224px minmax(0,1fr);max-width:1060px;margin:0 auto;min-height:100vh;}" +
        ".monograph-single{display:block;max-width:760px;}" +
        ".index-col{border-right:1px solid var(--border);padding:48px 18px 48px 20px;}" +
        ".index-sticky{position:sticky;top:36px;max-height:calc(100vh - 72px);overflow-y:auto;display:flex;flex-direction:column;gap:18px;}" +
        ".toc-search{appearance:none;width:100%;background:none;border:none;border-bottom:1px solid var(--border);padding:4px 0;font-family:inherit;font-size:12.5px;color:var(--text);outline:none;}" +
        ".toc-search:focus{border-bottom-color:var(--text);}.toc-search::placeholder{color:var(--muted);}" +
        ".index-nav{display:flex;flex-direction:column;gap:2px;}" +
        ".idx-link{appearance:none;background:none;border:none;text-align:left;width:100%;font-family:inherit;display:flex;justify-content:space-between;align-items:baseline;gap:8px;padding:5px 0;color:var(--muted);font-size:13px;cursor:pointer;transition:color .12s;}" +
        ".idx-link:hover{color:var(--text);}.idx-link.active{color:var(--text);font-weight:600;}" +
        ".idx-title{overflow:hidden;text-overflow:ellipsis;white-space:nowrap;}" +
        ".idx-count{font-family:var(--font-mono);font-size:11px;color:var(--muted);font-variant-numeric:tabular-nums;}.idx-fail{color:var(--fail);font-weight:600;}" +
        ".export-nav{display:flex;gap:14px;padding-top:14px;border-top:1px solid var(--border);}" +
        ".exp-link{text-decoration:none;color:var(--muted);font-size:12.5px;transition:color .12s;}.exp-link:hover{color:var(--text);}" +
        ".sheet{min-width:0;}.sheet-inner{max-width:740px;padding:48px 48px 96px 52px;}" +
        ".monograph-single .sheet-inner{padding:48px 28px 96px;max-width:760px;}" +
        ".masthead{margin-bottom:36px;}" +
        ".masthead-title-row{display:flex;align-items:baseline;gap:12px;flex-wrap:wrap;}" +
        ".doc-title{margin:0;font-family:var(--font-serif);font-size:1.95rem;font-weight:600;letter-spacing:-0.02em;line-height:1.2;}" +
        ".stamp{font-family:var(--font-mono);font-size:10.5px;font-weight:600;letter-spacing:0.08em;}" +
        ".stamp-pass{color:var(--pass);}.stamp-fail{color:var(--fail);}.stamp-muted{color:var(--muted);}" +
        ".doc-lede{margin:6px 0 0;font-size:14.5px;color:var(--text-2);line-height:1.55;}" +
        ".summary-bar{display:flex;justify-content:space-between;align-items:baseline;gap:16px;flex-wrap:wrap;margin-top:18px;padding:10px 0;border-top:1px solid var(--border);border-bottom:1px solid var(--border);font-size:13px;color:var(--muted);}" +
        ".summary-stats{font-variant-numeric:tabular-nums;}" +
        ".summary-tools{display:flex;align-items:baseline;gap:14px;flex-wrap:wrap;}" +
        ".line-search{appearance:none;background:none;border:none;border-bottom:1px solid transparent;padding:2px 0;width:130px;font-family:inherit;font-size:13px;color:var(--text);outline:none;transition:border-color .12s,width .12s;}" +
        ".line-search:focus{border-bottom-color:var(--border-strong);width:170px;}.line-search::placeholder{color:var(--muted);}" +
        ".quiet-btn,.fail-filter-btn{appearance:none;background:none;border:none;padding:0;font-family:inherit;font-size:12.5px;color:var(--muted);cursor:pointer;}" +
        ".quiet-btn:hover{color:var(--text);}" +
        ".fail-filter-btn{color:var(--fail);font-weight:600;}.fail-filter-btn.active{text-decoration:underline;text-underline-offset:3px;}" +
        ".filter-status{display:flex;justify-content:space-between;align-items:center;padding:8px 0 0;font-size:12.5px;color:var(--muted);}" +
        ".chapter{margin-bottom:38px;}" +
        ".chapter-head{display:flex;justify-content:space-between;align-items:baseline;gap:12px;padding-bottom:8px;border-bottom:1px solid var(--border-strong);}" +
        ".chapter-title{margin:0;font-family:var(--font-serif);font-size:1.22rem;font-weight:600;letter-spacing:-0.01em;}" +
        ".chapter-fail{font-size:12px;font-weight:600;color:var(--fail);}" +
        ".clauses{display:flex;flex-direction:column;}" +
        ".clause{border-bottom:1px solid var(--border);}.clause:last-child{border-bottom:none;}" +
        ".clause.is-fail{padding-left:12px;border-left:2px solid var(--fail);}" +
        ".clause-head{display:grid;grid-template-columns:12px minmax(0,1fr) auto;align-items:baseline;gap:8px;padding:13px 0;cursor:pointer;list-style:none;user-select:none;}" +
        ".clause-head::-webkit-details-marker{display:none;}.clause-head:hover .clause-title{color:var(--text-2);}" +
        ".clause-chev{font-size:10px;color:var(--muted);transition:transform .12s;display:inline-block;}" +
        ".clause[open] > .clause-head .clause-chev,.appendix-fold[open] > .appendix-summary .clause-chev{transform:rotate(90deg);}" +
        ".clause-title{font-size:14.5px;font-weight:500;color:var(--text);line-height:1.4;}" +
        ".clause-status{font-size:12px;font-weight:600;}.st-fail{color:var(--fail);}" +
        ".clause-body{padding:0 0 20px 20px;}" +
        ".clause-rule,.clause-desc{margin:0 0 12px;font-size:13.5px;color:var(--text-2);line-height:1.55;}" +
        ".clause-fail-banner{margin:0 0 12px;padding:8px 12px;border-left:2px solid var(--fail);background:var(--paper-tint);font-family:var(--font-mono);font-size:12px;color:var(--fail);}" +
        ".spec-table-wrap{margin:4px 0 8px;overflow-x:auto;}" +
        ".spec-table{width:100%;border-collapse:collapse;font-size:13.5px;font-variant-numeric:tabular-nums;}" +
        ".spec-table th{text-align:left;padding:6px 14px 6px 0;font-size:11.5px;font-weight:500;color:var(--muted);border-bottom:1px solid var(--border-strong);}" +
        ".spec-table td{padding:7px 14px 7px 0;border-bottom:1px solid var(--border);vertical-align:baseline;color:var(--text);}" +
        ".spec-table tbody tr:last-child td{border-bottom:none;}" +
        ".spec-table th:last-child,.spec-table td:last-child{padding-right:0;}" +
        ".td-out{font-weight:500;}.td-out.muted{font-weight:400;color:var(--muted);}" +
        ".tr-fail td{background:var(--paper-tint);}.td-mark{color:var(--fail);font-weight:600;text-align:right;width:20px;}" +
        ".kv-sheet{display:flex;flex-direction:column;border-top:1px solid var(--border);margin:4px 0 6px;}" +
        ".kv-row{display:grid;grid-template-columns:minmax(160px,46%) minmax(0,1fr);gap:16px;align-items:baseline;padding:7px 0;border-bottom:1px solid var(--border);font-size:13.5px;}" +
        ".kv-row:last-child{border-bottom:none;}" +
        ".kv-key{color:var(--text-2);}" +
        ".kv-val{color:var(--text);font-weight:500;font-variant-numeric:tabular-nums;}" +
        ".kv-val.muted{color:var(--muted);font-weight:400;}" +
        ".val-bad,.val-diff{color:var(--fail);font-weight:500;}" +
        ".lifecycle-block{display:flex;flex-direction:column;gap:14px;margin:4px 0 8px;}" +
        ".plain-steps{margin:0;padding-left:18px;display:flex;flex-direction:column;gap:4px;color:var(--text-2);font-size:13.5px;}" +
        ".plain-step-fail{color:var(--fail);}" +
        ".trace-block,.seq-fold{margin-top:10px;}" +
        ".trace-toggle{display:inline-flex;align-items:center;gap:6px;cursor:pointer;list-style:none;font-size:12px;color:var(--muted);user-select:none;}" +
        ".trace-toggle::-webkit-details-marker{display:none;}.trace-toggle:hover{color:var(--text);}" +
        ".trace-block[open] > .trace-toggle .toggle-arrow,.seq-fold[open] > .trace-toggle .toggle-arrow{transform:rotate(90deg);display:inline-block;}" +
        ".trace-content{margin-top:8px;padding-left:14px;border-left:1px solid var(--border-strong);display:flex;flex-direction:column;gap:10px;}" +
        ".figure-diagram{margin:0;border:1px solid var(--border);background:var(--paper-tint);border-radius:2px;}" +
        ".figure-bar{display:flex;justify-content:space-between;align-items:center;padding:6px 12px;border-bottom:1px solid var(--border);}" +
        ".figure-cap{font-size:11px;color:var(--muted);}" +
        ".copy-link{appearance:none;background:none;border:none;padding:0;font-size:11.5px;color:var(--muted);cursor:pointer;}.copy-link:hover{color:var(--text);}" +
        ".figure-canvas{padding:12px;overflow-x:auto;display:flex;justify-content:center;}" +
        ".seq-svg{width:100%;height:auto;display:block;font-family:var(--font-sans);}" +
        ".ev-ledger{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:4px;}" +
        ".ev-entry{display:flex;align-items:baseline;gap:10px;font-size:12.5px;padding:2px 0;}" +
        ".http-verb{font-family:var(--font-mono);font-size:11px;color:var(--text-2);min-width:44px;}" +
        ".ev-path,.cov-path{font-family:var(--font-mono);font-size:12px;color:var(--text);}" +
        ".ev-code{font-family:var(--font-mono);font-size:11.5px;color:var(--muted);margin-left:auto;font-variant-numeric:tabular-nums;}.code-fail{color:var(--fail);}" +
        ".appendices{margin-top:44px;border-top:1px solid var(--border-strong);}" +
        ".appendix-fold{border-bottom:1px solid var(--border);}" +
        ".appendix-summary{display:grid;grid-template-columns:12px minmax(0,1fr) auto;align-items:baseline;gap:8px;padding:12px 0;cursor:pointer;list-style:none;font-size:13.5px;color:var(--text-2);user-select:none;}" +
        ".appendix-summary::-webkit-details-marker{display:none;}.appendix-summary:hover{color:var(--text);}" +
        ".appendix-count{font-size:12px;color:var(--muted);font-variant-numeric:tabular-nums;}" +
        ".appendix-body{padding:0 0 16px 20px;}" +
        ".cov-ledger{display:flex;flex-direction:column;}" +
        ".cov-row{display:grid;grid-template-columns:52px minmax(0,1fr) auto;align-items:baseline;gap:12px;padding:6px 0;border-bottom:1px solid var(--border);font-size:13px;}.cov-row:last-child{border-bottom:none;}" +
        ".cov-branches{display:flex;gap:8px;font-family:var(--font-mono);font-size:11.5px;color:var(--muted);font-variant-numeric:tabular-nums;}" +
        ".empty-note{padding:28px 0;color:var(--muted);}.muted{color:var(--muted);}" +
        "@media(max-width:820px){.monograph{grid-template-columns:1fr;}.index-col{border-right:none;border-bottom:1px solid var(--border);padding:20px;}.index-sticky{position:static;max-height:none;}.sheet-inner{padding:28px 20px 64px;}.kv-row{grid-template-columns:1fr;gap:2px;}}" +
        "@media print{.index-col,.summary-tools,.copy-link{display:none !important;}.monograph{display:block;max-width:none;}.sheet-inner{max-width:none;padding:0;}.clause{break-inside:avoid;}}"

}
