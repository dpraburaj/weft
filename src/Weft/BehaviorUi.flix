pub mod Weft.BehaviorUi {
    use Weft.App
    use Weft.Behavior
    use Weft.Behavior.{BehaviorRecord, BehaviorStep}
    use Weft.BehaviorUi
    use Weft.Crypto
    use Weft.Endpoint
    use Weft.Endpoint.EndpointMeta
    use Weft.Json
    use Weft.Method
    use Weft.OpenApi
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Status
    use Weft.Url
    use Weft.View

    ///
    /// Configuration for the Living E2E Behavior Portal (`/_behaviors`) and OpenAPI / Swagger UI (`/_docs/swagger`).
    ///
    /// Calm, high-density left-sidebar workspace (zero custom JavaScript, server-rendered via `Weft.View`)
    /// driven directly by `Weft.Behavior` records emitted during `flix test`:
    /// - **Product Managers** see plain-English story steps and `✓` verified assertions at a glance.
    /// - **QA & Engineering** can expand any step's HTTP trace and inspect Request/Response payloads.
    ///
    pub enum BehaviorUi {
        case BehaviorUi({
            title         = String,
            version       = String,
            subtitle      = String,
            basePath      = String,
            docsPath      = String,
            behaviorsDir  = String,
            endpoints     = List[EndpointMeta],
            navLinks      = List[(String, String)],
            stepHumanizer = (String, String) -> Option[String],
            guard         = Request -> Option[Response]
        })
    }

    type alias StoryGroup = {
        label      = String,
        steps      = List[BehaviorStep],
        assertions = List[String],
        totalMs    = Int64
    }

    // =========================================================================
    // Builder API
    // =========================================================================

    pub def make(title: String, version: String): BehaviorUi =
        BehaviorUi.BehaviorUi({
            title         = title,
            version       = version,
            subtitle      = "Every behavior, step, and assertion below is automatically proven by the live E2E test suite.",
            basePath      = "/_behaviors",
            docsPath      = "/_docs",
            behaviorsDir  = Behavior.defaultDir(),
            endpoints     = Nil,
            navLinks      = Nil,
            stepHumanizer = (_, _) -> None,
            guard         = _ -> None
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

    pub def withNavLink(labelText: String, hrefUrl: String, ui: BehaviorUi): BehaviorUi = {
        let BehaviorUi.BehaviorUi(r) = ui;
        BehaviorUi.BehaviorUi({ navLinks = List.append(r#navLinks, (labelText, hrefUrl) :: Nil) | r })
    }

    ///
    /// Supplies an optional application-specific fallback labeler `(method, pathOnly) -> Option[String]`
    /// for HTTP steps that were not wrapped inside an explicit `Behavior.action(...)`.
    ///
    pub def withStepHumanizer(humanizer: (String, String) -> Option[String], ui: BehaviorUi): BehaviorUi = {
        let BehaviorUi.BehaviorUi(r) = ui;
        BehaviorUi.BehaviorUi({ stepHumanizer = humanizer | r })
    }

    ///
    /// Attaches an authentication/authorization guard enforced on all portal and docs routes
    /// (`/_behaviors`, `/_behaviors/report.json`, `/_behaviors/spec.md`, `/_docs/openapi.json`,
    /// `/_docs/swagger`). Return `Some(resp)` to deny access, or `None` to allow.
    /// Does not affect requests passed through to `inner`.
    ///
    pub def withGuard(guard: Request -> Option[Response], ui: BehaviorUi): BehaviorUi = {
        let BehaviorUi.BehaviorUi(r) = ui;
        BehaviorUi.BehaviorUi({ guard = guard | r })
    }

    ///
    /// Protects all portal and docs routes with a constant-time `Authorization: Bearer <token>` check.
    /// Empty tokens always deny with `401 Unauthorized`.
    ///
    pub def withBearerToken(token: String, ui: BehaviorUi): BehaviorUi =
        withGuard(req -> {
            let unauthorized = Response.text("Unauthorized")
                |> Response.withStatus(Status.unauthorized())
                |> Response.withHeader("WWW-Authenticate", "Bearer");
            if (String.isEmpty(token)) Some(unauthorized)
            else match Request.header("Authorization", req) {
                case Some(authHdr) if String.startsWith({prefix = "Bearer "}, authHdr) =>
                    let supplied = String.drop(7, authHdr);
                    if (Crypto.constantTimeEq(token, supplied)) None
                    else Some(unauthorized)
                case _ => Some(unauthorized)
            }
        }, ui)

    // =========================================================================
    // App Wrapper (`/_behaviors`, `/_behaviors/spec.md`, `/_behaviors/report.json`, `/_docs/*`)
    // =========================================================================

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
            let isPortalRoute =
                m == Method.Get and (
                    p == base or p == "${base}/" or
                    p == "${base}/report.json" or
                    p == "${base}/spec.md" or
                    p == "${docs}/openapi.json" or
                    p == "${docs}/swagger"
                );
            if (not isPortalRoute) {
                inner(req)
            } else {
                match r#guard(req) {
                    case Some(denied) => denied
                    case None =>
                        if (p == base or p == "${base}/") {
                            let records = Behavior.loadAll(r#behaviorsDir);
                            let qp = Request.queryParams(req);
                            let areaFilter = Map.get("area", qp) |> Option.getWithDefault("") |> String.trim;
                            let personaFilter = Map.get("persona", qp) |> Option.getWithDefault("") |> String.trim;
                            let searchFilter = Map.get("q", qp) |> Option.getWithDefault("") |> String.trim;
                            View.toResponse(renderPage(ui, records, areaFilter, personaFilter, searchFilter))
                                |> Response.withHeader("Cache-Control", "no-cache")
                        } else if (p == "${base}/report.json") {
                            let records = Behavior.loadAll(r#behaviorsDir);
                            Json.toResponse(Behavior.reportJson(r#title, records))
                                |> Response.withHeader("Cache-Control", "no-cache")
                        } else if (p == "${base}/spec.md") {
                            let records = Behavior.loadAll(r#behaviorsDir);
                            Response.text(Behavior.renderMarkdown(r#title, records))
                                |> Response.withHeader("Content-Type", "text/markdown; charset=utf-8")
                                |> Response.withHeader("Cache-Control", "no-cache")
                        } else if (p == "${docs}/openapi.json") {
                            Response.jsonString(oaJsonStr)
                                |> Response.withHeader("Cache-Control", "no-cache")
                        } else {
                            View.toResponse(swaggerDoc)
                        }
                }
            }
        }
    }

    // =========================================================================
    // Calm Left-Sidebar Workspace Rendering (`Weft.View`, Zero JS)
    // =========================================================================

    pub def renderPage(
        ui: BehaviorUi,
        allRecords: List[BehaviorRecord],
        areaFilter: String,
        personaFilter: String,
        searchFilter: String
    ): View = {
        let BehaviorUi.BehaviorUi(r) = ui;
        let areas = Behavior.distinctStrings(List.map(rec -> rec#area, allRecords));
        let personas = Behavior.distinctStrings(List.map(rec -> rec#persona, allRecords));
        let filtered = filterRecords(allRecords, areaFilter, personaFilter, searchFilter);
        let filteredAreas = Behavior.distinctStrings(List.map(rec -> rec#area, filtered));
        View.pageWithHead(
            "${r#title} — Living Behavior Specification",
            View.inlineStyle(portalCss()),
            View.div(Vector#{
                View.cls("beh-shell"),
                renderSidebar(ui, allRecords, areas, personas, areaFilter, personaFilter, searchFilter),
                View.div(Vector#{
                    View.cls("beh-workspace"),
                    renderTopbar(ui, areaFilter, personaFilter, searchFilter),
                    View.main_(Vector#{
                        View.cls("beh-main"),
                        renderPageHeading(ui, areaFilter, personaFilter, searchFilter, List.length(filtered)),
                        renderSummaryStrip(allRecords, areas, personas),
                        renderBodyContent(r#basePath, r#stepHumanizer, allRecords, filtered, filteredAreas)
                    })
                })
            })
        )
    }

    def renderSidebar(
        ui: BehaviorUi,
        allRecords: List[BehaviorRecord],
        areas: List[String],
        personas: List[String],
        areaFilter: String,
        personaFilter: String,
        searchFilter: String
    ): View = {
        let BehaviorUi.BehaviorUi(r) = ui;
        let total = List.length(allRecords);
        let passing = List.count(Behavior.isPassing, allRecords);
        let pureOk = List.count(rec -> rec#pureRan and rec#purePassed, allRecords);
        let realOk = List.count(rec -> rec#realRan and rec#realPassed, allRecords);
        View.aside(Vector#{
            View.cls("beh-sidebar"),
            View.div(Vector#{
                View.cls("beh-brand-wrap"),
                View.a(Vector#{
                    View.cls("beh-brand"),
                    View.href(r#basePath),
                    View.div(Vector#{ View.cls("beh-brand-mark"), View.text("B") }),
                    View.div(Vector#{
                        View.div(Vector#{ View.cls("beh-brand-name"), View.text(r#title) }),
                        View.div(Vector#{ View.cls("beh-brand-sub"), View.text("Verified Behaviors · v${r#version}") })
                    })
                })
            }),
            View.nav(Vector#{
                View.cls("beh-nav"),
                View.div(Vector#{ View.cls("beh-nav-section"), View.text("Business Areas") }),
                navItem(
                    "All Behaviors",
                    buildFilterUrl(r#basePath, "", personaFilter, searchFilter),
                    String.isEmpty(areaFilter),
                    Some("${total}")
                ),
                View.each(areas, a -> {
                    let cnt = List.count(rec -> rec#area == a, allRecords);
                    navItem(
                        a,
                        buildFilterUrl(r#basePath, a, personaFilter, searchFilter),
                        a == areaFilter,
                        Some("${cnt}")
                    )
                }),
                View.when(not List.isEmpty(personas), View.frag(Vector#{
                    View.div(Vector#{ View.cls("beh-nav-section"), View.text("Personas") }),
                    navItem(
                        "All Personas",
                        buildFilterUrl(r#basePath, areaFilter, "", searchFilter),
                        String.isEmpty(personaFilter),
                        None
                    ),
                    View.each(personas, p -> {
                        let cnt = List.count(rec -> rec#persona == p, allRecords);
                        navItem(
                            p,
                            buildFilterUrl(r#basePath, areaFilter, p, searchFilter),
                            p == personaFilter,
                            Some("${cnt}")
                        )
                    })
                })),
                View.div(Vector#{ View.cls("beh-nav-section"), View.text("Exports & Docs") }),
                navItem("Markdown Spec", "${r#basePath}/spec.md", false, None),
                navItem("JSON Report", "${r#basePath}/report.json", false, None),
                View.when(not List.isEmpty(r#endpoints), View.frag(Vector#{
                    navItem("Swagger UI", "${r#docsPath}/swagger", false, None),
                    navItem("OpenAPI 3.1", "${r#docsPath}/openapi.json", false, None)
                })),
                View.when(not List.isEmpty(r#navLinks), View.frag(Vector#{
                    View.div(Vector#{ View.cls("beh-nav-section"), View.text("Application") }),
                    View.each(r#navLinks, match (lbl, u) -> navItem(lbl, u, false, None))
                }))
            }),
            View.div(Vector#{
                View.cls("beh-sidebar-footer"),
                View.div(Vector#{
                    View.cls("beh-foot-status"),
                    View.span(Vector#{
                        View.cls("foot-dot"),
                        View.clsIf(total > 0 and passing == total, "dot-ok"),
                        View.clsIf(total > 0 and passing < total, "dot-fail")
                    }),
                    View.span(Vector#{ View.cls("beh-foot-title"), View.text("${passing} / ${total} passing") })
                }),
                View.div(Vector#{ View.cls("beh-foot-sub"), View.text("Pure ${pureOk} · Real ${realOk}") })
            })
        })
    }

    def navItem(labelText: String, hrefUrl: String, isActive: Bool, countOpt: Option[String]): View =
        View.a(Vector#{
            View.cls("beh-nav-item"),
            View.clsIf(isActive, "active"),
            View.href(hrefUrl),
            View.span(Vector#{ View.cls("beh-nav-label"), View.text(labelText) }),
            View.whenSome(countOpt, cnt -> View.span(Vector#{ View.cls("beh-nav-count"), View.text(cnt) }))
        })

    def renderTopbar(
        ui: BehaviorUi,
        areaFilter: String,
        personaFilter: String,
        searchFilter: String
    ): View = {
        let BehaviorUi.BehaviorUi(r) = ui;
        let hasActive = not String.isEmpty(areaFilter) or not String.isEmpty(personaFilter) or not String.isEmpty(searchFilter);
        let crumbLabel = if (String.isEmpty(areaFilter)) "All Behaviors" else areaFilter;
        View.header(Vector#{
            View.cls("beh-topbar"),
            View.div(Vector#{
                View.cls("beh-topbar-left"),
                View.a(Vector#{ View.cls("beh-crumb"), View.href(r#basePath), View.text(r#title) }),
                View.span(Vector#{ View.cls("beh-crumb-sep"), View.text("/") }),
                View.span(Vector#{ View.cls("beh-crumb-curr"), View.text(crumbLabel) }),
                View.when(not String.isEmpty(personaFilter), View.span(Vector#{
                    View.cls("persona-badge"),
                    View.cls(personaClass(personaFilter)),
                    View.text(personaFilter)
                }))
            }),
            View.form(Vector#{
                View.cls("beh-search-form"),
                View.method("GET"),
                View.action(r#basePath),
                View.when(not String.isEmpty(areaFilter), View.input(Vector#{ View.type_("hidden"), View.name("area"), View.value(areaFilter) })),
                View.when(not String.isEmpty(personaFilter), View.input(Vector#{ View.type_("hidden"), View.name("persona"), View.value(personaFilter) })),
                View.input(Vector#{
                    View.cls("beh-search-input"),
                    View.type_("search"),
                    View.name("q"),
                    View.value(searchFilter),
                    View.placeholder("Search behaviors, steps, assertions...")
                }),
                View.button(Vector#{ View.cls("beh-btn-primary"), View.type_("submit"), View.text("Search") }),
                View.when(hasActive, View.a(Vector#{ View.cls("beh-btn-secondary"), View.href(r#basePath), View.text("Reset") }))
            })
        })
    }

    def renderPageHeading(
        ui: BehaviorUi,
        areaFilter: String,
        personaFilter: String,
        searchFilter: String,
        shownCount: Int32
    ): View = {
        let BehaviorUi.BehaviorUi(r) = ui;
        let heading = if (String.isEmpty(areaFilter)) "${r#title} — Verified Behaviors" else areaFilter;
        let filterNote =
            if (String.isEmpty(personaFilter) and String.isEmpty(searchFilter)) r#subtitle
            else "Showing ${shownCount} matching behaviors.";
        View.div(Vector#{
            View.cls("beh-page-head"),
            View.h1(Vector#{ View.text(heading) }),
            View.p(Vector#{ View.cls("beh-subtitle"), View.text(filterNote) })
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
        let totalAssertions = List.foldLeft((acc, rec) -> acc + countAssertions(rec#steps), 0, allRecords);
        let anyPure = List.exists(rec -> rec#pureRan, allRecords);
        let backendKpi =
            if (anyPure) kpiCard("Backends", "Pure ${pureOk} · Real ${realOk}", "Dual-handler parity")
            else kpiCard("Backends", "Real ${realOk} / ${total}", "Live database verified");
        View.section(Vector#{
            View.cls("kpi-grid"),
            kpiCard("Verified Behaviors", "${passing} / ${total}", "${pct}% passing"),
            backendKpi,
            kpiCard("Verified Assertions", "${totalAssertions}", "Across ${totalSteps} HTTP calls"),
            kpiCard("Coverage", "${List.length(areas)} Areas", "${List.length(personas)} personas")
        })
    }

    def kpiCard(labelText: String, valueText: String, footText: String): View =
        View.div(Vector#{
            View.cls("kpi"),
            View.div(Vector#{ View.cls("kpi-label"), View.text(labelText) }),
            View.div(Vector#{ View.cls("kpi-val"), View.text(valueText) }),
            View.div(Vector#{ View.cls("kpi-foot"), View.text(footText) })
        })

    def renderBodyContent(
        basePath: String,
        humanizer: (String, String) -> Option[String],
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
                View.p(Vector#{ View.a(Vector#{ View.cls("beh-btn-secondary"), View.href(basePath), View.text("Clear all filters") }) })
            })
        else
            View.div(Vector#{
                View.each(filteredAreas, area -> {
                    let items = List.filter(rec -> rec#area == area, filtered);
                    renderAreaSection(humanizer, area, items)
                })
            })

    def renderAreaSection(
        humanizer: (String, String) -> Option[String],
        area: String,
        items: List[BehaviorRecord]
    ): View =
        View.section(Vector#{
            View.cls("area-section"),
            View.div(Vector#{
                View.cls("area-header"),
                View.h2(Vector#{ View.text(area) }),
                View.span(Vector#{ View.cls("count-chip"), View.text("${List.length(items)}") })
            }),
            View.div(Vector#{
                View.cls("card-list"),
                View.each(items, renderBehaviorCard(humanizer))
            })
        })

    // =========================================================================
    // Behavior Card: PM Story + Assertions + Expandable QA/Eng HTTP Trace
    // =========================================================================

    def renderBehaviorCard(humanizer: (String, String) -> Option[String], r: BehaviorRecord): View = {
        let passing = Behavior.isPassing(r);
        let stepCount = List.length(r#steps);
        let assertionCount = countAssertions(r#steps);
        let hasNamedStages = List.exists(st -> not String.isEmpty(st#stage), r#steps);
        let storyGroups = if (hasNamedStages) groupByStage(humanizer, r#steps) else Nil;
        let journeyLabel =
            if (hasNamedStages) {
                let nStages = List.length(storyGroups);
                let aPart = if (assertionCount > 0) " · ${assertionCount} assertions" else "";
                "Story & Verification (${nStages} steps${aPart} · ${stepCount} HTTP calls)"
            } else if (assertionCount > 0) {
                "Verified User Journey (${stepCount} HTTP steps · ${assertionCount} assertions)"
            } else {
                "Verified User Journey (${stepCount} HTTP steps)"
            };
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
                View.summary(Vector#{ View.text(journeyLabel) }),
                if (hasNamedStages) renderStoryGroups(humanizer, storyGroups)
                else renderStepsList(humanizer, r#steps)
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

    // --- Mode A: Grouped Plain-English PM Story Steps ---

    def renderStoryGroups(humanizer: (String, String) -> Option[String], groups: List[StoryGroup]): View = {
        let indexed = List.zipWithIndex(groups);
        View.div(Vector#{
            View.cls("story-list"),
            View.each(indexed, match (idx, g) -> renderStoryGroup(humanizer, idx + 1, g))
        })
    }

    def renderStoryGroup(humanizer: (String, String) -> Option[String], num: Int32, g: StoryGroup): View = {
        let reqCount = List.length(g#steps);
        let reqWord = if (reqCount == 1) "request" else "requests";
        let displayChecks = prioritizeAssertions(g#assertions);
        View.div(Vector#{
            View.cls("story-step"),
            View.div(Vector#{
                View.cls("story-step-head"),
                View.span(Vector#{ View.cls("story-num"), View.text("${num}") }),
                View.span(Vector#{ View.cls("story-label"), View.text(g#label) }),
                View.span(Vector#{ View.cls("story-meta"), View.text("${reqCount} ${reqWord} · ${g#totalMs}ms") })
            }),
            View.div(Vector#{
                View.cls("story-subblock"),
                View.div(Vector#{ View.cls("story-subhead"), View.text("What happened") }),
                View.ul(Vector#{
                    View.cls("action-list"),
                    View.each(g#steps, st -> {
                        let desc = humanizeHttpStep(humanizer, st#method, st#path);
                        let inputs = formatActionInputs(st#method, st#path, st#reqBody);
                        View.li(Vector#{
                            View.cls("action-item"),
                            View.span(Vector#{ View.cls("action-arrow"), View.text("→") }),
                            View.span(Vector#{ View.cls("action-desc"), View.text(desc) }),
                            View.when(not List.isEmpty(inputs), View.span(Vector#{
                                View.cls("input-chips"),
                                View.each(inputs, match (k, v) ->
                                    View.span(Vector#{
                                        View.cls("input-chip"),
                                        View.span(Vector#{ View.cls("input-k"), View.text("${k}:") }),
                                        View.span(Vector#{ View.cls("input-v"), View.text(v) })
                                    })
                                )
                            })),
                            View.when(not String.isEmpty(st#resLocation), View.span(Vector#{
                                View.cls("action-redir"),
                                View.text("→ ${st#resLocation}")
                            })),
                            View.when(st#status >= 400, View.span(Vector#{
                                View.cls("status-pill"),
                                View.cls(statusClass(st#status)),
                                View.text("${st#status}")
                            }))
                        })
                    })
                })
            }),
            View.when(not List.isEmpty(displayChecks), View.div(Vector#{
                View.cls("story-subblock"),
                View.div(Vector#{ View.cls("story-subhead"), View.text("Verified") }),
                View.ul(Vector#{
                    View.cls("assert-list"),
                    View.each(displayChecks, a ->
                        View.li(Vector#{
                            View.cls("assert-item"),
                            View.span(Vector#{ View.cls("check-icon"), View.text("✓") }),
                            View.span(Vector#{ View.text(a) })
                        })
                    )
                })
            })),
            View.details(Vector#{
                View.cls("trace-details"),
                View.summary(Vector#{ View.text("Technical HTTP Trace (${reqCount} ${reqWord})") }),
                renderStepsList(humanizer, g#steps)
            })
        })
    }

    // --- Mode B: Auto-Labeled Steps + Verified Assertions + Payload Inspector ---

    def renderStepsList(humanizer: (String, String) -> Option[String], steps: List[BehaviorStep]): View = {
        let indexed = List.zipWithIndex(steps);
        View.div(Vector#{
            View.cls("steps-wrap"),
            View.div(Vector#{
                View.cls("steps-head"),
                View.span(Vector#{ View.cls("col-idx"), View.text("#") }),
                View.span(Vector#{ View.cls("col-meth"), View.text("Method") }),
                View.span(Vector#{ View.cls("col-path"), View.text("Action & Endpoint") }),
                View.span(Vector#{ View.cls("col-status"), View.text("Status") }),
                View.span(Vector#{ View.cls("col-ms"), View.text("Time") })
            }),
            View.each(indexed, match (idx, st) -> renderStepItem(humanizer, idx + 1, st))
        })
    }

    def renderStepItem(humanizer: (String, String) -> Option[String], stepNum: Int32, st: BehaviorStep): View = {
        let hasPayload =
            not String.isEmpty(st#reqBody) or
            not String.isEmpty(st#resLocation) or
            not String.isEmpty(st#resBody);
        let hasAssertions = not List.isEmpty(st#assertions);
        let humanLabel = humanizeHttpStep(humanizer, st#method, st#path);
        let inputs = formatActionInputs(st#method, st#path, st#reqBody);
        View.div(Vector#{
            View.cls("step-item"),
            View.div(Vector#{
                View.cls("step-row"),
                View.span(Vector#{ View.cls("col-idx"), View.text("${stepNum}") }),
                View.span(Vector#{ View.cls("col-meth"), View.span(Vector#{ View.cls("meth"), View.cls(methodClass(st#method)), View.text(st#method) }) }),
                View.div(Vector#{
                    View.cls("col-path"),
                    View.span(Vector#{ View.cls("step-human"), View.text(humanLabel) }),
                    View.code(Vector#{ View.cls("step-path"), View.text(st#path) }),
                    View.when(not String.isEmpty(st#resLocation), View.span(Vector#{ View.cls("redir-hint"), View.text("→ ${st#resLocation}") }))
                }),
                View.span(Vector#{ View.cls("col-status"), View.span(Vector#{ View.cls("status-pill"), View.cls(statusClass(st#status)), View.text("${st#status}") }) }),
                View.span(Vector#{ View.cls("col-ms"), View.text("${st#durationMs}ms") })
            }),
            View.when(not List.isEmpty(inputs), View.div(Vector#{
                View.cls("step-inputs"),
                View.each(inputs, match (k, v) ->
                    View.span(Vector#{
                        View.cls("input-chip"),
                        View.span(Vector#{ View.cls("input-k"), View.text("${k}:") }),
                        View.span(Vector#{ View.cls("input-v"), View.text(v) })
                    })
                )
            })),
            View.when(hasAssertions, View.ul(Vector#{
                View.cls("step-asserts"),
                View.each(st#assertions, a ->
                    View.li(Vector#{
                        View.cls("assert-item"),
                        View.span(Vector#{ View.cls("check-icon"), View.text("✓") }),
                        View.span(Vector#{ View.text(a) })
                    })
                )
            })),
            View.when(hasPayload, renderStepPayloadToggle(st))
        })
    }

    def renderStepPayloadToggle(st: BehaviorStep): View = {
        let hasReq = not String.isEmpty(st#reqBody);
        let hasLoc = not String.isEmpty(st#resLocation);
        let hasRes = not String.isEmpty(st#resBody);
        let summaryLabel =
            if (hasReq and hasRes) "Req & Res"
            else if (hasReq and hasLoc) "Req & Redirect"
            else if (hasReq) "Request"
            else if (hasLoc and not hasRes) "Redirect"
            else "Response";
        View.details(Vector#{
            View.cls("payload-details"),
            View.summary(Vector#{ View.text(summaryLabel) }),
            View.div(Vector#{
                View.cls("payload-grid"),
                View.when(hasReq, View.div(Vector#{
                    View.cls("payload-pane"),
                    View.div(Vector#{ View.cls("payload-label"), View.text("Request Body") }),
                    View.pre(Vector#{ View.code(Vector#{ View.text(Behavior.redactPayload("", st#reqBody)) }) })
                })),
                View.when(hasLoc or hasRes, View.div(Vector#{
                    View.cls("payload-pane"),
                    View.div(Vector#{
                        View.cls("payload-label"),
                        View.text(if (String.isEmpty(st#resContentType)) "Response" else "Response (${st#resContentType})")
                    }),
                    View.when(hasLoc, View.div(Vector#{
                        View.cls("payload-loc"),
                        View.text("Location: ${st#resLocation}")
                    })),
                    View.when(hasRes, View.pre(Vector#{ View.code(Vector#{ View.text(Behavior.redactPayload(st#resContentType, st#resBody)) }) }))
                }))
            })
        })
    }

    // =========================================================================
    // Story Grouping, Assertion Filtering & Human-Readable Step Synthesis
    // =========================================================================

    def countAssertions(steps: List[BehaviorStep]): Int32 =
        List.foldLeft((acc, st) -> acc + List.length(st#assertions), 0, steps)

    def isRoutineStatusAssertion(s: String): Bool =
        s == "Status is 200 OK" or s == "Status is 303 See Other"

    def prioritizeAssertions(xs: List[String]): List[String] = {
        let dedup = Behavior.distinctStrings(xs);
        let rich = List.filter(a -> not isRoutineStatusAssertion(a), dedup);
        if (List.isEmpty(rich)) dedup else rich
    }

    def groupByStage(
        humanizer: (String, String) -> Option[String],
        steps: List[BehaviorStep]
    ): List[StoryGroup] = {
        def pushStep(acc: List[StoryGroup], st: BehaviorStep): List[StoryGroup] = {
            let lbl = if (String.isEmpty(st#stage)) humanizeHttpStep(humanizer, st#method, st#path) else st#stage;
            match acc {
                case cur :: rest if not String.isEmpty(st#stage) and cur#label == lbl =>
                    let merged: StoryGroup = {
                        label      = cur#label,
                        steps      = List.append(cur#steps, st :: Nil),
                        assertions = Behavior.distinctStrings(List.append(cur#assertions, st#assertions)),
                        totalMs    = cur#totalMs + st#durationMs
                    };
                    merged :: rest
                case _ =>
                    let fresh: StoryGroup = {
                        label      = lbl,
                        steps      = st :: Nil,
                        assertions = Behavior.distinctStrings(st#assertions),
                        totalMs    = st#durationMs
                    };
                    fresh :: acc
            }
        };
        List.foldLeft(pushStep, Nil, steps) |> List.reverse
    }

    def humanizeHttpStep(
        humanizer: (String, String) -> Option[String],
        method: String,
        fullPath: String
    ): String = {
        let pathOnly = match String.indexOf({substr = "?"}, fullPath) {
            case Some(i) => String.sliceLeft({end = i}, fullPath)
            case None    => fullPath
        };
        let m = String.toUpperCase(method);
        match humanizer(m, pathOnly) {
            case Some(custom) if not String.isEmpty(String.trim(custom)) => custom
            case _ =>
                if (pathOnly == "/" and m == "GET") "Open home page"
                else if (pathOnly == "/health" and m == "GET") "Check health endpoint"
                else if (pathOnly == "/login" and m == "GET") "Open sign-in page"
                else if (pathOnly == "/login" and m == "POST") "Sign in"
                else if (pathOnly == "/logout" and m == "POST") "Sign out"
                else if (pathOnly == "/register" and m == "GET") "Open registration page"
                else if (pathOnly == "/register" and m == "POST") "Register account"
                else {
                    let segs = String.splitOn({substr = "/"}, pathOnly)
                        |> List.filter(s -> not String.isEmpty(s))
                        |> List.map(s -> String.replace({src = "-"}, {dst = " "}, s) |> String.replace({src = "_"}, {dst = " "}));
                    let target = String.intercalate(" ", segs);
                    let verb = match m {
                        case "GET"    => "Open"
                        case "POST"   => "Submit"
                        case "PUT"    => "Update"
                        case "PATCH"  => "Update"
                        case "DELETE" => "Delete"
                        case _        => m
                    };
                    if (String.isEmpty(target)) "${verb} root" else "${verb} ${target}"
                }
        }
    }

    def isHiddenInputKey(k: String): Bool = {
        let lower = String.toLowerCase(k);
        lower == "_csrf" or lower == "csrf" or lower == "return_to"
    }

    def isSensitiveInputKey(k: String): Bool =
        Behavior.isSensitiveKey(k)

    def trimInputVal(v: String): String =
        if (String.length(v) <= 48) v
        else String.sliceLeft({end = 45}, v) + "…"

    def parseUrlEncodedPairs(raw: String): List[(String, String)] =
        String.splitOn({substr = "&"}, raw)
            |> List.filterMap(part ->
                match String.indexOf({substr = "="}, part) {
                    case None => None
                    case Some(eqIdx) =>
                        let k = Url.decodeQueryComponent(String.sliceLeft({end = eqIdx}, part)) |> String.trim;
                        let v = Url.decodeQueryComponent(String.drop(eqIdx + 1, part)) |> String.trim;
                        if (String.isEmpty(k) or String.isEmpty(v) or isHiddenInputKey(k)) None
                        else Some((k, if (isSensitiveInputKey(k)) "••••" else trimInputVal(v)))
                }
            )
            |> List.take(6)

    def isGraphQlEnvelope(m: Map[String, Json]): Bool =
        match Map.get("query", m) {
            case Some(Json.JString(q)) =>
                let t = String.trim(q);
                let looksGql =
                    String.startsWith({prefix = "{"}, t) or
                    String.startsWith({prefix = "query "}, t) or
                    String.startsWith({prefix = "query{"}, t) or
                    String.startsWith({prefix = "mutation "}, t) or
                    String.startsWith({prefix = "mutation{"}, t) or
                    String.startsWith({prefix = "subscription "}, t);
                let onlyGqlKeys = Map.toList(m) |> List.forAll(match (k, _) ->
                    k == "query" or k == "variables" or k == "operationName"
                );
                looksGql and onlyGqlKeys
            case _ => false
        }

    def parseJsonInputPairs(raw: String): List[(String, String)] =
        match Json.parse(raw) {
            case Ok(Json.JObject(m)) =>
                if (isGraphQlEnvelope(m)) {
                    match Map.get("query", m) {
                        case Some(Json.JString(q)) => ("query", trimInputVal(String.trim(q))) :: Nil
                        case _                     => Nil
                    }
                } else {
                    Map.toList(m)
                        |> List.filterMap(match (k, v) ->
                            if (isHiddenInputKey(k)) None
                            else if (isSensitiveInputKey(k)) Some((k, "••••"))
                            else match v {
                                case Json.JString(s) if not String.isEmpty(s) => Some((k, trimInputVal(s)))
                                case Json.JInt(n)                             => Some((k, "${n}"))
                                case Json.JFloat(f)                           => Some((k, "${f}"))
                                case Json.JBool(b)                            => Some((k, if (b) "true" else "false"))
                                case Json.JNull                               => Some((k, "null"))
                                case _                                        => None
                            }
                        )
                        |> List.take(6)
                }
            case _ => Nil
        }

    def parseMultipartInputPairs(raw: String): List[(String, String)] = {
        let parts = String.splitOn({substr = "Content-Disposition: form-data; "}, raw) |> List.drop(1);
        List.filterMap(part -> {
            let nameMarker = "name=\"";
            match String.indexOf({substr = nameMarker}, part) {
                case None => None
                case Some(ni) =>
                    let afterN = String.drop(ni + String.length(nameMarker), part);
                    match String.indexOf({substr = "\""}, afterN) {
                        case None => None
                        case Some(ne) =>
                            let k = String.sliceLeft({end = ne}, afterN);
                            if (isHiddenInputKey(k)) None
                            else {
                                let fnMarker = "filename=\"";
                                match String.indexOf({substr = fnMarker}, part) {
                                    case Some(fi) =>
                                        let afterF = String.drop(fi + String.length(fnMarker), part);
                                        let fe = String.indexOf({substr = "\""}, afterF) |> Option.getWithDefault(String.length(afterF));
                                        Some((k, String.sliceLeft({end = fe}, afterF)))
                                    case None =>
                                        match String.indexOf({substr = "\r\n\r\n"}, part) {
                                            case None => None
                                            case Some(bi) =>
                                                let afterB = String.drop(bi + 4, part);
                                                let be = String.indexOf({substr = "\r\n"}, afterB) |> Option.getWithDefault(String.length(afterB));
                                                let v = String.trim(String.sliceLeft({end = be}, afterB));
                                                if (String.isEmpty(v)) None
                                                else Some((k, if (isSensitiveInputKey(k)) "••••" else trimInputVal(v)))
                                        }
                                }
                            }
                    }
            }
        }, parts) |> List.take(6)
    }

    def formatActionInputs(method: String, fullPath: String, reqBody: String): List[(String, String)] = {
        let trimmed = String.trim(reqBody);
        if (not String.isEmpty(trimmed)) {
            if (String.startsWith({prefix = "{"}, trimmed)) parseJsonInputPairs(trimmed)
            else if (String.startsWith({prefix = "--"}, trimmed)) parseMultipartInputPairs(trimmed)
            else if (String.contains({substr = "="}, trimmed)) parseUrlEncodedPairs(trimmed)
            else Nil
        } else {
            let _ = method;
            match String.indexOf({substr = "?"}, fullPath) {
                case Some(qi) => parseUrlEncodedPairs(String.drop(qi + 1, fullPath))
                case None     => Nil
            }
        }
    }

    // --- URL & Filtering Helpers ---

    def buildFilterUrl(basePath: String, area: String, persona: String, q: String): String = {
        let p0 = if (String.isEmpty(area)) Nil else ("area=" + Url.encode(area)) :: Nil;
        let p1 = if (String.isEmpty(persona)) p0 else List.append(p0, ("persona=" + Url.encode(persona)) :: Nil);
        let p2 = if (String.isEmpty(q)) p1 else List.append(p1, ("q=" + Url.encode(q)) :: Nil);
        if (List.isEmpty(p2)) basePath else "${basePath}?" + String.intercalate("&", p2)
    }

    def normalizePath(p: String): String = {
        let trimmed = String.trim(p);
        def stripLeadingSlashes(s: String): String =
            if (String.startsWith({prefix = "/"}, s)) stripLeadingSlashes(String.drop(1, s))
            else s;
        let clean = stripLeadingSlashes(trimmed);
        let withLeading = "/${clean}";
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
        List.exists(st ->
            String.contains({substr = needle}, String.toLowerCase(st#stage)) or
            String.contains({substr = needle}, String.toLowerCase(st#path)) or
            String.contains({substr = needle}, String.toLowerCase(st#reqBody)) or
            String.contains({substr = needle}, String.toLowerCase(st#resBody)) or
            List.exists(a -> String.contains({substr = needle}, String.toLowerCase(a)), st#assertions),
            r#steps
        )

    def personaClass(p: String): String = match p {
        case "Admin"      => "p-admin"
        case "API Client" => "p-api"
        case "Customer"   => "p-customer"
        case "Guest"      => "p-guest"
        case _            => "p-default"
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
        ":root{--sidebar:#f7f7f6;--canvas:#ffffff;--subtle:#fafafa;--border:#e6e5e2;--ink:#18181b;--muted:#71717a;--pass-bg:#dcfce7;--pass-fg:#166534;--fail-bg:#fee2e2;--fail-fg:#991b1b;--mono:ui-monospace,SFMono-Regular,Menlo,Monaco,Consolas,monospace;}" +
        "*{box-sizing:border-box}body{margin:0;font-family:Inter,-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif;background:var(--canvas);color:var(--ink);font-size:14px;line-height:1.5;-webkit-font-smoothing:antialiased}" +
        "a{color:inherit;text-decoration:none}" +
        ".beh-shell{display:grid;grid-template-columns:252px minmax(0,1fr);min-height:100vh}" +
        ".beh-sidebar{background:var(--sidebar);border-right:1px solid var(--border);display:flex;flex-direction:column;position:sticky;top:0;height:100vh}" +
        ".beh-brand-wrap{padding:14px 16px;border-bottom:1px solid var(--border)}" +
        ".beh-brand{display:flex;align-items:center;gap:10px}" +
        ".beh-brand-mark{width:28px;height:28px;border-radius:6px;background:var(--ink);color:#fff;display:flex;align-items:center;justify-content:center;font-weight:700;font-size:13px;flex-shrink:0}" +
        ".beh-brand-name{font-size:14px;font-weight:600;line-height:1.2;letter-spacing:-.01em}.beh-brand-sub{font-size:11.5px;color:var(--muted)}" +
        ".beh-nav{padding:10px 10px 16px;display:flex;flex-direction:column;gap:2px;flex:1;overflow-y:auto}" +
        ".beh-nav-section{font-size:11px;font-weight:600;color:#a1a1aa;text-transform:uppercase;letter-spacing:.06em;padding:14px 9px 5px}" +
        ".beh-nav-section:first-child{padding-top:4px}" +
        ".beh-nav-item{display:flex;align-items:center;justify-content:space-between;gap:8px;padding:7px 9px;border-radius:6px;font-size:13px;font-weight:500;color:#52525b;transition:background .12s ease,color .12s ease}" +
        ".beh-nav-item:hover{background:#ecece9;color:var(--ink)}" +
        ".beh-nav-item.active{background:#fff;color:var(--ink);font-weight:600;box-shadow:0 1px 2px rgba(0,0,0,.06)}" +
        ".beh-nav-label{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}" +
        ".beh-nav-count{font-family:var(--mono);font-size:11px;color:var(--muted);background:#e9e8e4;padding:1px 6px;border-radius:4px;flex-shrink:0}" +
        ".beh-nav-item.active .beh-nav-count{background:#f4f4f5;color:var(--ink)}" +
        ".beh-sidebar-footer{padding:12px 16px;border-top:1px solid var(--border)}" +
        ".beh-foot-status{display:flex;align-items:center;gap:7px}.foot-dot{width:8px;height:8px;border-radius:999px;background:#a1a1aa}" +
        ".dot-ok{background:#16a34a}.dot-fail{background:#dc2626}.beh-foot-title{font-size:12.5px;font-weight:600}.beh-foot-sub{font-size:11.5px;color:var(--muted);margin-top:2px;font-family:var(--mono)}" +
        ".beh-workspace{display:flex;flex-direction:column;min-width:0;background:var(--canvas)}" +
        ".beh-topbar{background:rgba(255,255,255,.92);backdrop-filter:blur(6px);border-bottom:1px solid var(--border);padding:10px 26px;display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:12px;position:sticky;top:0;z-index:15}" +
        ".beh-topbar-left{display:flex;align-items:center;gap:7px;font-size:13px;min-width:0}.beh-crumb{color:var(--muted)}.beh-crumb:hover{color:var(--ink)}.beh-crumb-sep{color:#d4d4d8}.beh-crumb-curr{font-weight:600}" +
        ".beh-search-form{display:flex;align-items:center;gap:6px}" +
        ".beh-search-input{width:270px;max-width:100%;padding:6px 10px;border:1px solid var(--border);border-radius:6px;font-size:13px;background:#fff;color:var(--ink)}" +
        ".beh-search-input:focus{outline:none;border-color:#a1a1aa}" +
        ".beh-btn-primary{padding:6px 12px;border-radius:6px;border:1px solid var(--ink);background:var(--ink);color:#fff;font-size:12.5px;font-weight:500;cursor:pointer}" +
        ".beh-btn-primary:hover{background:#27272a}" +
        ".beh-btn-secondary{display:inline-flex;align-items:center;padding:6px 11px;border-radius:6px;border:1px solid var(--border);background:#fff;color:var(--ink);font-size:12.5px;font-weight:500;cursor:pointer}" +
        ".beh-btn-secondary:hover{background:#f4f4f5}" +
        ".beh-main{padding:24px 28px 64px;max-width:1080px;width:100%}" +
        ".beh-page-head{margin-bottom:18px}.beh-page-head h1{margin:0 0 4px;font-size:21px;font-weight:600;letter-spacing:-.02em}.beh-subtitle{margin:0;font-size:13px;color:var(--muted)}" +
        ".kpi-grid{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:10px;margin-bottom:24px}" +
        ".kpi{background:var(--subtle);border:1px solid var(--border);border-radius:8px;padding:12px 14px}" +
        ".kpi-label{font-size:11px;color:var(--muted);font-weight:600;text-transform:uppercase;letter-spacing:.05em}" +
        ".kpi-val{font-size:17px;font-weight:600;margin:3px 0 1px;font-variant-numeric:tabular-nums}.kpi-foot{font-size:11.5px;color:var(--muted)}" +
        ".area-section{margin-bottom:26px}.area-header{display:flex;align-items:center;gap:8px;margin-bottom:10px}" +
        ".area-header h2{margin:0;font-size:15px;font-weight:600}.count-chip{font-family:var(--mono);font-size:11px;color:var(--muted);background:#f4f4f5;border:1px solid var(--border);padding:1px 7px;border-radius:999px}" +
        ".card-list{display:flex;flex-direction:column;gap:8px}" +
        ".card{background:#fff;border:1px solid var(--border);border-radius:8px;padding:13px 15px}" +
        ".card-fail{border-left:3px solid #dc2626}.card-top{display:flex;flex-wrap:wrap;justify-content:space-between;gap:10px;align-items:flex-start}" +
        ".card-main{flex:1 1 380px}.card-meta-row{display:flex;flex-wrap:wrap;align-items:center;gap:7px;margin-bottom:4px}" +
        ".card-title{margin:0;font-size:14px;font-weight:600;color:var(--ink)}" +
        ".test-id{font-family:var(--mono);font-size:11px;color:var(--muted);background:#f4f4f5;padding:1px 6px;border-radius:4px}" +
        ".persona-badge{font-size:11px;font-weight:600;padding:1px 7px;border-radius:999px}" +
        ".p-default{background:#e0f2fe;color:#075985}.p-customer{background:#ede9fe;color:#5b21b6}.p-guest{background:#fef3c7;color:#92400e}.p-admin{background:#fce7f3;color:#9d174d}.p-api{background:#e0e7ff;color:#3730a3}" +
        ".badges{display:flex;flex-wrap:wrap;gap:6px}.badge{font-family:var(--mono);font-size:11.5px;font-weight:600;padding:2px 8px;border-radius:999px;white-space:nowrap}" +
        ".badge-pass{background:var(--pass-bg);color:var(--pass-fg)}.badge-fail{background:var(--fail-bg);color:var(--fail-fg)}.badge-muted{background:#f4f4f5;color:var(--muted)}" +
        ".check-icon{color:#16a34a;font-weight:700;flex-shrink:0}" +
        ".journey{margin-top:10px;border-top:1px solid #f1f1ef;padding-top:8px}" +
        ".journey>summary{cursor:pointer;font-size:12px;font-weight:600;color:#52525b;user-select:none}.journey>summary:hover{color:var(--ink)}" +
        ".story-list{margin-top:10px;display:flex;flex-direction:column;gap:8px}" +
        ".story-step{background:var(--subtle);border:1px solid var(--border);border-radius:6px;padding:10px 12px}" +
        ".story-step-head{display:flex;align-items:center;gap:8px;flex-wrap:wrap}" +
        ".story-num{width:20px;height:20px;border-radius:999px;background:var(--ink);color:#fff;font-size:11px;font-weight:700;display:inline-flex;align-items:center;justify-content:center;flex-shrink:0}" +
        ".story-label{font-size:13px;font-weight:600;color:var(--ink);flex:1 1 260px}" +
        ".story-meta{font-family:var(--mono);font-size:11px;color:var(--muted)}" +
        ".story-subblock{margin:9px 0 0 28px}" +
        ".story-subhead{font-size:10.5px;font-weight:700;text-transform:uppercase;letter-spacing:.05em;color:#a1a1aa;margin-bottom:4px}" +
        ".action-list{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:4px}" +
        ".action-item{display:flex;flex-wrap:wrap;align-items:center;gap:6px;font-size:12.5px;color:var(--ink)}" +
        ".action-arrow{color:#71717a;font-weight:700;flex-shrink:0}" +
        ".action-desc{font-weight:500;color:var(--ink)}" +
        ".action-redir{font-family:var(--mono);font-size:11px;color:#075985}" +
        ".input-chips{display:inline-flex;flex-wrap:wrap;gap:4px}" +
        ".step-inputs{display:flex;flex-wrap:wrap;gap:4px;margin:0 10px 6px 44px}" +
        ".input-chip{display:inline-flex;align-items:center;gap:3px;font-family:var(--mono);font-size:11px;background:#fff;border:1px solid var(--border);padding:1px 6px;border-radius:4px;color:var(--ink)}" +
        ".input-k{color:var(--muted)}.input-v{color:var(--ink);font-weight:500}" +
        ".assert-list{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:3px}" +
        ".step-asserts{list-style:none;margin:0 10px 7px 44px;padding:0;display:flex;flex-direction:column;gap:2px}" +
        ".assert-item{display:flex;align-items:baseline;gap:6px;font-size:12px;color:#14532d}" +
        ".trace-details{margin:8px 0 0 28px}" +
        ".trace-details>summary{cursor:pointer;font-size:11.5px;font-weight:600;color:var(--muted);user-select:none}.trace-details>summary:hover{color:var(--ink)}" +
        ".steps-wrap{margin-top:8px;border:1px solid var(--border);border-radius:6px;overflow:hidden;background:#fff}" +
        ".steps-head{display:grid;grid-template-columns:34px 62px minmax(0,1fr) 62px 58px;gap:8px;padding:6px 10px;background:var(--subtle);border-bottom:1px solid var(--border);font-size:11px;font-weight:600;color:var(--muted);text-transform:uppercase;letter-spacing:.04em}" +
        ".step-item{border-bottom:1px solid #f4f4f2}.step-item:last-child{border-bottom:none}" +
        ".step-row{display:grid;grid-template-columns:34px 62px minmax(0,1fr) 62px 58px;gap:8px;align-items:center;padding:6px 10px;font-size:12px}" +
        ".col-idx,.col-ms{color:var(--muted);font-family:var(--mono);font-size:11.5px;font-variant-numeric:tabular-nums}" +
        ".col-ms{text-align:right}.col-path{display:flex;flex-wrap:wrap;align-items:center;gap:6px;min-width:0}" +
        ".step-human{font-size:12.5px;font-weight:600;color:var(--ink)}" +
        ".meth{font-family:var(--mono);font-size:10.5px;font-weight:700;padding:1px 6px;border-radius:4px}.m-get{background:#dbeafe;color:#1e40af}.m-post{background:#dcfce7;color:#166534}.m-put{background:#fef3c7;color:#92400e}.m-del{background:#fee2e2;color:#991b1b}" +
        ".step-path{font-family:var(--mono);font-size:11.5px;word-break:break-all;color:var(--muted)}.redir-hint{font-family:var(--mono);font-size:11px;color:var(--muted)}" +
        ".status-pill{font-family:var(--mono);font-weight:700;padding:1px 6px;border-radius:4px;font-size:11px}.st-2xx{background:#dcfce7;color:#166534}.st-3xx{background:#e0f2fe;color:#075985}.st-4xx{background:#fef3c7;color:#92400e}.st-5xx{background:#fee2e2;color:#991b1b}" +
        ".payload-details{padding:0 10px 8px 44px}" +
        ".payload-details>summary{display:inline-block;cursor:pointer;font-size:11px;font-weight:600;color:var(--muted);background:#f4f4f5;border:1px solid var(--border);padding:1px 8px;border-radius:4px;user-select:none}" +
        ".payload-details>summary:hover{color:var(--ink);background:#ecece9}" +
        ".payload-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:10px;margin-top:8px}" +
        ".payload-pane{background:var(--subtle);border:1px solid var(--border);border-radius:6px;padding:8px 10px;min-width:0}" +
        ".payload-label{font-size:10.5px;font-weight:600;text-transform:uppercase;letter-spacing:.04em;color:var(--muted);margin-bottom:5px}" +
        ".payload-loc{font-family:var(--mono);font-size:11.5px;color:#075985;background:#e0f2fe;padding:3px 7px;border-radius:4px;margin-bottom:6px;word-break:break-all}" +
        ".payload-pane pre{margin:0;max-height:220px;overflow:auto;font-family:var(--mono);font-size:11.5px;line-height:1.45;white-space:pre-wrap;word-break:break-word;color:var(--ink)}" +
        ".empty-state{background:var(--subtle);border:1px dashed var(--border);border-radius:8px;padding:32px;text-align:center}" +
        ".empty-state pre{display:inline-block;background:var(--ink);color:#fff;padding:8px 16px;border-radius:6px}" +
        "@media (max-width:900px){.beh-shell{grid-template-columns:1fr}.beh-sidebar{position:static;height:auto;border-right:none;border-bottom:1px solid var(--border)}.kpi-grid{grid-template-columns:repeat(2,minmax(0,1fr))}.beh-search-input{width:170px}}"
}
