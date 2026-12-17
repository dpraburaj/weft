pub mod Weft.BehaviorUi {
    use Weft.App
    use Weft.Behavior
    use Weft.Behavior.{BehaviorRecord, BehaviorStep}
    use Weft.BehaviorUi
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
    use Weft.Url
    use Weft.View

    ///
    /// Configuration for the Living E2E Behavior Portal (`/_behaviors`) and OpenAPI / Swagger UI (`/_docs/swagger`).
    ///
    /// Zero custom JavaScript, server-rendered via `Weft.View`, and driven directly by `Weft.Behavior`
    /// records emitted during `flix test` — giving Product Managers, QA, and Engineering one live source of truth.
    ///
    pub enum BehaviorUi {
        case BehaviorUi({
            title        = String,
            version      = String,
            subtitle     = String,
            basePath     = String,
            docsPath     = String,
            behaviorsDir = String,
            endpoints    = List[EndpointMeta],
            navLinks     = List[(String, String)]
        })
    }

    // =========================================================================
    // Builder API
    // =========================================================================

    pub def make(title: String, version: String): BehaviorUi =
        BehaviorUi.BehaviorUi({
            title        = title,
            version      = version,
            subtitle     = "Every behavior below is automatically generated and verified by the live E2E test suite.",
            basePath     = "/_behaviors",
            docsPath     = "/_docs",
            behaviorsDir = Behavior.defaultDir(),
            endpoints    = Nil,
            navLinks     = Nil
        })

    pub def withSubtitle(subtitle: String, ui: BehaviorUi): BehaviorUi = {
        let BehaviorUi.BehaviorUi(r) = ui;
        BehaviorUi.BehaviorUi({ subtitle = subtitle | r })
    }

    pub def withBasePath(basePath: String, ui: BehaviorUi): BehaviorUi = {
        let BehaviorUi.BehaviorUi(r) = ui;
        BehaviorUi.BehaviorUi({ basePath = normalizePath(basePath) | r })
    }

    pub def withDocsPath(docsPath: String, ui: BehaviorUi): BehaviorUi = {
        let BehaviorUi.BehaviorUi(r) = ui;
        BehaviorUi.BehaviorUi({ docsPath = normalizePath(docsPath) | r })
    }

    pub def withBehaviorsDir(dir: String, ui: BehaviorUi): BehaviorUi = {
        let BehaviorUi.BehaviorUi(r) = ui;
        BehaviorUi.BehaviorUi({ behaviorsDir = dir | r })
    }

    pub def withEndpoints(eps: List[EndpointMeta], ui: BehaviorUi): BehaviorUi = {
        let BehaviorUi.BehaviorUi(r) = ui;
        BehaviorUi.BehaviorUi({ endpoints = List.append(r#endpoints, eps) | r })
    }

    pub def withRouter(router: Router[ef], ui: BehaviorUi): BehaviorUi =
        withEndpoints(Router.endpoints(router), ui)

    pub def withContractRouter(cr: ContractRouter[ef], ui: BehaviorUi): BehaviorUi =
        withEndpoints(ContractRouter.endpoints(cr), ui)

    pub def withNavLink(labelText: String, hrefUrl: String, ui: BehaviorUi): BehaviorUi = {
        let BehaviorUi.BehaviorUi(r) = ui;
        BehaviorUi.BehaviorUi({ navLinks = List.append(r#navLinks, (labelText, hrefUrl) :: Nil) | r })
    }

    // =========================================================================
    // App Wrapper (`/_behaviors`, `/_behaviors/spec.md`, `/_behaviors/report.json`, `/_docs/*`)
    // =========================================================================

    ///
    /// Wraps an `App[ef]` to serve the live PM/QA/Eng Behavior Portal at `<basePath>` (default `"/_behaviors"`),
    /// Markdown export (`<basePath>/spec.md`), JSON report (`<basePath>/report.json`), and OpenAPI 3.1 / Swagger UI
    /// (`<docsPath>/openapi.json`, `<docsPath>/swagger`).
    ///
    pub def serve(ui: BehaviorUi, inner: App[ef]): App[ef + IO] = {
        let BehaviorUi.BehaviorUi(r) = ui;
        let base = r#basePath;
        let docs = r#docsPath;
        let oaDoc = Endpoint.toOpenApi(r#title, r#version, r#endpoints);
        let oaJsonStr = Json.encode(OpenApi.toJson(oaDoc));
        let swaggerDoc = OpenApi.swaggerUiHtml(r#title, "${docs}/openapi.json");

        req -> {
            let m = Request.method(req);
            let p = Request.path(req);
            if (m == Method.Get and (p == base or p == "${base}/")) {
                let records = Behavior.loadAll(r#behaviorsDir);
                let qp = Request.queryParams(req);
                let areaFilter = Map.get("area", qp) |> Option.getWithDefault("") |> String.trim;
                let personaFilter = Map.get("persona", qp) |> Option.getWithDefault("") |> String.trim;
                let searchFilter = Map.get("q", qp) |> Option.getWithDefault("") |> String.trim;
                HtmlDoc.toResponse(renderPage(ui, records, areaFilter, personaFilter, searchFilter))
                    |> Response.withHeader("Cache-Control", "no-cache")
            } else if (m == Method.Get and p == "${base}/report.json") {
                let records = Behavior.loadAll(r#behaviorsDir);
                Json.toResponse(Behavior.reportJson(r#title, records))
                    |> Response.withHeader("Cache-Control", "no-cache")
            } else if (m == Method.Get and p == "${base}/spec.md") {
                let records = Behavior.loadAll(r#behaviorsDir);
                Response.text(Behavior.renderMarkdown(r#title, records))
                    |> Response.withHeader("Content-Type", "text/markdown; charset=utf-8")
                    |> Response.withHeader("Cache-Control", "no-cache")
            } else if (m == Method.Get and p == "${docs}/openapi.json") {
                Response.jsonString(oaJsonStr)
                    |> Response.withHeader("Cache-Control", "no-cache")
            } else if (m == Method.Get and p == "${docs}/swagger") {
                HtmlDoc.toResponse(swaggerDoc)
            } else {
                inner(req)
            }
        }
    }

    // =========================================================================
    // Pure HTML Rendering (`Weft.View`)
    // =========================================================================

    pub def renderPage(
        ui: BehaviorUi,
        allRecords: List[BehaviorRecord],
        areaFilter: String,
        personaFilter: String,
        searchFilter: String
    ): HtmlDoc = {
        let BehaviorUi.BehaviorUi(r) = ui;
        let areas = Behavior.distinctStrings(List.map(rec -> rec#area, allRecords));
        let personas = Behavior.distinctStrings(List.map(rec -> rec#persona, allRecords));
        let filtered = filterRecords(allRecords, areaFilter, personaFilter, searchFilter);
        let filteredAreas = Behavior.distinctStrings(List.map(rec -> rec#area, filtered));
        View.pageWithHead(
            "${r#title} — Living Behavior Specification",
            View.inlineStyle(portalCss()),
            View.div(Vector#{
                View.cls("wrap"),
                renderHeader(ui),
                renderSummaryStrip(allRecords, areas, personas),
                renderFilterBar(r#basePath, allRecords, areas, personas, areaFilter, personaFilter, searchFilter),
                renderAreaPills(r#basePath, allRecords, areas, areaFilter),
                renderBodyContent(r#basePath, allRecords, filtered, filteredAreas)
            })
        )
    }

    def renderHeader(ui: BehaviorUi): View = {
        let BehaviorUi.BehaviorUi(r) = ui;
        View.header(Vector#{
            View.cls("hero"),
            View.div(Vector#{
                View.div(Vector#{ View.cls("eyebrow"), View.text("LIVING E2E SPECIFICATION · PM · QA · ENGINEERING · v${r#version}") }),
                View.h1(Vector#{ View.text("${r#title} — Verified Behaviors") }),
                View.p(Vector#{ View.cls("subtitle"), View.text(r#subtitle) })
            }),
            View.nav(Vector#{
                View.cls("actions"),
                View.each(r#navLinks, match (lbl, u) -> View.a(Vector#{ View.cls("btn"), View.href(u), View.text(lbl) })),
                View.a(Vector#{ View.cls("btn"), View.href("${r#basePath}/spec.md"), View.text("Markdown Spec") }),
                View.a(Vector#{ View.cls("btn"), View.href("${r#basePath}/report.json"), View.text("JSON Report") }),
                View.when(not List.isEmpty(r#endpoints), View.a(Vector#{ View.cls("btn btn-primary"), View.href("${r#docsPath}/swagger"), View.text("Swagger UI") }))
            })
        })
    }

    def renderSummaryStrip(
        allRecords: List[BehaviorRecord],
        areas: List[String],
        personas: List[String]
    ): View = {
        let total = List.length(allRecords);
        let passing = List.count(Behavior.isPassing, allRecords);
        let pct = if (total == 0) 0 else (passing * 100) / total;
        let pureOk = List.count(rec -> rec#pureRan and rec#purePassed, allRecords);
        let realOk = List.count(rec -> rec#realRan and rec#realPassed, allRecords);
        let totalSteps = List.foldLeft((acc, rec) -> acc + List.length(rec#steps), 0, allRecords);
        View.section(Vector#{
            View.cls("kpi-grid"),
            kpiCard("Verified Behaviors", "${passing} / ${total}", "${pct}% passing across E2E suite", if (total > 0 and passing == total) "kpi-good" else ""),
            kpiCard("Verification Backends", "Pure ${pureOk} · Real ${realOk}", "Algebraic-effect handler parity", "kpi-accent"),
            kpiCard("Product Coverage", "${List.length(areas)} Areas", "${List.length(personas)} user personas covered", ""),
            kpiCard("Recorded HTTP Steps", "${totalSteps}", "Live end-to-end request traces", "")
        })
    }

    def kpiCard(labelText: String, valueText: String, footText: String, extraCls: String): View =
        View.div(Vector#{
            View.cls("kpi"),
            View.cls(extraCls),
            View.div(Vector#{ View.cls("kpi-label"), View.text(labelText) }),
            View.div(Vector#{ View.cls("kpi-val"), View.text(valueText) }),
            View.div(Vector#{ View.cls("kpi-foot"), View.text(footText) })
        })

    def renderFilterBar(
        basePath: String,
        allRecords: List[BehaviorRecord],
        areas: List[String],
        personas: List[String],
        areaFilter: String,
        personaFilter: String,
        searchFilter: String
    ): View = {
        let hasActive = not String.isEmpty(areaFilter) or not String.isEmpty(personaFilter) or not String.isEmpty(searchFilter);
        View.form(Vector#{
            View.cls("filters"),
            View.method("GET"),
            View.action(basePath),
            View.div(Vector#{
                View.cls("field grow"),
                View.label(Vector#{ View.for_("q"), View.text("Search Behaviors, Endpoints, or IDs") }),
                View.input(Vector#{
                    View.id("q"),
                    View.type_("search"),
                    View.name("q"),
                    View.value(searchFilter),
                    View.placeholder("Search by feature, route path, or behavior ID...")
                })
            }),
            View.div(Vector#{
                View.cls("field"),
                View.label(Vector#{ View.for_("area"), View.text("Business Area") }),
                View.select_(Vector#{
                    View.id("area"),
                    View.name("area"),
                    View.option(Vector#{ View.value(""), View.text("All Areas (${List.length(allRecords)})") }),
                    View.each(areas, a -> {
                        let cnt = List.count(rec -> rec#area == a, allRecords);
                        View.option(Vector#{
                            View.value(a),
                            View.when(a == areaFilter, View.selected()),
                            View.text("${a} (${cnt})")
                        })
                    })
                })
            }),
            View.div(Vector#{
                View.cls("field"),
                View.label(Vector#{ View.for_("persona"), View.text("Persona") }),
                View.select_(Vector#{
                    View.id("persona"),
                    View.name("persona"),
                    View.option(Vector#{ View.value(""), View.text("All Personas") }),
                    View.each(personas, p -> {
                        let cnt = List.count(rec -> rec#persona == p, allRecords);
                        View.option(Vector#{
                            View.value(p),
                            View.when(p == personaFilter, View.selected()),
                            View.text("${p} (${cnt})")
                        })
                    })
                })
            }),
            View.div(Vector#{
                View.cls("filter-btns"),
                View.button(Vector#{ View.cls("btn btn-primary"), View.type_("submit"), View.text("Apply") }),
                View.when(hasActive, View.a(Vector#{ View.cls("btn"), View.href(basePath), View.text("Reset") }))
            })
        })
    }

    def renderAreaPills(basePath: String, allRecords: List[BehaviorRecord], areas: List[String], activeArea: String): View =
        if (List.isEmpty(areas)) View.empty()
        else View.div(Vector#{
            View.cls("area-pills"),
            View.a(Vector#{
                View.cls("pill"),
                View.clsIf(String.isEmpty(activeArea), "pill-active"),
                View.href(basePath),
                View.text("All (${List.length(allRecords)})")
            }),
            View.each(areas, a -> {
                let cnt = List.count(rec -> rec#area == a, allRecords);
                let url = "${basePath}?area=" + Url.encode(a);
                View.a(Vector#{
                    View.cls("pill"),
                    View.clsIf(a == activeArea, "pill-active"),
                    View.href(url),
                    View.text("${a} (${cnt})")
                })
            })
        })

    def renderBodyContent(
        basePath: String,
        allRecords: List[BehaviorRecord],
        filtered: List[BehaviorRecord],
        filteredAreas: List[String]
    ): View =
        if (List.isEmpty(allRecords))
            View.section(Vector#{
                View.cls("empty-state"),
                View.h2(Vector#{ View.text("No E2E behavior records generated yet") }),
                View.p(Vector#{ View.text("Run your E2E test suite once to automatically populate the living specification:") }),
                View.pre(Vector#{ View.code(Vector#{ View.text("flix test") }) })
            })
        else if (List.isEmpty(filtered))
            View.section(Vector#{
                View.cls("empty-state"),
                View.h2(Vector#{ View.text("No behaviors match the current filter") }),
                View.p(Vector#{ View.a(Vector#{ View.href(basePath), View.text("Clear all filters") }) })
            })
        else
            View.main_(Vector#{
                View.each(filteredAreas, area -> {
                    let items = List.filter(rec -> rec#area == area, filtered);
                    renderAreaSection(area, items)
                })
            })

    def renderAreaSection(area: String, items: List[BehaviorRecord]): View =
        View.section(Vector#{
            View.cls("area-section"),
            View.div(Vector#{
                View.cls("area-header"),
                View.h2(Vector#{ View.text(area) }),
                View.span(Vector#{ View.cls("count-chip"), View.text("${List.length(items)} behaviors") })
            }),
            View.div(Vector#{
                View.cls("card-list"),
                View.each(items, renderBehaviorCard)
            })
        })

    def renderBehaviorCard(r: BehaviorRecord): View = {
        let passing = Behavior.isPassing(r);
        let stepCount = List.length(r#steps);
        View.article(Vector#{
            View.cls("card"),
            View.clsIf(not passing, "card-fail"),
            View.div(Vector#{
                View.cls("card-top"),
                View.div(Vector#{
                    View.cls("card-main"),
                    View.div(Vector#{
                        View.cls("card-meta-row"),
                        View.span(Vector#{ View.cls("persona-badge"), View.cls(personaClass(r#persona)), View.text(r#persona) }),
                        View.code(Vector#{ View.cls("test-id"), View.text(r#id) })
                    }),
                    View.h3(Vector#{ View.cls("card-title"), View.text(r#title) })
                }),
                View.div(Vector#{
                    View.cls("badges"),
                    renderBackendBadge("Pure", r#pureRan, r#purePassed, r#pureMs),
                    renderBackendBadge("Real", r#realRan, r#realPassed, r#realMs)
                })
            }),
            View.when(stepCount > 0, View.details(Vector#{
                View.cls("journey"),
                View.summary(Vector#{ View.text("Verified User Journey (${stepCount} HTTP steps)") }),
                renderStepsTable(r#steps)
            }))
        })
    }

    def renderBackendBadge(labelText: String, ran: Bool, passed: Bool, ms: Int64): View =
        if (not ran)
            View.span(Vector#{ View.cls("badge badge-muted"), View.text("${labelText} —") })
        else if (passed)
            View.span(Vector#{ View.cls("badge badge-pass"), View.text("${labelText} ✓ ${ms}ms") })
        else
            View.span(Vector#{ View.cls("badge badge-fail"), View.text("${labelText} ✗") })

    def renderStepsTable(steps: List[BehaviorStep]): View = {
        let indexed = List.zipWithIndex(steps);
        View.table(Vector#{
            View.cls("steps-table"),
            View.thead(Vector#{
                View.tr(Vector#{
                    View.thText("#"),
                    View.thText("Method"),
                    View.thText("Endpoint"),
                    View.thText("Status"),
                    View.thText("Time")
                })
            }),
            View.tbody(Vector#{
                View.each(indexed, match (idx, st) -> renderStepRow(idx + 1, st))
            })
        })
    }

    def renderStepRow(stepNum: Int32, st: BehaviorStep): View =
        View.tr(Vector#{
            View.td(Vector#{ View.cls("col-idx"), View.text("${stepNum}") }),
            View.td(Vector#{ View.span(Vector#{ View.cls("meth"), View.cls(methodClass(st#method)), View.text(st#method) }) }),
            View.td(Vector#{ View.code(Vector#{ View.cls("step-path"), View.text(st#path) }) }),
            View.td(Vector#{ View.span(Vector#{ View.cls("status-pill"), View.cls(statusClass(st#status)), View.text("${st#status}") }) }),
            View.td(Vector#{ View.cls("col-ms"), View.text("${st#durationMs}ms") })
        })

    // --- Helpers ---

    def normalizePath(p: String): String = {
        let trimmed = String.trim(p);
        let withLeading = if (String.startsWith({prefix = "/"}, trimmed)) trimmed else "/${trimmed}";
        if (String.length(withLeading) > 1 and String.endsWith({suffix = "/"}, withLeading))
            String.dropRight(1, withLeading)
        else withLeading
    }

    def filterRecords(
        records: List[BehaviorRecord],
        areaFilter: String,
        personaFilter: String,
        searchFilter: String
    ): List[BehaviorRecord] = {
        let needle = String.toLowerCase(searchFilter);
        List.filter(r -> {
            let areaOk = String.isEmpty(areaFilter) or r#area == areaFilter;
            let personaOk = String.isEmpty(personaFilter) or r#persona == personaFilter;
            let searchOk = if (String.isEmpty(needle)) true else matchesSearch(needle, r);
            areaOk and personaOk and searchOk
        }, records)
    }

    def matchesSearch(needle: String, r: BehaviorRecord): Bool =
        String.contains({substr = needle}, String.toLowerCase(r#title)) or
        String.contains({substr = needle}, String.toLowerCase(r#area)) or
        String.contains({substr = needle}, String.toLowerCase(r#persona)) or
        String.contains({substr = needle}, String.toLowerCase(r#id)) or
        List.exists(st -> String.contains({substr = needle}, String.toLowerCase(st#path)), r#steps)

    def personaClass(p: String): String = match p {
        case "Admin"      => "p-admin"
        case "API Client" => "p-api"
        case "Customer"   => "p-customer"
        case "Guest"      => "p-guest"
        case _            => "p-shopper"
    }

    def methodClass(m: String): String = match m {
        case "POST"   => "m-post"
        case "PUT"    => "m-put"
        case "PATCH"  => "m-put"
        case "DELETE" => "m-del"
        case _        => "m-get"
    }

    def statusClass(code: Int32): String =
        if (code >= 200 and code < 300) "st-2xx"
        else if (code >= 300 and code < 400) "st-3xx"
        else if (code >= 400 and code < 500) "st-4xx"
        else "st-5xx"

    def portalCss(): String =
        ":root{--bg:#f6f7f9;--card:#fff;--ink:#111827;--muted:#6b7280;--line:#e5e7eb;--accent:#0f766e;--pass-bg:#dcfce7;--pass-fg:#166534;--fail-bg:#fee2e2;--fail-fg:#991b1b;}" +
        "*{box-sizing:border-box}body{margin:0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Inter,Roboto,sans-serif;background:var(--bg);color:var(--ink);line-height:1.5}" +
        ".wrap{max-width:1180px;margin:0 auto;padding:28px 20px 64px}" +
        ".hero{display:flex;flex-wrap:wrap;justify-content:space-between;align-items:flex-start;gap:16px;margin-bottom:22px}" +
        ".eyebrow{font-size:11px;font-weight:700;letter-spacing:.08em;color:var(--accent);margin-bottom:6px}" +
        ".hero h1{margin:0 0 6px;font-size:26px;letter-spacing:-.02em}.subtitle{margin:0;color:var(--muted);max-width:660px;font-size:14px}" +
        ".actions{display:flex;flex-wrap:wrap;gap:8px}" +
        ".btn{display:inline-flex;align-items:center;padding:8px 13px;border-radius:8px;border:1px solid var(--line);background:var(--card);color:var(--ink);text-decoration:none;font-size:13px;font-weight:600;cursor:pointer}" +
        ".btn:hover{border-color:#cbd5e1;background:#f9fafb}.btn-primary{background:var(--accent);border-color:var(--accent);color:#fff}.btn-primary:hover{background:#0d655e}" +
        ".kpi-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:12px;margin-bottom:18px}" +
        ".kpi{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:15px 16px}" +
        ".kpi-good{border-left:4px solid #16a34a}.kpi-accent{border-left:4px solid var(--accent)}" +
        ".kpi-label{font-size:12px;color:var(--muted);font-weight:600;text-transform:uppercase;letter-spacing:.04em}" +
        ".kpi-val{font-size:22px;font-weight:700;margin:4px 0 2px}.kpi-foot{font-size:12px;color:var(--muted)}" +
        ".filters{display:flex;flex-wrap:wrap;gap:12px;align-items:flex-end;background:var(--card);border:1px solid var(--line);border-radius:12px;padding:14px 16px;margin-bottom:14px}" +
        ".field{display:flex;flex-direction:column;gap:4px;min-width:190px}.field.grow{flex:1 1 260px}" +
        ".field label{font-size:12px;font-weight:600;color:var(--muted)}" +
        ".field input,.field select{padding:8px 10px;border:1px solid var(--line);border-radius:8px;font-size:13px;background:#fff;color:var(--ink)}" +
        ".filter-btns{display:flex;gap:8px}" +
        ".area-pills{display:flex;flex-wrap:wrap;gap:8px;margin-bottom:22px}" +
        ".pill{padding:5px 11px;border-radius:999px;font-size:12px;font-weight:600;text-decoration:none;background:var(--card);border:1px solid var(--line);color:var(--ink)}" +
        ".pill-active{background:var(--ink);border-color:var(--ink);color:#fff}" +
        ".area-section{margin-bottom:26px}.area-header{display:flex;align-items:center;gap:10px;margin-bottom:10px}" +
        ".area-header h2{margin:0;font-size:18px}.count-chip{font-size:12px;font-weight:600;color:var(--muted);background:#e5e7eb;padding:2px 9px;border-radius:999px}" +
        ".card-list{display:flex;flex-direction:column;gap:10px}" +
        ".card{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:14px 16px}" +
        ".card-fail{border-left:4px solid #dc2626}.card-top{display:flex;flex-wrap:wrap;justify-content:space-between;gap:12px;align-items:flex-start}" +
        ".card-main{flex:1 1 420px}.card-meta-row{display:flex;flex-wrap:wrap;align-items:center;gap:8px;margin-bottom:5px}" +
        ".card-title{margin:0;font-size:15px;font-weight:600;color:var(--ink)}" +
        ".test-id{font-size:11px;color:var(--muted);background:#f3f4f6;padding:2px 6px;border-radius:5px}" +
        ".persona-badge{font-size:11px;font-weight:700;padding:2px 8px;border-radius:999px}" +
        ".p-shopper{background:#e0f2fe;color:#075985}.p-customer{background:#ede9fe;color:#5b21b6}.p-guest{background:#fef3c7;color:#92400e}.p-admin{background:#fce7f3;color:#9d174d}.p-api{background:#e0e7ff;color:#3730a3}" +
        ".badges{display:flex;flex-wrap:wrap;gap:6px}.badge{font-size:12px;font-weight:600;padding:3px 9px;border-radius:999px;white-space:nowrap}" +
        ".badge-pass{background:var(--pass-bg);color:var(--pass-fg)}.badge-fail{background:var(--fail-bg);color:var(--fail-fg)}.badge-muted{background:#f3f4f6;color:var(--muted)}" +
        ".journey{margin-top:10px;border-top:1px dashed var(--line);padding-top:8px}" +
        ".journey summary{cursor:pointer;font-size:12px;font-weight:600;color:var(--accent);user-select:none}" +
        ".steps-table{width:100%;border-collapse:collapse;margin-top:8px;font-size:12px}" +
        ".steps-table th,.steps-table td{text-align:left;padding:5px 8px;border-bottom:1px solid #f1f5f9}" +
        ".steps-table th{color:var(--muted);font-weight:600}.col-idx,.col-ms{color:var(--muted);width:48px;white-space:nowrap}" +
        ".meth{font-size:11px;font-weight:700;padding:1px 6px;border-radius:4px}.m-get{background:#dbeafe;color:#1e40af}.m-post{background:#dcfce7;color:#166534}.m-put{background:#fef3c7;color:#92400e}.m-del{background:#fee2e2;color:#991b1b}" +
        ".step-path{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:12px;word-break:break-all}" +
        ".status-pill{font-weight:700;padding:1px 6px;border-radius:4px;font-size:11px}.st-2xx{background:#dcfce7;color:#166534}.st-3xx{background:#e0f2fe;color:#075985}.st-4xx{background:#fef3c7;color:#92400e}.st-5xx{background:#fee2e2;color:#991b1b}" +
        ".empty-state{background:var(--card);border:1px dashed #cbd5e1;border-radius:12px;padding:32px;text-align:center}" +
        ".empty-state pre{display:inline-block;background:#111827;color:#f9fafb;padding:8px 16px;border-radius:8px}"
}
