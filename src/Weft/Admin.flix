pub mod Weft.Admin {
    use Weft.Admin.Audit.AuditEntry
    use Weft.Admin.Resource
    use Weft.Admin.Resource.AdminPanel
    use Weft.Admin.Types
    use Weft.Admin.Types.KpiCard
    use Weft.Admin.Types.NavItem
    use Weft.Admin.Types.Perm
    use Weft.Admin.Types.SearchHit
    use Weft.Admin.Types.SiteContext
    use Weft.Admin.Ui
    use Weft.Auth
    use Weft.Auth.Principal
    use Weft.Csrf
    use Weft.Htmx
    use Weft.HttpError
    use Weft.Random
    use Weft.Req
    use Weft.Router
    use Weft.Session
    use Weft.View

    ///
    /// Immutable, effect-polymorphic Admin Console site uniting:
    /// - Grouped sidebar navigation filtered dynamically per signed-in `Principal`
    /// - Customizable dashboard KPI cards & recent audit activity feed
    /// - Global `Cmd+K` search across all registered searchable resources
    /// - Tier 1 `TableResource` auto-CRUD panels, Tier 2 effect-backed `Resource` panels,
    ///   and built-in `Weft.Admin.Ops` operational panels (Jobs, Schedules, Health, Audit)
    ///
    /// Calling `Admin.toRouter(site)` produces a regular `Router[ef + {Req, HttpError, Session, Random, Auth}]`
    /// that integrates seamlessly with `Auth.sessionOrRedirect`, `Csrf.middleware`, and `TestSession`.
    ///
    pub enum AdminSite[ef: Eff] {
        case AdminSite({
            title          = String,
            basePath       = String,
            homeLink       = Option[(String, String)],
            htmxUrl        = Option[String],
            authorize      = (Principal, String, Perm) -> Bool,
            navMeta        = List[(String, String, String, Option[String], Bool)],
            dashboardKpis  = Unit -> List[KpiCard] \ ef,
            recentActivity = Unit -> List[AuditEntry] \ ef,
            mountAll       = (Unit -> SiteContext \ {Req, Session, Random, Auth}) -> Router[ef + {Req, HttpError, Session, Random, Auth}],
            searchAll      = (String, Principal, (Principal, String, Perm) -> Bool, String, Int32) -> List[SearchHit] \ ef
        })
    }

    // =========================================================================
    // Constructors & Configuration
    // =========================================================================

    def widenRouter(r: Router[ef1]): Router[ef1 + ef2] =
        Router.withMiddleware(h -> () -> checked_ecast(h()), r)

    ///
    /// Creates an empty `AdminSite[{}]` mounted at `"/admin"` by default.
    ///
    pub def make(title: String): AdminSite[{}] =
        AdminSite.AdminSite({
            title          = title,
            basePath       = "/admin",
            homeLink       = None,
            htmxUrl        = Some("https://unpkg.com/htmx.org@2.0.4"),
            authorize      = (_, _, _) -> true,
            navMeta        = Nil,
            dashboardKpis  = () -> Nil,
            recentActivity = () -> Nil,
            mountAll       = _ -> widenRouter(Router.empty()),
            searchAll      = (_, _, _, _, _) -> Nil
        })

    pub def withBasePath(path: String, site: AdminSite[ef]): AdminSite[ef] = {
        let AdminSite.AdminSite(s) = site;
        AdminSite.AdminSite({ basePath = Types.normalizeBasePath(path) | s })
    }

    pub def withHomeLink(label: String, href: String, site: AdminSite[ef]): AdminSite[ef] = {
        let AdminSite.AdminSite(s) = site;
        AdminSite.AdminSite({ homeLink = Some((label, href)) | s })
    }

    pub def withHtmxUrl(urlOpt: Option[String], site: AdminSite[ef]): AdminSite[ef] = {
        let AdminSite.AdminSite(s) = site;
        AdminSite.AdminSite({ htmxUrl = urlOpt | s })
    }

    ///
    /// Sets the granular RBAC authorizer `(principal, resourceSlug, perm) -> Bool`.
    /// Controls sidebar visibility, CRUD permissions, CSV exports, and row/bulk actions.
    ///
    pub def withAuthorize(
        authFn: (Principal, String, Perm) -> Bool,
        site: AdminSite[ef]
    ): AdminSite[ef] = {
        let AdminSite.AdminSite(s) = site;
        AdminSite.AdminSite({ authorize = authFn | s })
    }

    ///
    /// Supplies live KPI cards displayed at the top of the Admin Dashboard.
    /// Unions `ef2` cleanly into the site's effect row (`AdminSite[ef1 + ef2]`).
    ///
    pub def withDashboardKpis(
        kpiFn: Unit -> List[KpiCard] \ ef2,
        site: AdminSite[ef1]
    ): AdminSite[ef1 + ef2] = {
        let AdminSite.AdminSite(s) = site;
        AdminSite.AdminSite({
            title          = s#title,
            basePath       = s#basePath,
            homeLink       = s#homeLink,
            htmxUrl        = s#htmxUrl,
            authorize      = s#authorize,
            navMeta        = s#navMeta,
            dashboardKpis  = () -> List.append((s#dashboardKpis)(), kpiFn()),
            recentActivity = () -> checked_ecast((s#recentActivity)()),
            mountAll       = getCtx -> widenRouter((s#mountAll)(getCtx)),
            searchAll      = (bp, a, authFn, q, lim) -> checked_ecast((s#searchAll)(bp, a, authFn, q, lim))
        })
    }

    ///
    /// Supplies recent `AuditEntry` records rendered on the Admin Dashboard.
    ///
    pub def withRecentActivity(
        activityFn: Unit -> List[AuditEntry] \ ef2,
        site: AdminSite[ef1]
    ): AdminSite[ef1 + ef2] = {
        let AdminSite.AdminSite(s) = site;
        AdminSite.AdminSite({
            title          = s#title,
            basePath       = s#basePath,
            homeLink       = s#homeLink,
            htmxUrl        = s#htmxUrl,
            authorize      = s#authorize,
            navMeta        = s#navMeta,
            dashboardKpis  = () -> checked_ecast((s#dashboardKpis)()),
            recentActivity = () -> checked_ecast(activityFn()),
            mountAll       = getCtx -> widenRouter((s#mountAll)(getCtx)),
            searchAll      = (bp, a, authFn, q, lim) -> checked_ecast((s#searchAll)(bp, a, authFn, q, lim))
        })
    }

    ///
    /// Shorthand lifting a typed `Resource[id, row, form, ef]` into an `AdminPanel[ef]`.
    ///
    pub def panel(res: Resource[id, row, form, ef]): AdminPanel[ef] =
        Resource.toPanel(res)

    ///
    /// Registers a single `AdminPanel[ef1]` under sidebar `groupName`, unioning its effects
    /// (`ef1 + ef2`) into the `AdminSite`.
    ///
    pub def register(
        groupName: String,
        p: AdminPanel[ef1],
        site: AdminSite[ef2]
    ): AdminSite[ef1 + ef2] = {
        let AdminSite.AdminSite(s) = site;
        let slug = Resource.panelSlug(p);
        let title = Resource.panelTitle(p);
        let badge = Resource.panelBadge(p);
        let canCreate = Resource.panelCanCreate(p);
        let nextNav = List.append(s#navMeta, (groupName, slug, title, badge, canCreate) :: Nil);
        let prevMount = s#mountAll;
        let prevSearch = s#searchAll;
        AdminSite.AdminSite({
            title          = s#title,
            basePath       = s#basePath,
            homeLink       = s#homeLink,
            htmxUrl        = s#htmxUrl,
            authorize      = s#authorize,
            navMeta        = nextNav,
            dashboardKpis  = () -> checked_ecast((s#dashboardKpis)()),
            recentActivity = () -> checked_ecast((s#recentActivity)()),
            mountAll       = getCtx -> Router.merge(Resource.mountPanel(getCtx, p), prevMount(getCtx)),
            searchAll      = (basePath, actor, authFn, qText, limit) -> {
                let prevHits = prevSearch(basePath, actor, authFn, qText, limit);
                if (authFn(actor, slug, Perm.View)) {
                    List.append(prevHits, Resource.searchPanel(basePath, actor, qText, limit, p))
                } else {
                    prevHits
                }
            }
        })
    }

    def widenSite(site: AdminSite[ef2]): AdminSite[ef1 + ef2] = {
        let AdminSite.AdminSite(s) = site;
        AdminSite.AdminSite({
            title          = s#title,
            basePath       = s#basePath,
            homeLink       = s#homeLink,
            htmxUrl        = s#htmxUrl,
            authorize      = s#authorize,
            navMeta        = s#navMeta,
            dashboardKpis  = () -> checked_ecast((s#dashboardKpis)()),
            recentActivity = () -> checked_ecast((s#recentActivity)()),
            mountAll       = getCtx -> widenRouter((s#mountAll)(getCtx)),
            searchAll      = (bp, a, authFn, q, lim) -> checked_ecast((s#searchAll)(bp, a, authFn, q, lim))
        })
    }

    ///
    /// Registers a list of homogeneous `AdminPanel[ef1]`s under `groupName`.
    ///
    pub def group(
        groupName: String,
        panels: List[AdminPanel[ef1]],
        site: AdminSite[ef2]
    ): AdminSite[ef1 + ef2] =
        List.foldLeft((acc, p) -> register(groupName, p, acc), widenSite(site), panels)

    // =========================================================================
    // Router Compilation (`Admin.toRouter`)
    // =========================================================================

    def buildNavGroups(
        basePath: String,
        actor: Principal,
        authorize: (Principal, String, Perm) -> Bool,
        navMeta: List[(String, String, String, Option[String], Bool)]
    ): List[(String, List[NavItem])] = {
        let visible = List.filter(match (_, slug, _, _, _) -> authorize(actor, slug, Perm.View), navMeta);
        let groupOrder = List.foldLeft((acc, item) -> {
            let (grp, _, _, _, _) = item;
            if (List.memberOf(grp, acc)) acc else List.append(acc, grp :: Nil)
        }, Nil, visible);
        List.map(grp -> {
            let items = visible
                |> List.filter(match (g, _, _, _, _) -> g == grp)
                |> List.map(match (g, slug, title, badge, panelSupportsCreate) ->
                    NavItem.NavItem({
                        slug      = slug,
                        title     = title,
                        group     = g,
                        href      = "${basePath}/${slug}",
                        badge     = badge,
                        canCreate = panelSupportsCreate and authorize(actor, slug, Perm.Create)
                    })
                );
            (grp, items)
        }, groupOrder)
    }

    ///
    /// Compiles `site` into a scoped `Router[ef + {Req, HttpError, Session, Random, Auth}]`
    /// mounted under `site`'s `basePath` (default `"/admin"`).
    ///
    /// Wrap with `Auth.sessionOrRedirect("/login")` and `Csrf.middleware(csrfCfg)` just like
    /// any other Weft sub-router.
    ///
    pub def toRouter(site: AdminSite[ef]): Router[ef + {Req, HttpError, Session, Random, Auth}] = {
        let AdminSite.AdminSite(s) = site;
        let basePath = s#basePath;

        let getCtx: Unit -> SiteContext \ {Req, Session, Random, Auth} = () -> {
            let actor = Auth.current();
            let flashOk = Session.takeFlash(Types.flashOkKey());
            let flashErr = Session.takeFlash(Types.flashErrKey());
            let csrfTok = Csrf.token();
            let navGroups = buildNavGroups(basePath, actor, s#authorize, s#navMeta);
            SiteContext.SiteContext({
                title      = s#title,
                basePath   = basePath,
                homeLink   = s#homeLink,
                navGroups  = navGroups,
                activeSlug = "_dashboard",
                actor      = actor,
                flashOk    = flashOk,
                flashErr   = flashErr,
                csrfToken  = csrfTok,
                htmxUrl    = s#htmxUrl,
                authorize  = s#authorize
            })
        };

        let handleDashboard = () -> {
            let ctx = getCtx();
            let kpis = (s#dashboardKpis)();
            let recent = (s#recentActivity)();
            View.toResponse(Ui.dashboardPage(ctx, kpis, recent))
        };

        let handleGlobalSearch = () -> {
            let ctx = getCtx();
            let SiteContext.SiteContext(c) = ctx;
            let qText = Req.queryParam("q") |> Option.getWithDefault("") |> String.trim;
            let hits = if (String.isEmpty(qText)) Nil else (s#searchAll)(basePath, c#actor, c#authorize, qText, 5);
            if (Htmx.wantsFragment()) {
                Htmx.fragment(Ui.globalSearchFragment(qText, hits))
            } else {
                View.toResponse(Ui.globalSearchPage(ctx, qText, hits))
            }
        };

        let coreRouter = Router.empty()
            |> Router.get("/", handleDashboard)
            |> Router.get("/_search", handleGlobalSearch);

        let allInner = Router.merge((s#mountAll)(getCtx), coreRouter);

        if (String.isEmpty(basePath)) allInner
        else Router.prefix(basePath, allInner)
    }

}
