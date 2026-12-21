pub mod Weft.Admin.Filter {
    use Weft.Admin.Filter.FilterKind
    use Weft.Admin.Filter.FilterOption
    use Weft.Admin.Filter.FilterSpec
    use Weft.Admin.Types
    use Weft.Admin.Types.ListQuery
    use Weft.Sql.Expr.SortDir

    ///
    /// Selectable choice within a facet filter.
    ///
    pub enum FilterOption {
        case FilterOption({
            value = String,
            label = String
        })
    }

    pub def opt(value: String, label: String): FilterOption =
        FilterOption.FilterOption({ value = value, label = label })

    ///
    /// Filter behavior / UI control kind.
    ///
    pub enum FilterKind {
        case Exact(List[FilterOption])
        case BoolFacet(String, String)
        case DateRange
        case NumRange
        case TextContains
    }

    ///
    /// Declarative sidebar filter specification.
    ///
    pub enum FilterSpec {
        case FilterSpec({
            key    = String,
            column = String,
            label  = String,
            kind   = FilterKind
        })
    }

    // =========================================================================
    // Filter Constructors
    // =========================================================================

    pub def exact(key: String, label: String, options: List[(String, String)]): FilterSpec =
        FilterSpec.FilterSpec({
            key    = key,
            column = key,
            label  = label,
            kind   = FilterKind.Exact(List.map(match (v, l) -> opt(v, l), options))
        })

    pub def enumFacet(key: String, label: String, values: List[String]): FilterSpec =
        exact(key, label, List.map(v -> (v, Types.humanize(v)), values))

    pub def boolFacet(key: String, label: String, trueLabel: String, falseLabel: String): FilterSpec =
        FilterSpec.FilterSpec({
            key    = key,
            column = key,
            label  = label,
            kind   = FilterKind.BoolFacet(trueLabel, falseLabel)
        })

    pub def dateRange(key: String, label: String): FilterSpec =
        FilterSpec.FilterSpec({
            key    = key,
            column = key,
            label  = label,
            kind   = FilterKind.DateRange
        })

    pub def numRange(key: String, label: String): FilterSpec =
        FilterSpec.FilterSpec({
            key    = key,
            column = key,
            label  = label,
            kind   = FilterKind.NumRange
        })

    pub def textContains(key: String, label: String): FilterSpec =
        FilterSpec.FilterSpec({
            key    = key,
            column = key,
            label  = label,
            kind   = FilterKind.TextContains
        })

    pub def withColumn(colName: String, f: FilterSpec): FilterSpec = {
        let FilterSpec.FilterSpec(r) = f;
        FilterSpec.FilterSpec({ column = colName | r })
    }

    pub def filterKey(f: FilterSpec): String    = let FilterSpec.FilterSpec(r) = f; r#key
    pub def filterColumn(f: FilterSpec): String = let FilterSpec.FilterSpec(r) = f; r#column
    pub def filterLabel(f: FilterSpec): String  = let FilterSpec.FilterSpec(r) = f; r#label
    pub def filterKind(f: FilterSpec): FilterKind = let FilterSpec.FilterSpec(r) = f; r#kind

    // =========================================================================
    // Query Parameter Parsing
    // =========================================================================

    ///
    /// Parses HTTP query parameters (`q`, `f_<key>`, `sort`, `dir`, `page`, `per_page`)
    /// into a normalized `ListQuery`. Only filter keys matching declared `filters`
    /// (including `<key>_min` / `<key>_max` for range filters) are kept.
    ///
    pub def parseListQuery(
        rawParams: Map[String, String],
        declaredFilters: List[FilterSpec],
        defaultSortCol: Option[String],
        defaultSortDir: SortDir,
        defaultPerPage: Int32
    ): ListQuery = {
        let allowedKeys = List.foldLeft((acc, fs) -> {
            let k = filterKey(fs);
            match filterKind(fs) {
                case FilterKind.DateRange => Set.insert("${k}_min", Set.insert("${k}_max", acc))
                case FilterKind.NumRange  => Set.insert("${k}_min", Set.insert("${k}_max", acc))
                case _                    => Set.insert(k, acc)
            }
        }, Set.empty(), declaredFilters);

        let search = Map.getWithDefault("q", "", rawParams) |> String.trim;

        let filtersMap = Map.toList(rawParams)
            |> List.foldLeft((acc, pair) -> {
                let (k, v) = pair;
                match String.stripPrefix({substr = "f_"}, k) {
                    case None => acc
                    case Some(fkey) =>
                        let tv = String.trim(v);
                        if (not String.isEmpty(tv) and Set.memberOf(fkey, allowedKeys))
                            Map.insert(fkey, tv, acc)
                        else
                            acc
                }
            }, Map.empty());

        let sortCol = match Map.get("sort", rawParams) {
            case Some(s) if not String.isEmpty(String.trim(s)) => Some(String.trim(s))
            case _ => defaultSortCol
        };

        let sortDir = match Map.get("dir", rawParams) {
            case Some(d) =>
                if (String.toLowerCase(String.trim(d)) == "asc") SortDir.Asc
                else SortDir.Desc
            case None => defaultSortDir
        };

        let page = match Map.get("page", rawParams) |> Option.flatMap(s -> Int32.fromString(String.trim(s))) {
            case Some(p) => Int32.max(1, p)
            case None    => 1
        };

        let perPage = match Map.get("per_page", rawParams) |> Option.flatMap(s -> Int32.fromString(String.trim(s))) {
            case Some(pp) => Int32.max(5, Int32.min(200, pp))
            case None     => Int32.max(5, Int32.min(200, defaultPerPage))
        };

        ListQuery.ListQuery({
            search  = search,
            filters = filtersMap,
            sortCol = sortCol,
            sortDir = sortDir,
            page    = page,
            perPage = perPage
        })
    }

}
