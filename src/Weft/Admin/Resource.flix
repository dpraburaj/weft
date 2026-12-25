pub mod Weft.Admin.Resource {
    use Weft.Admin.Action
    use Weft.Admin.Action.BulkAction
    use Weft.Admin.Action.RowAction
    use Weft.Admin.Audit
    use Weft.Admin.Audit.AuditEntry
    use Weft.Admin.Field
    use Weft.Admin.Field.Column
    use Weft.Admin.Field.Fieldset
    use Weft.Admin.Field.Widget
    use Weft.Admin.Filter
    use Weft.Admin.Filter.FilterSpec
    use Weft.Admin.Inline
    use Weft.Admin.Inline.InlineSection
    use Weft.Admin.Resource.AdminPanel
    use Weft.Admin.Resource.Resource
    use Weft.Admin.Types
    use Weft.Admin.Types.ActionOutcome
    use Weft.Admin.Types.CascadeImpact
    use Weft.Admin.Types.DetailCard
    use Weft.Admin.Types.DetailMeta
    use Weft.Admin.Types.ListQuery
    use Weft.Admin.Types.ListResult
    use Weft.Admin.Types.LookupOption
    use Weft.Admin.Types.Perm
    use Weft.Admin.Types.SearchHit
    use Weft.Admin.Types.SiteContext
    use Weft.Admin.Ui
    use Weft.Auth
    use Weft.Auth.Principal
    use Weft.Codec
    use Weft.FormView
    use Weft.Htmx
    use Weft.HttpError
    use Weft.Random
    use Weft.Req
    use Weft.Response
    use Weft.Router
    use Weft.Session
    use Weft.Sql.Expr.SortDir
    use Weft.Status
    use Weft.Url
    use Weft.ValidationError
    use Weft.View

    // =========================================================================
    // Strongly Typed Effect-Backed Resource Builder (Companion Type)
    // =========================================================================

    pub enum Resource[id: Type, row: Type, form: Type, ef: Eff] {
        case Resource({
            slug             = String,
            title            = String,
            singularTitle    = String,
            description      = Option[String],
            badge            = Option[String],
            idToStr          = row -> String,
            parseId          = String -> Option[id],
            rowTitle         = row -> String,
            listFn           = (Principal, ListQuery) -> ListResult[row] \ ef,
            getFn            = (Principal, id) -> Option[row] \ ef,
            formCodecOpt     = Option[Codec[form]],
            toFormOpt        = Option[row -> form],
            createFn         = Option[(Principal, form) -> Result[String, id] \ ef],
            updateFn         = Option[(Principal, id, form, Option[String]) -> Result[String, Unit] \ ef],
            deleteFn         = Option[(Principal, id) -> Result[String, Unit] \ ef],
            versionOf        = Option[row -> String],
            columns          = List[Column[row]],
            searchable       = Bool,
            sortableCols     = Set[String],
            defaultSortCol   = Option[String],
            defaultSortDir   = SortDir,
            defaultPerPage   = Int32,
            filters          = List[FilterSpec],
            fieldsets        = List[Fieldset],
            widgets          = Map[String, Widget],
            detailHeaderFn   = Option[row -> DetailMeta],
            detailCardsFn    = Option[row -> List[DetailCard]],
            rowActions       = List[RowAction[row, ef]],
            bulkActions      = List[BulkAction[id, ef]],
            inlines          = List[InlineSection[id, ef]],
            csvExportEnabled = Bool,
            impactPreviewFn  = Option[id -> List[CascadeImpact] \ ef],
            lookupFn         = Option[(Principal, String, Int32) -> List[LookupOption] \ ef],
            auditRecordFn    = Option[(Principal, String, String, String, String) -> Unit \ ef],
            auditHistoryFn   = Option[String -> List[AuditEntry] \ ef]
        })
    }

    ///
    /// Type-erased admin panel registered into `AdminSite[ef]`.
    /// Carries the panel's navigation metadata, router mounter, and global-search hook
    /// while hiding concrete `(id, row, form)` types behind closures.
    ///
    pub enum AdminPanel[ef: Eff] {
        case AdminPanel({
            slug          = String,
            title         = String,
            singularTitle = String,
            description   = Option[String],
            badge         = Option[String],
            searchable    = Bool,
            canCreate     = Bool,
            mountRoutes   = (Unit -> SiteContext \ {Req, Session, Random, Auth}) -> Router[ef + {Req, HttpError, Session, Random, Auth}],
            globalSearch  = (String, Principal, String, Int32) -> List[SearchHit] \ ef
        })
    }

    pub def panelSlug(p: AdminPanel[ef]): String                = let AdminPanel.AdminPanel(r) = p; r#slug
    pub def panelTitle(p: AdminPanel[ef]): String               = let AdminPanel.AdminPanel(r) = p; r#title
    pub def panelSingular(p: AdminPanel[ef]): String            = let AdminPanel.AdminPanel(r) = p; r#singularTitle
    pub def panelDescription(p: AdminPanel[ef]): Option[String] = let AdminPanel.AdminPanel(r) = p; r#description
    pub def panelBadge(p: AdminPanel[ef]): Option[String]       = let AdminPanel.AdminPanel(r) = p; r#badge
    pub def panelSearchable(p: AdminPanel[ef]): Bool            = let AdminPanel.AdminPanel(r) = p; r#searchable
    pub def panelCanCreate(p: AdminPanel[ef]): Bool             = let AdminPanel.AdminPanel(r) = p; r#canCreate

    pub def mountPanel(
        getCtx: Unit -> SiteContext \ {Req, Session, Random, Auth},
        p: AdminPanel[ef]
    ): Router[ef + {Req, HttpError, Session, Random, Auth}] = {
        let AdminPanel.AdminPanel(r) = p;
        (r#mountRoutes)(getCtx)
    }

    pub def searchPanel(
        basePath: String,
        actor: Principal,
        queryText: String,
        limit: Int32,
        p: AdminPanel[ef]
    ): List[SearchHit] \ ef = {
        let AdminPanel.AdminPanel(r) = p;
        (r#globalSearch)(basePath, actor, queryText, limit)
    }

    ///
    /// Constructs a custom operational or specialized `AdminPanel[ef]` directly
    /// (used by `Weft.Admin.Ops` and bespoke app dashboards).
    ///
    pub def customPanel(
        slug: String,
        title: String,
        description: Option[String],
        badge: Option[String],
        mountRoutes: (Unit -> SiteContext \ {Req, Session, Random, Auth}) -> Router[ef + {Req, HttpError, Session, Random, Auth}]
    ): AdminPanel[ef] =
        AdminPanel.AdminPanel({
            slug          = slug,
            title         = title,
            singularTitle = title,
            description   = description,
            badge         = badge,
            searchable    = false,
            canCreate     = false,
            mountRoutes   = mountRoutes,
            globalSearch  = (_, _, _, _) -> Nil
        })

    ///
    /// Starts an effect-backed `Resource[id, row, form, ef]`.
    /// Supply `list` and `get` handlers (plus optional `form`, `onCreate`, `onUpdate`,
    /// `onDelete`, `rowAction`, `bulkAction`, and `inline`), then finalize with `toPanel`.
    ///
    pub def make(
        slug: String,
        title: String,
        singularTitle: String,
        idToStr: row -> String,
        parseId: String -> Option[id],
        listFn: (Principal, ListQuery) -> ListResult[row] \ ef,
        getFn: (Principal, id) -> Option[row] \ ef
    ): Resource[id, row, form, ef] =
        Resource.Resource({
            slug             = slug,
            title            = title,
            singularTitle    = singularTitle,
            description      = None,
            badge            = None,
            idToStr          = idToStr,
            parseId          = parseId,
            rowTitle         = r -> "${singularTitle} #${idToStr(r)}",
            listFn           = listFn,
            getFn            = getFn,
            formCodecOpt     = None,
            toFormOpt        = None,
            createFn         = None,
            updateFn         = None,
            deleteFn         = None,
            versionOf        = None,
            columns          = Nil,
            searchable       = false,
            sortableCols     = Set.empty(),
            defaultSortCol   = None,
            defaultSortDir   = SortDir.Desc,
            defaultPerPage   = 25,
            filters          = Nil,
            fieldsets        = Nil,
            widgets          = Map.empty(),
            detailHeaderFn   = None,
            detailCardsFn    = None,
            rowActions       = Nil,
            bulkActions      = Nil,
            inlines          = Nil,
            csvExportEnabled = false,
            impactPreviewFn  = None,
            lookupFn         = None,
            auditRecordFn    = None,
            auditHistoryFn   = None
        })

    pub def withDescription(desc: String, res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ description = Some(desc) | r })
    }

    pub def withBadge(b: String, res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ badge = Some(b) | r })
    }

    pub def withRowTitle(f: row -> String, res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ rowTitle = f | r })
    }

    pub def withColumns(cols: List[Column[row]], res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ columns = cols | r })
    }

    pub def withSearchable(enabled: Bool, res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ searchable = enabled | r })
    }

    pub def withSortable(cols: List[String], res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res;
        let s = List.foldLeft((acc, c) -> Set.insert(c, acc), r#sortableCols, cols);
        Resource.Resource({ sortableCols = s | r })
    }

    pub def withDefaultSort(col: String, dir: SortDir, res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res;
        Resource.Resource({ defaultSortCol = Some(col), defaultSortDir = dir | r })
    }

    pub def withPerPage(n: Int32, res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ defaultPerPage = Int32.max(5, Int32.min(200, n)) | r })
    }

    pub def withFilter(fs: FilterSpec, res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ filters = List.append(r#filters, fs :: Nil) | r })
    }

    pub def withFilters(fs: List[FilterSpec], res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ filters = List.append(r#filters, fs) | r })
    }

    pub def withForm(
        codec: Codec[form],
        toForm: row -> form,
        res: Resource[id, row, form, ef]
    ): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res;
        Resource.Resource({ formCodecOpt = Some(codec), toFormOpt = Some(toForm) | r })
    }

    pub def onCreate(
        f: (Principal, form) -> Result[String, id] \ ef,
        res: Resource[id, row, form, ef]
    ): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ createFn = Some(f) | r })
    }

    pub def onUpdate(
        f: (Principal, id, form) -> Result[String, Unit] \ ef,
        res: Resource[id, row, form, ef]
    ): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res;
        Resource.Resource({ updateFn = Some((p, i, fm, _) -> f(p, i, fm)) | r })
    }

    ///
    /// Registers an update handler that receives the submitted optimistic-lock version token
    /// (`Option[String]`) alongside the form. Return `Err("CONFLICT: ...")` to render a `409 Conflict`
    /// banner while preserving the user's submitted form values.
    ///
    pub def onUpdateVersioned(
        versionOf: row -> String,
        f: (Principal, id, form, Option[String]) -> Result[String, Unit] \ ef,
        res: Resource[id, row, form, ef]
    ): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res;
        Resource.Resource({ versionOf = Some(versionOf), updateFn = Some(f) | r })
    }

    pub def onDelete(
        f: (Principal, id) -> Result[String, Unit] \ ef,
        res: Resource[id, row, form, ef]
    ): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ deleteFn = Some(f) | r })
    }

    pub def withFieldsets(fss: List[Fieldset], res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ fieldsets = fss | r })
    }

    pub def withWidget(fieldName: String, w: Widget, res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ widgets = Map.insert(fieldName, w, r#widgets) | r })
    }

    pub def withDetailHeader(f: row -> DetailMeta, res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ detailHeaderFn = Some(f) | r })
    }

    pub def withDetailCards(f: row -> List[DetailCard], res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ detailCardsFn = Some(f) | r })
    }

    pub def withRowAction(act: RowAction[row, ef], res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ rowActions = List.append(r#rowActions, act :: Nil) | r })
    }

    pub def withBulkAction(ba: BulkAction[id, ef], res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ bulkActions = List.append(r#bulkActions, ba :: Nil) | r })
    }

    pub def withInline(inl: InlineSection[id, ef], res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ inlines = List.append(r#inlines, inl :: Nil) | r })
    }

    pub def withCsvExport(res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ csvExportEnabled = true | r })
    }

    pub def withImpactPreview(f: id -> List[CascadeImpact] \ ef, res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ impactPreviewFn = Some(f) | r })
    }

    pub def withLookup(f: (Principal, String, Int32) -> List[LookupOption] \ ef, res: Resource[id, row, form, ef]): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res; Resource.Resource({ lookupFn = Some(f) | r })
    }

    pub def withAuditHooks(
        recordFn: (Principal, String, String, String, String) -> Unit \ ef,
        historyFn: String -> List[AuditEntry] \ ef,
        res: Resource[id, row, form, ef]
    ): Resource[id, row, form, ef] = {
        let Resource.Resource(r) = res;
        Resource.Resource({ auditRecordFn = Some(recordFn), auditHistoryFn = Some(historyFn) | r })
    }

    // =========================================================================
    // Helpers: Authz, Redirect/Flash, CSV, Form Rendering
    // =========================================================================

    def requirePerm(slug: String, perm: Perm, ctx: SiteContext): Unit \ HttpError =
        if (Types.can(slug, perm, ctx)) ()
        else HttpError.forbidden("Not authorized for '${perm}' on '${slug}'")

    def applyOutcomeRedirect(
        basePath: String,
        fallbackPath: String,
        outcome: ActionOutcome
    ): Response \ Session = match outcome {
        case ActionOutcome.OkMessage(msg) =>
            Session.putFlash(Types.flashOkKey(), msg);
            Response.seeOther(fallbackPath)
        case ActionOutcome.OkRedirect(msg, target) =>
            Session.putFlash(Types.flashOkKey(), msg);
            Response.seeOther(Types.sanitizeReturnUrl(basePath, Some(target), fallbackPath))
        case ActionOutcome.ErrMessage(msg) =>
            Session.putFlash(Types.flashErrKey(), msg);
            Response.seeOther(fallbackPath)
    }

    def renderCsv(cols: List[Column[row]], rows: List[row]): String = region rc {
        let sb = StringBuilder.empty(rc);
        let header = cols |> List.map(c -> Types.csvEscapeSafe(Field.colLabel(c))) |> String.intercalate(",");
        StringBuilder.appendLine(header, sb);
        List.forEach(r -> {
            let line = cols |> List.map(c -> Types.csvEscapeSafe(Field.colCsv(r, c))) |> String.intercalate(",");
            StringBuilder.appendLine(line, sb)
        }, rows);
        StringBuilder.toString(sb)
    }

    def recordAuditIfEnabled(
        optFn: Option[(Principal, String, String, String, String) -> Unit \ ef],
        actor: Principal,
        recordId: String,
        action: String,
        summary: String,
        diffJson: String
    ): Unit \ ef = match optFn {
        case Some(f) => f(actor, recordId, action, summary, diffJson)
        case None    => ()
    }

    // =========================================================================
    // Existential Erasure into `AdminPanel[ef]` & Route Mounting
    // =========================================================================

    ///
    /// Finalizes `res` into an existentially erased `AdminPanel[ef]` ready for `Admin.register`.
    ///
    pub def toPanel(res: Resource[id, row, form, ef]): AdminPanel[ef] = {
        let Resource.Resource(r) = res;

        let parseOrBadReq = rawId ->
            match (r#parseId)(rawId) {
                case Some(v) => v
                case None    => HttpError.badRequest("Invalid ${r#singularTitle} ID '${rawId}'")
            };

        let loadOr404 = (actor, rawId) -> {
            let pid = parseOrBadReq(rawId);
            match (r#getFn)(actor, pid) {
                case Some(row) => (pid, row)
                case None      => HttpError.notFound("${r#singularTitle} '${rawId}' not found")
            }
        };

        let renderEditFormOpt = (csrfTok, rawMapOpt, errs, rowOpt) ->
            match (r#formCodecOpt, r#toFormOpt, r#updateFn) {
                case (Some(fc), Some(toF), Some(_)) =>
                    let fv = match (rawMapOpt, rowOpt) {
                        case (Some(rm), _) => FormView.fromMap(fc, rm, errs)
                        case (None, Some(row)) => FormView.fromValue(fc, toF(row), errs)
                        case (None, None) => FormView.empty(fc)
                    };
                    let fv2 = fv |> FormView.withCsrf(csrfTok) |> FormView.withIdPrefix("wa-${r#slug}-");
                    Some(View.frag(Vector#{
                        FormView.csrfInput(fv2),
                        FormView.errorSummary(fv2),
                        Field.renderFormBody(fc, r#fieldsets, r#widgets, fv2)
                    }))
                case _ => None
            };

        let renderCreateForm = (csrfTok, rawMap, errs, fc) -> {
            let fv = FormView.fromMap(fc, rawMap, errs)
                |> FormView.withCsrf(csrfTok)
                |> FormView.withIdPrefix("wa-${r#slug}-new-");
            View.frag(Vector#{
                FormView.csrfInput(fv),
                FormView.errorSummary(fv),
                Field.renderFormBody(fc, r#fieldsets, r#widgets, fv)
            })
        };

        let mountFn = getCtx -> {
            let slugPath = "/${r#slug}";

            // 1. GET /<slug> — List view (or HTMX table fragment)
            let handleList = () -> {
                let ctx = getCtx();
                requirePerm(r#slug, Perm.View, ctx);
                let SiteContext.SiteContext(c) = ctx;
                let listPath = "${c#basePath}/${r#slug}";
                let lq = Filter.parseListQuery(
                    Req.queryParams(),
                    r#filters,
                    r#defaultSortCol,
                    r#defaultSortDir,
                    r#defaultPerPage
                );
                let result = (r#listFn)(c#actor, lq);
                let allowedBulks = List.filter(ba -> match Action.bulkPerm(ba) {
                    case None    => true
                    case Some(p) => Types.can(r#slug, p, ctx)
                }, r#bulkActions);
                let tbl = Ui.tableFragment(
                    ctx, r#slug, r#title, listPath, r#idToStr, r#columns, r#filters,
                    r#searchable, r#sortableCols, allowedBulks, lq, result
                );
                if (Htmx.wantsFragment()) {
                    Htmx.fragment(tbl)
                } else {
                    let canCreate = Option.nonEmpty(r#createFn) and Option.nonEmpty(r#formCodecOpt) and Types.can(r#slug, Perm.Create, ctx);
                    let canCsv = r#csvExportEnabled and Types.can(r#slug, Perm.Export, ctx);
                    View.toResponse(Ui.listPage(
                        ctx, r#slug, r#title, r#singularTitle, r#description,
                        listPath, canCreate, canCsv, lq, tbl
                    ))
                }
            };

            // 2. GET /<slug>/export.csv — Formula-safe CSV export honoring active filters
            let handleCsv = () -> {
                let ctx = getCtx();
                requirePerm(r#slug, Perm.Export, ctx);
                if (not r#csvExportEnabled) HttpError.notFound("CSV export is not enabled for ${r#title}") else ();
                let SiteContext.SiteContext(c) = ctx;
                let baseQ = Filter.parseListQuery(
                    Req.queryParams(), r#filters, r#defaultSortCol, r#defaultSortDir, 200
                );
                let exportQ = Types.withPage(1, Types.withPerPage(200, baseQ));
                let result = (r#listFn)(c#actor, exportQ);
                let csvBody = renderCsv(r#columns, Types.resultItems(result));
                Response.text(csvBody)
                    |> Response.withHeader("Content-Type", "text/csv; charset=utf-8")
                    |> Response.withHeader("Content-Disposition", "attachment; filename=\"${r#slug}.csv\"")
            };

            // 3. GET /<slug>/_lookup — FK autocomplete fragment
            let handleLookup = () -> {
                let ctx = getCtx();
                requirePerm(r#slug, Perm.View, ctx);
                let SiteContext.SiteContext(c) = ctx;
                let q = Req.queryParam("q") |> Option.getWithDefault("") |> String.trim;
                let targetId = Req.queryParam("target") |> Option.getWithDefault("");
                let resultsId = Req.queryParam("results") |> Option.getWithDefault("");
                let opts = match r#lookupFn {
                    case Some(lf) => lf(c#actor, q, 12)
                    case None =>
                        let lq = Types.withSearch(q, Types.emptyQuery(12));
                        let lr = (r#listFn)(c#actor, lq);
                        Types.resultItems(lr) |> List.map(row ->
                            LookupOption.LookupOption({
                                value = (r#idToStr)(row),
                                label = (r#rowTitle)(row),
                                hint  = Some("#${(r#idToStr)(row)}")
                            })
                        )
                };
                Htmx.fragment(Ui.lookupFragment(targetId, resultsId, opts))
            };

            // 4. GET /<slug>/new — Create form
            let handleNew = () -> {
                let ctx = getCtx();
                requirePerm(r#slug, Perm.Create, ctx);
                let SiteContext.SiteContext(c) = ctx;
                let listPath = "${c#basePath}/${r#slug}";
                match (r#formCodecOpt, r#createFn) {
                    case (Some(fc), Some(_)) =>
                        let formInner = renderCreateForm(c#csrfToken, Map.empty(), ValidationError.empty(), fc);
                        View.toResponse(Ui.createPage(ctx, r#slug, r#title, r#singularTitle, listPath, formInner))
                    case _ =>
                        HttpError.notFound("Creating ${r#title} is not supported")
                }
            };

            // 5. POST /<slug> — Create record
            let handleCreate = () -> {
                let ctx = getCtx();
                requirePerm(r#slug, Perm.Create, ctx);
                let SiteContext.SiteContext(c) = ctx;
                let listPath = "${c#basePath}/${r#slug}";
                match (r#formCodecOpt, r#createFn) {
                    case (Some(fc), Some(cf)) =>
                        let rawForm = Req.formParams();
                        match Codec.decodeFormMap(fc, rawForm) {
                            case Err(errs) =>
                                let formInner = renderCreateForm(c#csrfToken, rawForm, errs, fc);
                                View.toResponseWithStatus(
                                    Status.unprocessableEntity(),
                                    Ui.createPage(ctx, r#slug, r#title, r#singularTitle, listPath, formInner)
                                )
                            case Ok(formVal) =>
                                match cf(c#actor, formVal) {
                                    case Err(msg) =>
                                        let errs = ValidationError.add("form", msg, ValidationError.empty());
                                        let formInner = renderCreateForm(c#csrfToken, rawForm, errs, fc);
                                        View.toResponseWithStatus(
                                            Status.unprocessableEntity(),
                                            Ui.createPage(ctx, r#slug, r#title, r#singularTitle, listPath, formInner)
                                        )
                                    case Ok(newId) =>
                                        let newIdStr = match (r#getFn)(c#actor, newId) {
                                            case Some(created) => (r#idToStr)(created)
                                            case None          => ""
                                        };
                                        let diffJson = Audit.computeDiffJson(Map.empty(), Codec.encodeFormMap(fc, formVal));
                                        recordAuditIfEnabled(
                                            r#auditRecordFn, c#actor, newIdStr, "create",
                                            "Created ${r#singularTitle}", diffJson
                                        );
                                        Session.putFlash(Types.flashOkKey(), "Created ${r#singularTitle}.");
                                        if (String.isEmpty(newIdStr)) Response.seeOther(listPath)
                                        else Response.seeOther("${listPath}/${Url.encodePathSegment(newIdStr)}")
                                }
                        }
                    case _ =>
                        HttpError.notFound("Creating ${r#title} is not supported")
                }
            };

            // Shared renderer for GET /<slug>/:id and 422/409 re-renders
            let buildDetailResponse = (ctx, pid, row, status, rawFormOpt, errs, conflictOpt) -> {
                let SiteContext.SiteContext(c) = ctx;
                let rid = (r#idToStr)(row);
                let listPath = "${c#basePath}/${r#slug}";
                let detailPath = "${listPath}/${Url.encodePathSegment(rid)}";
                let meta = match r#detailHeaderFn {
                    case Some(hf) => hf(row)
                    case None     => Types.detailMeta((r#rowTitle)(row))
                };
                let cards = match r#detailCardsFn {
                    case Some(cf) => cf(row)
                    case None     => Nil
                };
                let visibleActs = List.filter(a ->
                    Action.actionVisible(row, a) and (match Action.actionPerm(a) {
                        case None    => true
                        case Some(p) => Types.can(r#slug, p, ctx)
                    }),
                    r#rowActions
                );
                let canEdit = Types.can(r#slug, Perm.Edit, ctx);
                let canDel = Option.nonEmpty(r#deleteFn) and Types.can(r#slug, Perm.Delete, ctx);
                let editFormOpt = if (canEdit) renderEditFormOpt(c#csrfToken, rawFormOpt, errs, Some(row)) else None;
                let verInputOpt = match r#versionOf {
                    case Some(vf) => Some(View.input(Vector#{ View.type_("hidden"), View.name("_version"), View.value(vf(row)) }))
                    case None     => None
                };
                let inlineViews = List.map(inl ->
                    Inline.renderInline(detailPath, c#csrfToken, pid, None, None, inl),
                    r#inlines
                );
                let (histEntries, showHist) = match r#auditHistoryFn {
                    case Some(hf) => (hf(rid), true)
                    case None     => (Nil, false)
                };
                View.toResponseWithStatus(
                    status,
                    Ui.detailPage(
                        ctx, r#slug, r#title, r#singularTitle, listPath, detailPath,
                        meta, cards, visibleActs, canDel, conflictOpt, verInputOpt,
                        editFormOpt, inlineViews, histEntries, showHist
                    )
                )
            };

            // 6. GET /<slug>/:id — Detail / Edit page
            let handleDetail = () -> {
                let ctx = getCtx();
                requirePerm(r#slug, Perm.View, ctx);
                let SiteContext.SiteContext(c) = ctx;
                let rawId = Req.requireParam("id");
                let (pid, row) = loadOr404(c#actor, rawId);
                buildDetailResponse(ctx, pid, row, Status.ok(), None, ValidationError.empty(), None)
            };

            // 7. POST /<slug>/:id — Update record (with optimistic locking + audit diff)
            let handleUpdate = () -> {
                let ctx = getCtx();
                requirePerm(r#slug, Perm.Edit, ctx);
                let SiteContext.SiteContext(c) = ctx;
                let rawId = Req.requireParam("id");
                let (pid, existingRow) = loadOr404(c#actor, rawId);
                let rid = (r#idToStr)(existingRow);
                let listPath = "${c#basePath}/${r#slug}";
                let detailPath = "${listPath}/${Url.encodePathSegment(rid)}";
                match (r#formCodecOpt, r#toFormOpt, r#updateFn) {
                    case (Some(fc), Some(toF), Some(uf)) =>
                        let rawForm = Req.formParams();
                        let submittedVer = Map.get("_version", rawForm);
                        let conflictDetected = match (r#versionOf, submittedVer) {
                            case (Some(vf), Some(sv)) => vf(existingRow) != sv
                            case (Some(_), None)      => true
                            case (None, _)            => false
                        };
                        if (conflictDetected) {
                            buildDetailResponse(
                                ctx, pid, existingRow, Status.conflict(), Some(rawForm),
                                ValidationError.empty(),
                                Some("Conflict: this ${r#singularTitle} was modified by another user. Review the latest state and submit again.")
                            )
                        } else {
                            match Codec.decodeFormMap(fc, rawForm) {
                                case Err(errs) =>
                                    buildDetailResponse(ctx, pid, existingRow, Status.unprocessableEntity(), Some(rawForm), errs, None)
                                case Ok(formVal) =>
                                    let beforeMap = Codec.encodeFormMap(fc, toF(existingRow));
                                    match uf(c#actor, pid, formVal, submittedVer) {
                                        case Err(msg) if String.startsWith({prefix = "CONFLICT:"}, msg) =>
                                            buildDetailResponse(
                                                ctx, pid, existingRow, Status.conflict(), Some(rawForm),
                                                ValidationError.empty(), Some(msg)
                                            )
                                        case Err(msg) =>
                                            buildDetailResponse(
                                                ctx, pid, existingRow, Status.unprocessableEntity(), Some(rawForm),
                                                ValidationError.add("form", msg, ValidationError.empty()), None
                                            )
                                        case Ok(()) =>
                                            let afterMap = Codec.encodeFormMap(fc, formVal);
                                            let diffJson = Audit.computeDiffJson(beforeMap, afterMap);
                                            recordAuditIfEnabled(
                                                r#auditRecordFn, c#actor, rid, "update",
                                                "Updated ${(r#rowTitle)(existingRow)}", diffJson
                                            );
                                            Session.putFlash(Types.flashOkKey(), "Saved changes to ${(r#rowTitle)(existingRow)}.");
                                            Response.seeOther(detailPath)
                                    }
                            }
                        }
                    case _ =>
                        HttpError.notFound("Editing ${r#title} is not supported")
                }
            };

            // 8. GET /<slug>/:id/delete — Delete confirmation page with cascade impact preview
            let handleDeleteConfirm = () -> {
                let ctx = getCtx();
                requirePerm(r#slug, Perm.Delete, ctx);
                if (Option.isEmpty(r#deleteFn)) HttpError.notFound("Deleting ${r#title} is not supported") else ();
                let SiteContext.SiteContext(c) = ctx;
                let rawId = Req.requireParam("id");
                let (pid, row) = loadOr404(c#actor, rawId);
                let rid = (r#idToStr)(row);
                let listPath = "${c#basePath}/${r#slug}";
                let detailPath = "${listPath}/${Url.encodePathSegment(rid)}";
                let impacts = match r#impactPreviewFn {
                    case Some(impFn) => impFn(pid)
                    case None        => Nil
                };
                View.toResponse(Ui.deleteConfirmPage(
                    ctx, r#slug, r#title, r#singularTitle, listPath, detailPath, (r#rowTitle)(row), impacts
                ))
            };

            // 9. POST /<slug>/:id/delete — Execute delete
            let handleDelete = () -> {
                let ctx = getCtx();
                requirePerm(r#slug, Perm.Delete, ctx);
                let SiteContext.SiteContext(c) = ctx;
                let rawId = Req.requireParam("id");
                let (pid, row) = loadOr404(c#actor, rawId);
                let rid = (r#idToStr)(row);
                let listPath = "${c#basePath}/${r#slug}";
                let detailPath = "${listPath}/${Url.encodePathSegment(rid)}";
                match r#deleteFn {
                    case None => HttpError.notFound("Deleting ${r#title} is not supported")
                    case Some(df) =>
                        match df(c#actor, pid) {
                            case Err(msg) =>
                                Session.putFlash(Types.flashErrKey(), msg);
                                Response.seeOther(detailPath)
                            case Ok(()) =>
                                let beforeMap = match (r#formCodecOpt, r#toFormOpt) {
                                    case (Some(fc), Some(toF)) => Codec.encodeFormMap(fc, toF(row))
                                    case _                     => Map.empty()
                                };
                                let diffJson = Audit.computeDiffJson(beforeMap, Map.empty());
                                recordAuditIfEnabled(
                                    r#auditRecordFn, c#actor, rid, "delete",
                                    "Deleted ${(r#rowTitle)(row)}", diffJson
                                );
                                Session.putFlash(Types.flashOkKey(), "Deleted ${(r#rowTitle)(row)}.");
                                Response.seeOther(listPath)
                        }
                }
            };

            // 10. GET /<slug>/:id/actions/:action — Typed action input form page
            let handleActionGet = () -> {
                let ctx = getCtx();
                let SiteContext.SiteContext(c) = ctx;
                let rawId = Req.requireParam("id");
                let actSlug = Req.requireParam("action");
                let (_, row) = loadOr404(c#actor, rawId);
                let act = List.find(a -> Action.actionSlug(a) == actSlug, r#rowActions)
                    |> HttpError.orNotFound("Action '${actSlug}' not found");
                match Action.actionPerm(act) {
                    case Some(p) => requirePerm(r#slug, p, ctx)
                    case None    => ()
                };
                let rid = (r#idToStr)(row);
                let listPath = "${c#basePath}/${r#slug}";
                let detailPath = "${listPath}/${Url.encodePathSegment(rid)}";
                let postUrl = "${detailPath}/actions/${Url.encodePathSegment(actSlug)}";
                let formInner = Action.renderActionForm(Map.empty(), ValidationError.empty(), c#csrfToken, act);
                View.toResponse(Ui.actionFormPage(
                    ctx, r#slug, r#title, listPath, detailPath, (r#rowTitle)(row),
                    Action.actionLabel(act), Action.actionDescription(act), Action.actionTone(act),
                    postUrl, formInner
                ))
            };

            // 11. POST /<slug>/:id/actions/:action — Run row action (zero-input or Codec[input])
            let handleActionPost = () -> {
                let ctx = getCtx();
                let SiteContext.SiteContext(c) = ctx;
                let rawId = Req.requireParam("id");
                let actSlug = Req.requireParam("action");
                let (_, row) = loadOr404(c#actor, rawId);
                let act = List.find(a -> Action.actionSlug(a) == actSlug, r#rowActions)
                    |> HttpError.orNotFound("Action '${actSlug}' not found");
                match Action.actionPerm(act) {
                    case Some(p) => requirePerm(r#slug, p, ctx)
                    case None    => ()
                };
                let rid = (r#idToStr)(row);
                let listPath = "${c#basePath}/${r#slug}";
                let detailPath = "${listPath}/${Url.encodePathSegment(rid)}";
                let postUrl = "${detailPath}/actions/${Url.encodePathSegment(actSlug)}";
                let rawForm = Req.formParams();
                match Action.runRowAction(row, rawForm, act) {
                    case Err(errs) =>
                        let formInner = Action.renderActionForm(rawForm, errs, c#csrfToken, act);
                        View.toResponseWithStatus(
                            Status.unprocessableEntity(),
                            Ui.actionFormPage(
                                ctx, r#slug, r#title, listPath, detailPath, (r#rowTitle)(row),
                                Action.actionLabel(act), Action.actionDescription(act), Action.actionTone(act),
                                postUrl, formInner
                            )
                        )
                    case Ok(outcome) =>
                        match outcome {
                            case ActionOutcome.ErrMessage(_) => ()
                            case _ =>
                                recordAuditIfEnabled(
                                    r#auditRecordFn, c#actor, rid, "action:${actSlug}",
                                    "${Action.actionLabel(act)} on ${(r#rowTitle)(row)}",
                                    Audit.computeDiffJson(Map.empty(), rawForm)
                                )
                        };
                        applyOutcomeRedirect(c#basePath, detailPath, outcome)
                }
            };

            // 12. POST /<slug>/bulk/:action — Execute bulk action on selected IDs
            let handleBulkPost = () -> {
                let ctx = getCtx();
                let SiteContext.SiteContext(c) = ctx;
                let listPath = "${c#basePath}/${r#slug}";
                let bulkSlug = Req.requireParam("action");
                let ba = List.find(b -> Action.bulkSlug(b) == bulkSlug, r#bulkActions)
                    |> HttpError.orNotFound("Bulk action '${bulkSlug}' not found");
                match Action.bulkPerm(ba) {
                    case Some(p) => requirePerm(r#slug, p, ctx)
                    case None    => ()
                };
                let rawIds = Req.formFieldAll("ids");
                let parsedIds = List.filterMap(r#parseId, rawIds);
                if (List.isEmpty(parsedIds)) {
                    Session.putFlash(Types.flashErrKey(), "Select at least one ${r#singularTitle} first.");
                    Response.seeOther(listPath)
                } else {
                    let allowedIds = List.filter(cid -> Option.nonEmpty((r#getFn)(c#actor, cid)), parsedIds);
                    if (List.isEmpty(allowedIds)) {
                        HttpError.notFound("Selected ${r#title} not found")
                    } else {
                        let outcome = Action.runBulk(allowedIds, ba);
                        match outcome {
                            case ActionOutcome.ErrMessage(_) => ()
                            case _ =>
                                recordAuditIfEnabled(
                                    r#auditRecordFn, c#actor, "*", "bulk:${bulkSlug}",
                                    "${Action.bulkLabel(ba)} (${List.length(allowedIds)} items)", "[]"
                                )
                        };
                        applyOutcomeRedirect(c#basePath, listPath, outcome)
                    }
                }
            };

            // 13. POST /<slug>/:id/inlines/:inline — Create inline child row
            let handleInlineCreate = () -> {
                let ctx = getCtx();
                requirePerm(r#slug, Perm.Edit, ctx);
                let SiteContext.SiteContext(c) = ctx;
                let rawId = Req.requireParam("id");
                let inlSlug = Req.requireParam("inline");
                let (pid, row) = loadOr404(c#actor, rawId);
                let inl = List.find(i -> Inline.inlineSlug(i) == inlSlug, r#inlines)
                    |> HttpError.orNotFound("Inline '${inlSlug}' not found");
                let detailPath = "${c#basePath}/${r#slug}/${Url.encodePathSegment((r#idToStr)(row))}";
                let rawForm = Req.formParams();
                match Inline.runCreate(pid, rawForm, inl) {
                    case Err(errs) =>
                        if (Htmx.wantsFragment()) {
                            Htmx.fragmentWithStatus(
                                Status.unprocessableEntity(),
                                Inline.renderInline(detailPath, c#csrfToken, pid, Some((rawForm, errs)), None, inl)
                            )
                        } else {
                            Session.putFlash(Types.flashErrKey(), "Please check the ${Inline.inlineTitle(inl)} fields.");
                            Response.seeOther(detailPath)
                        }
                    case Ok(outcome) =>
                        let msgOpt = match outcome {
                            case ActionOutcome.OkMessage(m)     => Some(m)
                            case ActionOutcome.OkRedirect(m, _) => Some(m)
                            case ActionOutcome.ErrMessage(m)    => Some(m)
                        };
                        match outcome {
                            case ActionOutcome.ErrMessage(_) => ()
                            case _ =>
                                recordAuditIfEnabled(
                                    r#auditRecordFn, c#actor, (r#idToStr)(row), "inline_create:${inlSlug}",
                                    "Added item in ${Inline.inlineTitle(inl)}", "[]"
                                )
                        };
                        if (Htmx.wantsFragment()) {
                            Htmx.fragment(Inline.renderInline(detailPath, c#csrfToken, pid, None, msgOpt, inl))
                        } else {
                            applyOutcomeRedirect(c#basePath, detailPath, outcome)
                        }
                }
            };

            // 14. POST /<slug>/:id/inlines/:inline/:childId — Update inline child row
            let handleInlineUpdate = () -> {
                let ctx = getCtx();
                requirePerm(r#slug, Perm.Edit, ctx);
                let SiteContext.SiteContext(c) = ctx;
                let rawId = Req.requireParam("id");
                let inlSlug = Req.requireParam("inline");
                let childId = Req.requireParam("childId");
                let (pid, row) = loadOr404(c#actor, rawId);
                let inl = List.find(i -> Inline.inlineSlug(i) == inlSlug, r#inlines)
                    |> HttpError.orNotFound("Inline '${inlSlug}' not found");
                let detailPath = "${c#basePath}/${r#slug}/${Url.encodePathSegment((r#idToStr)(row))}";
                let rawForm = Req.formParams();
                match Inline.runUpdate(pid, childId, rawForm, inl) {
                    case Err(_) =>
                        if (Htmx.wantsFragment()) {
                            Htmx.fragmentWithStatus(
                                Status.unprocessableEntity(),
                                Inline.renderInline(detailPath, c#csrfToken, pid, None, Some("Validation failed for ${childId}."), inl)
                            )
                        } else {
                            Session.putFlash(Types.flashErrKey(), "Validation failed updating ${Inline.inlineTitle(inl)}.");
                            Response.seeOther(detailPath)
                        }
                    case Ok(outcome) =>
                        let msgOpt = match outcome {
                            case ActionOutcome.OkMessage(m)     => Some(m)
                            case ActionOutcome.OkRedirect(m, _) => Some(m)
                            case ActionOutcome.ErrMessage(m)    => Some(m)
                        };
                        if (Htmx.wantsFragment()) {
                            Htmx.fragment(Inline.renderInline(detailPath, c#csrfToken, pid, None, msgOpt, inl))
                        } else {
                            applyOutcomeRedirect(c#basePath, detailPath, outcome)
                        }
                }
            };

            // 15. POST /<slug>/:id/inlines/:inline/:childId/delete — Delete inline child row
            let handleInlineDelete = () -> {
                let ctx = getCtx();
                requirePerm(r#slug, Perm.Edit, ctx);
                let SiteContext.SiteContext(c) = ctx;
                let rawId = Req.requireParam("id");
                let inlSlug = Req.requireParam("inline");
                let childId = Req.requireParam("childId");
                let (pid, row) = loadOr404(c#actor, rawId);
                let inl = List.find(i -> Inline.inlineSlug(i) == inlSlug, r#inlines)
                    |> HttpError.orNotFound("Inline '${inlSlug}' not found");
                let detailPath = "${c#basePath}/${r#slug}/${Url.encodePathSegment((r#idToStr)(row))}";
                let outcome = Inline.runDelete(pid, childId, inl);
                let msgOpt = match outcome {
                    case ActionOutcome.OkMessage(m)     => Some(m)
                    case ActionOutcome.OkRedirect(m, _) => Some(m)
                    case ActionOutcome.ErrMessage(m)    => Some(m)
                };
                if (Htmx.wantsFragment()) {
                    Htmx.fragment(Inline.renderInline(detailPath, c#csrfToken, pid, None, msgOpt, inl))
                } else {
                    applyOutcomeRedirect(c#basePath, detailPath, outcome)
                }
            };

            Router.empty()
                |> Router.get(slugPath, handleList)
                |> Router.post(slugPath, handleCreate)
                |> Router.get("${slugPath}/new", handleNew)
                |> Router.get("${slugPath}/export.csv", handleCsv)
                |> Router.get("${slugPath}/_lookup", handleLookup)
                |> Router.post("${slugPath}/bulk/:action", handleBulkPost)
                |> Router.get("${slugPath}/:id", handleDetail)
                |> Router.post("${slugPath}/:id", handleUpdate)
                |> Router.get("${slugPath}/:id/delete", handleDeleteConfirm)
                |> Router.post("${slugPath}/:id/delete", handleDelete)
                |> Router.get("${slugPath}/:id/actions/:action", handleActionGet)
                |> Router.post("${slugPath}/:id/actions/:action", handleActionPost)
                |> Router.post("${slugPath}/:id/inlines/:inline", handleInlineCreate)
                |> Router.post("${slugPath}/:id/inlines/:inline/:childId", handleInlineUpdate)
                |> Router.post("${slugPath}/:id/inlines/:inline/:childId/delete", handleInlineDelete)
        };

        let globalSearchFn = (basePath, actor, qText, limit) ->
            if (not r#searchable or String.isEmpty(String.trim(qText))) {
                Nil
            } else {
                let lq = Types.withSearch(qText, Types.emptyQuery(limit));
                let lr = (r#listFn)(actor, lq);
                Types.resultItems(lr) |> List.map(row -> {
                    let rid = (r#idToStr)(row);
                    SearchHit.SearchHit({
                        resourceSlug  = r#slug,
                        resourceTitle = r#title,
                        id            = rid,
                        title         = (r#rowTitle)(row),
                        subtitle      = "#${rid}",
                        href          = "${basePath}/${r#slug}/${Url.encodePathSegment(rid)}"
                    })
                })
            };

        AdminPanel.AdminPanel({
            slug          = r#slug,
            title         = r#title,
            singularTitle = r#singularTitle,
            description   = r#description,
            badge         = r#badge,
            searchable    = r#searchable,
            canCreate     = Option.nonEmpty(r#createFn) and Option.nonEmpty(r#formCodecOpt),
            mountRoutes   = mountFn,
            globalSearch  = globalSearchFn
        })
    }

}
