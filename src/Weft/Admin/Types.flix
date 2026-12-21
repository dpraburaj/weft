pub mod Weft.Admin.Types {
    use Weft.Auth.Principal
    use Weft.Sql.Expr.SortDir
    use Weft.Url
    use Weft.View

    import java.lang.Throwable
    import java.time.Instant
    import java.time.ZoneOffset
    import java.time.format.DateTimeFormatter

    ///
    /// Semantic visual tone for badges, buttons, KPI cards, and alerts.
    ///
    pub enum Tone with Eq, ToString {
        case Neutral
        case Primary
        case Success
        case Warning
        case Danger
        case Info
    }

    pub def toneClass(t: Tone): String = match t {
        case Tone.Neutral => "wa-tone-neutral"
        case Tone.Primary => "wa-tone-primary"
        case Tone.Success => "wa-tone-success"
        case Tone.Warning => "wa-tone-warning"
        case Tone.Danger  => "wa-tone-danger"
        case Tone.Info    => "wa-tone-info"
    }

    ///
    /// Granular per-resource authorization action checked by `AdminSite`'s authorizer.
    ///
    pub enum Perm with Eq {
        case View
        case Create
        case Edit
        case Delete
        case Export
        case RunAction(String)
    }

    instance ToString[Perm] {
        pub def toString(p: Perm): String = match p {
            case Perm.View            => "view"
            case Perm.Create          => "create"
            case Perm.Edit            => "edit"
            case Perm.Delete          => "delete"
            case Perm.Export          => "export"
            case Perm.RunAction(slug) => "action:${slug}"
        }
    }

    ///
    /// Parsed list query parameters (search term, active filters, sort column/dir, pagination).
    ///
    pub enum ListQuery {
        case ListQuery({
            search  = String,
            filters = Map[String, String],
            sortCol = Option[String],
            sortDir = SortDir,
            page    = Int32,
            perPage = Int32
        })
    }

    pub def emptyQuery(perPage: Int32): ListQuery =
        ListQuery.ListQuery({
            search  = "",
            filters = Map.empty(),
            sortCol = None,
            sortDir = SortDir.Desc,
            page    = 1,
            perPage = Int32.max(1, perPage)
        })

    pub def querySearch(q: ListQuery): String               = let ListQuery.ListQuery(r) = q; r#search
    pub def queryFilters(q: ListQuery): Map[String, String] = let ListQuery.ListQuery(r) = q; r#filters
    pub def queryFilter(key: String, q: ListQuery): Option[String] = Map.get(key, queryFilters(q))
    pub def querySortCol(q: ListQuery): Option[String]      = let ListQuery.ListQuery(r) = q; r#sortCol
    pub def querySortDir(q: ListQuery): SortDir             = let ListQuery.ListQuery(r) = q; r#sortDir
    pub def queryPage(q: ListQuery): Int32                  = let ListQuery.ListQuery(r) = q; r#page
    pub def queryPerPage(q: ListQuery): Int32               = let ListQuery.ListQuery(r) = q; r#perPage

    pub def withSearch(s: String, q: ListQuery): ListQuery = {
        let ListQuery.ListQuery(r) = q;
        ListQuery.ListQuery({ search = String.trim(s), page = 1 | r })
    }

    pub def withFilter(key: String, value: String, q: ListQuery): ListQuery = {
        let ListQuery.ListQuery(r) = q;
        let trimmed = String.trim(value);
        let next = if (String.isEmpty(trimmed)) Map.remove(key, r#filters)
                   else Map.insert(key, trimmed, r#filters);
        ListQuery.ListQuery({ filters = next, page = 1 | r })
    }

    pub def withoutFilter(key: String, q: ListQuery): ListQuery = {
        let ListQuery.ListQuery(r) = q;
        ListQuery.ListQuery({ filters = Map.remove(key, r#filters), page = 1 | r })
    }

    pub def clearFilters(q: ListQuery): ListQuery = {
        let ListQuery.ListQuery(r) = q;
        ListQuery.ListQuery({ search = "", filters = Map.empty(), page = 1 | r })
    }

    pub def withSort(col: String, dir: SortDir, q: ListQuery): ListQuery = {
        let ListQuery.ListQuery(r) = q;
        ListQuery.ListQuery({ sortCol = Some(col), sortDir = dir, page = 1 | r })
    }

    pub def withPage(p: Int32, q: ListQuery): ListQuery = {
        let ListQuery.ListQuery(r) = q;
        ListQuery.ListQuery({ page = Int32.max(1, p) | r })
    }

    pub def withPerPage(pp: Int32, q: ListQuery): ListQuery = {
        let ListQuery.ListQuery(r) = q;
        ListQuery.ListQuery({ perPage = Int32.max(1, Int32.min(200, pp)), page = 1 | r })
    }

    ///
    /// Paginated list result returned by any resource `list` handler, optionally carrying
    /// per-facet option counts (`Map[filterKey, Map[optionValue, count]]`).
    ///
    pub enum ListResult[row] {
        case ListResult({
            items       = List[row],
            totalItems  = Int64,
            page        = Int32,
            perPage     = Int32,
            facetCounts = Map[String, Map[String, Int64]]
        })
    }

    pub def makeListResult(
        items: List[row],
        totalItems: Int64,
        page: Int32,
        perPage: Int32
    ): ListResult[row] =
        ListResult.ListResult({
            items       = items,
            totalItems  = Int64.max(0i64, totalItems),
            page        = Int32.max(1, page),
            perPage     = Int32.max(1, perPage),
            facetCounts = Map.empty()
        })

    pub def withFacetCounts(
        counts: Map[String, Map[String, Int64]],
        res: ListResult[row]
    ): ListResult[row] = {
        let ListResult.ListResult(r) = res;
        ListResult.ListResult({ facetCounts = counts | r })
    }

    pub def resultItems(r: ListResult[row]): List[row] = let ListResult.ListResult(x) = r; x#items
    pub def resultTotal(r: ListResult[row]): Int64     = let ListResult.ListResult(x) = r; x#totalItems
    pub def resultPage(r: ListResult[row]): Int32      = let ListResult.ListResult(x) = r; x#page
    pub def resultPerPage(r: ListResult[row]): Int32   = let ListResult.ListResult(x) = r; x#perPage
    pub def resultFacetCounts(r: ListResult[row]): Map[String, Map[String, Int64]] =
        let ListResult.ListResult(x) = r; x#facetCounts

    pub def resultTotalPages(r: ListResult[row]): Int32 = {
        let tot = resultTotal(r);
        let pp = Int32.toInt64(resultPerPage(r));
        if (tot <= 0i64) 1
        else Int64.clampToInt32(min = 1, max = 2147483647, (tot + pp - 1i64) / pp)
    }

    ///
    /// Header metadata shown at the top of a record's detail/edit page.
    ///
    pub enum DetailMeta {
        case DetailMeta({
            title     = String,
            subtitle  = Option[String],
            badgeTone = Option[Tone],
            badgeText = Option[String]
        })
    }

    pub def detailMeta(title: String): DetailMeta =
        DetailMeta.DetailMeta({
            title     = title,
            subtitle  = None,
            badgeTone = None,
            badgeText = None
        })

    pub def detailMetaWithBadge(title: String, tone: Tone, badgeText: String): DetailMeta =
        DetailMeta.DetailMeta({
            title     = title,
            subtitle  = None,
            badgeTone = Some(tone),
            badgeText = Some(badgeText)
        })

    pub def withDetailSubtitle(sub: String, m: DetailMeta): DetailMeta = {
        let DetailMeta.DetailMeta(r) = m;
        DetailMeta.DetailMeta({ subtitle = Some(sub) | r })
    }

    ///
    /// Structured summary card rendered on read-only or rich detail pages (e.g., Order totals, Customer info).
    ///
    pub enum DetailCard {
        case DetailCard({
            title = String,
            rows  = List[(String, View)]
        })
    }

    pub def detailCardKv(title: String, rows: List[(String, String)]): DetailCard =
        DetailCard.DetailCard({
            title = title,
            rows  = List.map(match (k, v) -> (k, View.text(v)), rows)
        })

    pub def detailCardViews(title: String, rows: List[(String, View)]): DetailCard =
        DetailCard.DetailCard({
            title = title,
            rows  = rows
        })

    ///
    /// Dashboard KPI summary card.
    ///
    pub enum KpiCard {
        case KpiCard({
            label = String,
            value = String,
            hint  = String,
            tone  = Tone,
            href  = Option[String]
        })
    }

    pub def kpi(label: String, value: String, hint: String): KpiCard =
        KpiCard.KpiCard({
            label = label,
            value = value,
            hint  = hint,
            tone  = Tone.Neutral,
            href  = None
        })

    pub def kpiWithTone(label: String, value: String, hint: String, tone: Tone): KpiCard =
        KpiCard.KpiCard({
            label = label,
            value = value,
            hint  = hint,
            tone  = tone,
            href  = None
        })

    pub def kpiWithLink(href: String, card: KpiCard): KpiCard = {
        let KpiCard.KpiCard(r) = card;
        KpiCard.KpiCard({ href = Some(href) | r })
    }

    ///
    /// Outcome returned by row actions, bulk actions, and inline mutations.
    ///
    pub enum ActionOutcome with Eq {
        case OkMessage(String)
        case OkRedirect(String, String)
        case ErrMessage(String)
    }

    ///
    /// Search result entry returned by global `Cmd+K` search across all registered panels.
    ///
    pub enum SearchHit {
        case SearchHit({
            resourceSlug  = String,
            resourceTitle = String,
            id            = String,
            title         = String,
            subtitle      = String,
            href          = String
        })
    }

    ///
    /// Option entry returned by `/<slug>/_lookup?q=...` for foreign-key autocomplete comboboxes.
    ///
    pub enum LookupOption {
        case LookupOption({
            value = String,
            label = String,
            hint  = Option[String]
        })
    }

    ///
    /// Dependent child row count displayed on delete confirmation pages.
    ///
    pub enum CascadeImpact {
        case CascadeImpact({
            tableLabel = String,
            count      = Int64
        })
    }

    ///
    /// Sidebar navigation entry for a registered panel.
    ///
    pub enum NavItem {
        case NavItem({
            slug      = String,
            title     = String,
            group     = String,
            href      = String,
            badge     = Option[String],
            canCreate = Bool
        })
    }

    ///
    /// Ambient rendering context passed to all admin pages and resource panels.
    ///
    pub enum SiteContext {
        case SiteContext({
            title      = String,
            basePath   = String,
            homeLink   = Option[(String, String)],
            navGroups  = List[(String, List[NavItem])],
            activeSlug = String,
            actor      = Principal,
            flashOk    = Option[String],
            flashErr   = Option[String],
            csrfToken  = String,
            htmxUrl    = Option[String],
            authorize  = (Principal, String, Perm) -> Bool
        })
    }

    pub def can(resourceSlug: String, perm: Perm, ctx: SiteContext): Bool = {
        let SiteContext.SiteContext(c) = ctx;
        (c#authorize)(c#actor, resourceSlug, perm)
    }

    pub def withActiveSlug(slug: String, ctx: SiteContext): SiteContext = {
        let SiteContext.SiteContext(c) = ctx;
        SiteContext.SiteContext({ activeSlug = slug | c })
    }

    // =========================================================================
    // Shared URL, Formatting & Security Helpers
    // =========================================================================

    pub def normalizeBasePath(raw: String): String = {
        let trimmed = String.trim(raw);
        let withSlash = if (String.startsWith({prefix = "/"}, trimmed)) trimmed else "/${trimmed}";
        if (withSlash == "/") ""
        else if (String.endsWith({suffix = "/"}, withSlash))
            String.sliceLeft({end = String.length(withSlash) - 1}, withSlash)
        else
            withSlash
    }

    ///
    /// Open-redirect guard: permits only same-origin relative paths rooted under `basePath`
    /// (rejecting protocol-relative `//evil.com`, schemes, control chars, and backslashes).
    ///
    pub def sanitizeReturnUrl(basePath: String, rawOpt: Option[String], fallback: String): String =
        match rawOpt {
            case None => fallback
            case Some(raw) =>
                let s = String.trim(raw);
                let basePrefix = if (String.isEmpty(basePath)) "/" else "${basePath}/";
                let valid =
                    not String.isEmpty(s) and
                    String.startsWith({prefix = "/"}, s) and
                    not String.startsWith({prefix = "//"}, s) and
                    not String.contains({substr = "\\"}, s) and
                    not String.contains({substr = "\r"}, s) and
                    not String.contains({substr = "\n"}, s) and
                    (s == basePath or String.startsWith({prefix = basePrefix}, s));
                if (valid) s else fallback
        }

    ///
    /// Builds a URL carrying `ListQuery` query parameters (`q`, `f_<key>`, `sort`, `dir`, `page`, `per_page`).
    ///
    pub def buildListUrl(path: String, q: ListQuery): String = {
        let ListQuery.ListQuery(r) = q;
        let searchPair = if (String.isEmpty(r#search)) Nil else ("q", r#search) :: Nil;
        let filterPairs = Map.toList(r#filters)
            |> List.filter(match (_, v) -> not String.isEmpty(v))
            |> List.map(match (k, v) -> ("f_${k}", v));
        let sortPairs = match r#sortCol {
            case None      => Nil
            case Some(col) => ("sort", col) :: ("dir", if (r#sortDir == SortDir.Asc) "asc" else "desc") :: Nil
        };
        let pagePairs = if (r#page <= 1) Nil else ("page", "${r#page}") :: Nil;
        let ppPairs = if (r#perPage == 25) Nil else ("per_page", "${r#perPage}") :: Nil;
        let all = List.flatten(searchPair :: filterPairs :: sortPairs :: pagePairs :: ppPairs :: Nil);
        if (List.isEmpty(all)) path
        else "${path}?${Url.encodeQuery(all)}"
    }

    ///
    /// Formats a UTC epoch-millisecond timestamp as `"YYYY-MM-DD HH:MM:SS UTC"`.
    ///
    pub def formatUtcTimestampMs(ms: Int64): String =
        unsafe IO {
            try {
                let inst = Instant.ofEpochMilli(ms);
                let fmt = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss 'UTC'").withZone(ZoneOffset.UTC);
                fmt.format(inst)
            } catch {
                case _: Throwable => "${ms}"
            }
        }

    ///
    /// Formats integer cents with a currency symbol/prefix (e.g. `1299`, `"$"` -> `"$12.99"`).
    ///
    pub def formatMoneyCents(symbol: String, cents: Int64): String = {
        let neg = cents < 0i64;
        let absVal = if (cents == Int64.minValue()) Int64.maxValue() else Int64.abs(cents);
        let whole = absVal / 100i64;
        let rem = Int64.modulo(absVal, 100i64);
        let remStr = if (rem < 10i64) "0${rem}" else "${rem}";
        let sign = if (neg) "-" else "";
        "${sign}${symbol}${whole}.${remStr}"
    }

    ///
    /// Escapes a CSV cell per RFC 4180 while neutralizing spreadsheet formula injection
    /// (prefixing leading `=`, `+`, `-`, `@`, `\t`, `\r` with `'`).
    ///
    pub def csvEscapeSafe(raw: String): String = {
        let neutralized =
            if (String.startsWith({prefix = "="}, raw) or
                String.startsWith({prefix = "+"}, raw) or
                String.startsWith({prefix = "-"}, raw) or
                String.startsWith({prefix = "@"}, raw) or
                String.startsWith({prefix = "\t"}, raw) or
                String.startsWith({prefix = "\r"}, raw))
                "'${raw}"
            else
                raw;
        let needsQuotes =
            String.contains({substr = ","}, neutralized) or
            String.contains({substr = "\""}, neutralized) or
            String.contains({substr = "\n"}, neutralized) or
            String.contains({substr = "\r"}, neutralized);
        if (needsQuotes) {
            let doubled = String.replace({src = "\""}, {dst = "\"\""}, neutralized);
            "\"${doubled}\""
        } else {
            neutralized
        }
    }

    ///
    /// Converts `snake_case` or `camelCase` identifiers into readable labels (e.g. `"unit_price"` -> `"Unit price"`).
    ///
    pub def humanize(raw: String): String = {
        let spaced = String.replace({src = "_"}, {dst = " "}, String.replace({src = "-"}, {dst = " "}, raw));
        let trimmed = String.trim(spaced);
        if (String.isEmpty(trimmed)) raw
        else {
            let first = String.toUpperCase(String.sliceLeft({end = 1}, trimmed));
            let rest = String.sliceRight({start = 1}, trimmed);
            "${first}${rest}"
        }
    }

    ///
    /// Flash session keys used by `Weft.Admin`.
    ///
    pub def flashOkKey(): String  = "_weft_admin_ok"
    pub def flashErrKey(): String = "_weft_admin_err"

}
