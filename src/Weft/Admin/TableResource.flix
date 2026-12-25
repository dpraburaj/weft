pub mod Weft.Admin.TableResource {
    use Time.Clock
    use Weft.Admin.Action
    use Weft.Admin.Action.BulkAction
    use Weft.Admin.Action.RowAction
    use Weft.Admin.Audit
    use Weft.Admin.Field.Column
    use Weft.Admin.Field.Fieldset
    use Weft.Admin.Field.Widget
    use Weft.Admin.Filter
    use Weft.Admin.Filter.FilterKind
    use Weft.Admin.Filter.FilterSpec
    use Weft.Admin.Inline.InlineSection
    use Weft.Admin.Resource
    use Weft.Admin.Resource.AdminPanel
    use Weft.Admin.TableResource
    use Weft.Admin.Types
    use Weft.Admin.Types.ActionOutcome
    use Weft.Admin.Types.CascadeImpact
    use Weft.Admin.Types.DetailCard
    use Weft.Admin.Types.DetailMeta
    use Weft.Admin.Types.ListQuery
    use Weft.Admin.Types.ListResult
    use Weft.Admin.Types.LookupOption
    use Weft.Admin.Types.Perm
    use Weft.Admin.Types.Tone
    use Weft.Auth.Principal
    use Weft.Codec
    use Weft.Db
    use Weft.DbError
    use Weft.DbError.Kind
    use Weft.Page
    use Weft.Row
    use Weft.Sql.Dialect
    use Weft.Sql.Dialect.SqlType
    use Weft.Sql.Expr
    use Weft.Sql.Expr.SortDir
    use Weft.Sql.Insert
    use Weft.Sql.Schema.ColumnDef
    use Weft.Sql.TableCodec
    use Weft.Sql.Update
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// Tier 1 zero-boilerplate admin resource built directly from a `TableCodec[row]` and
    /// `Codec[form]`. Automatically generates dialect-aware SQLite & PostgreSQL queries with:
    /// - Whitelisted, wildcard-escaped search (`LIKE` / `ILIKE`)
    /// - Sidebar facet filters with live grouped counts
    /// - Whitelisted sorting & pagination
    /// - `FormView`-backed create/edit/delete with optional optimistic locking
    /// - Foreign-key lookup endpoint (`/_lookup`) & cascade delete impact previews
    /// - Formula-safe CSV export & automatic field-level audit diffs (`_weft_admin_audit`)
    ///
    pub enum TableResource[id: Type, row: Type, form: Type] {
        case TableResource({
            slug             = String,
            title            = String,
            singularTitle    = String,
            description      = Option[String],
            badge            = Option[String],
            tableCodec       = TableCodec[row],
            formCodec        = Codec[form],
            pkCol            = String,
            autoIncPk        = Bool,
            idToStr          = row -> String,
            idToSql          = id -> SqlValue,
            parseId          = String -> Option[id],
            fromInsertedId   = Int64 -> Option[id],
            pkFromForm       = Option[form -> id],
            defaultId        = id,
            fromForm         = (id, form) -> row,
            toForm           = row -> form,
            rowTitle         = row -> String,
            columns          = List[Column[row]],
            searchCols       = List[String],
            sortCols         = List[String],
            defaultSortCol   = Option[String],
            defaultSortDir   = SortDir,
            defaultPerPage   = Int32,
            filters          = List[FilterSpec],
            fieldsets        = List[Fieldset],
            widgets          = Map[String, Widget],
            detailHeaderFn   = Option[row -> DetailMeta],
            detailCardsFn    = Option[row -> List[DetailCard]],
            versionCol       = Option[(String, row -> String)],
            childRefs        = List[(String, String, String)],
            csvExportEnabled = Bool,
            auditEnabled     = Bool,
            readOnly         = Bool,
            rowActions       = List[RowAction[row, {Db, DbError, Clock}]],
            bulkActions      = List[BulkAction[id, {Db, DbError, Clock}]],
            inlines          = List[InlineSection[id, {Db, DbError, Clock}]],
            scopeSql         = Option[Principal -> Option[(String, List[SqlValue])]]
        })
    }

    // =========================================================================
    // Constructors (Auto-Increment Int64, Int32, and Explicit Text PK)
    // =========================================================================

    ///
    /// Starts a `TableResource` for a table with an auto-increment `Int64` primary key (`idCol`).
    ///
    pub def makeId64(
        slug: String,
        title: String,
        singularTitle: String,
        tableCodec: TableCodec[row],
        formCodec: Codec[form],
        idCol: String,
        getId: row -> Int64,
        fromForm: (Int64, form) -> row,
        toForm: row -> form
    ): TableResource[Int64, row, form] =
        TableResource.TableResource({
            slug             = slug,
            title            = title,
            singularTitle    = singularTitle,
            description      = None,
            badge            = None,
            tableCodec       = tableCodec,
            formCodec        = formCodec,
            pkCol            = idCol,
            autoIncPk        = true,
            idToStr          = r -> "${getId(r)}",
            idToSql          = i -> ToSql.toSql(i),
            parseId          = Int64.fromString,
            fromInsertedId   = i -> Some(i),
            pkFromForm       = None,
            defaultId        = 0i64,
            fromForm         = fromForm,
            toForm           = toForm,
            rowTitle         = r -> "${singularTitle} #${getId(r)}",
            columns          = Nil,
            searchCols       = Nil,
            sortCols         = idCol :: Nil,
            defaultSortCol   = Some(idCol),
            defaultSortDir   = SortDir.Desc,
            defaultPerPage   = 25,
            filters          = Nil,
            fieldsets        = Nil,
            widgets          = Map.empty(),
            detailHeaderFn   = None,
            detailCardsFn    = None,
            versionCol       = None,
            childRefs        = Nil,
            csvExportEnabled = false,
            auditEnabled     = false,
            readOnly         = false,
            rowActions       = Nil,
            bulkActions      = Nil,
            inlines          = Nil,
            scopeSql         = None
        })

    ///
    /// Starts a `TableResource` for a table with an explicit `TEXT` primary key (UUID, slug, key).
    ///
    pub def makeTextPk(
        slug: String,
        title: String,
        singularTitle: String,
        tableCodec: TableCodec[row],
        formCodec: Codec[form],
        pkCol: String,
        getId: row -> String,
        pkFromForm: form -> String,
        fromForm: (String, form) -> row,
        toForm: row -> form
    ): TableResource[String, row, form] =
        TableResource.TableResource({
            slug             = slug,
            title            = title,
            singularTitle    = singularTitle,
            description      = None,
            badge            = None,
            tableCodec       = tableCodec,
            formCodec        = formCodec,
            pkCol            = pkCol,
            autoIncPk        = false,
            idToStr          = getId,
            idToSql          = s -> ToSql.toSql(s),
            parseId          = s -> if (String.isEmpty(String.trim(s))) None else Some(s),
            fromInsertedId   = _ -> None,
            pkFromForm       = Some(pkFromForm),
            defaultId        = "",
            fromForm         = fromForm,
            toForm           = toForm,
            rowTitle         = r -> getId(r),
            columns          = Nil,
            searchCols       = Nil,
            sortCols         = pkCol :: Nil,
            defaultSortCol   = Some(pkCol),
            defaultSortDir   = SortDir.Asc,
            defaultPerPage   = 25,
            filters          = Nil,
            fieldsets        = Nil,
            widgets          = Map.empty(),
            detailHeaderFn   = None,
            detailCardsFn    = None,
            versionCol       = None,
            childRefs        = Nil,
            csvExportEnabled = false,
            auditEnabled     = false,
            readOnly         = false,
            rowActions       = Nil,
            bulkActions      = Nil,
            inlines          = Nil,
            scopeSql         = None
        })

    // =========================================================================
    // Configuration Combinators
    // =========================================================================

    pub def withDescription(desc: String, tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ description = Some(desc) | r })
    }

    pub def withBadge(b: String, tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ badge = Some(b) | r })
    }

    pub def withRowTitle(f: row -> String, tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ rowTitle = f | r })
    }

    pub def withColumns(cols: List[Column[row]], tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ columns = cols | r })
    }

    pub def withSearchable(cols: List[String], tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ searchCols = cols | r })
    }

    pub def withSortable(cols: List[String], tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ sortCols = List.append(r#sortCols, cols) | r })
    }

    pub def withDefaultSort(col: String, dir: SortDir, tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ defaultSortCol = Some(col), defaultSortDir = dir | r })
    }

    pub def withPerPage(n: Int32, tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ defaultPerPage = Int32.max(5, Int32.min(200, n)) | r })
    }

    pub def withFilter(fs: FilterSpec, tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ filters = List.append(r#filters, fs :: Nil) | r })
    }

    pub def withFieldsets(fss: List[Fieldset], tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ fieldsets = fss | r })
    }

    pub def withWidget(fieldName: String, w: Widget, tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ widgets = Map.insert(fieldName, w, r#widgets) | r })
    }

    pub def withDetailHeader(f: row -> DetailMeta, tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ detailHeaderFn = Some(f) | r })
    }

    pub def withDetailCards(f: row -> List[DetailCard], tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ detailCardsFn = Some(f) | r })
    }

    pub def withOptimisticLock(colName: String, extract: row -> String, tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ versionCol = Some((colName, extract)) | r })
    }

    ///
    /// Declares a dependent child table (`childTableName.fkCol`) whose row count is displayed
    /// on the delete confirmation page as a cascade impact preview.
    ///
    pub def withChildRef(tableLabel: String, childTableName: String, fkCol: String, tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr;
        TableResource.TableResource({ childRefs = List.append(r#childRefs, (tableLabel, childTableName, fkCol) :: Nil) | r })
    }

    pub def withCsvExport(tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ csvExportEnabled = true | r })
    }

    pub def withAudit(tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ auditEnabled = true | r })
    }

    pub def asReadOnly(tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ readOnly = true | r })
    }

    pub def withRowAction(act: RowAction[row, {Db, DbError, Clock}], tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr;
        TableResource.TableResource({ rowActions = List.append(r#rowActions, act :: Nil) | r })
    }

    pub def withBulkAction(ba: BulkAction[id, {Db, DbError, Clock}], tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr;
        TableResource.TableResource({ bulkActions = List.append(r#bulkActions, ba :: Nil) | r })
    }

    pub def withInline(inl: InlineSection[id, {Db, DbError, Clock}], tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr;
        TableResource.TableResource({ inlines = List.append(r#inlines, inl :: Nil) | r })
    }

    ///
    /// Restricts every SQL read/count/get to rows matching a principal-derived SQL predicate
    /// `(sqlFragment, params)` for multi-tenant or role-scoped isolation.
    ///
    pub def withRowScope(
        scopeFn: Principal -> Option[(String, List[SqlValue])],
        tr: TableResource[id, row, form]
    ): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr; TableResource.TableResource({ scopeSql = Some(scopeFn) | r })
    }

    ///
    /// Adds a built-in `"delete_selected"` bulk action guarded by `Perm.Delete`.
    ///
    pub def withBulkDelete(tr: TableResource[id, row, form]): TableResource[id, row, form] = {
        let TableResource.TableResource(r) = tr;
        let tName = Dialect.quoteIdent(TableCodec.name(r#tableCodec));
        let pkQ = Dialect.quoteIdent(r#pkCol);
        let idToSqlFn = r#idToSql;
        let sing = r#singularTitle;
        let ba = Action.bulk("delete_selected", "Delete selected", ids -> {
            let deleted = List.foldLeft((acc, cid) -> {
                let res = DbError.runToResult(() ->
                    Db.transaction(() ->
                        Db.execute("DELETE FROM ${tName} WHERE ${pkQ} = ?", idToSqlFn(cid) :: Nil)
                    )
                );
                match res {
                    case Ok(n)  => acc + n
                    case Err(_) => acc
                }
            }, 0, ids);
            ActionOutcome.OkMessage("Deleted ${deleted} ${sing} record(s).")
        })
            |> Action.bulkWithTone(Tone.Danger)
            |> Action.bulkRequirePermission(Perm.Delete);
        withBulkAction(ba, tr)
    }

    // =========================================================================
    // Safe Whitelisted Dialect-Aware SQL Engine
    // =========================================================================

    def escapeLikePattern(s: String): String =
        s
            |> String.replace({src = "\\"}, {dst = "\\\\"})
            |> String.replace({src = "%"}, {dst = "\\%"})
            |> String.replace({src = "_"}, {dst = "\\_"})

    def columnTypeMap(tc: TableCodec[row]): Map[String, SqlType] =
        List.foldLeft((acc, cd) -> {
            let ColumnDef.ColumnDef(c) = cd;
            Map.insert(c#name, c#sqlType, acc)
        }, Map.empty(), TableCodec.columnDefs(tc))

    def bindTypedFilterValue(colTypeOpt: Option[SqlType], dialect: Dialect, rawVal: String): SqlValue =
        match colTypeOpt {
            case Some(SqlType.Boolean) =>
                let isTrue = String.toLowerCase(rawVal) == "true" or rawVal == "1";
                match dialect {
                    case Dialect.Postgres => ToSql.toSql(isTrue)
                    case _                => ToSql.toSql(if (isTrue) 1 else 0)
                }
            case Some(SqlType.Int) =>
                if (rawVal == "true") ToSql.toSql(1)
                else if (rawVal == "false") ToSql.toSql(0)
                else match Int32.fromString(rawVal) {
                    case Some(n) => ToSql.toSql(n)
                    case None    => ToSql.toSql(rawVal)
                }
            case Some(SqlType.BigInt) =>
                if (rawVal == "true") ToSql.toSql(1i64)
                else if (rawVal == "false") ToSql.toSql(0i64)
                else match Int64.fromString(rawVal) {
                    case Some(n) => ToSql.toSql(n)
                    case None    => ToSql.toSql(rawVal)
                }
            case Some(SqlType.Float) =>
                match Float64.fromString(rawVal) {
                    case Some(n) => ToSql.toSql(n)
                    case None    => ToSql.toSql(rawVal)
                }
            case _ =>
                ToSql.toSql(rawVal)
        }

    def buildWhere(
        dialect: Dialect,
        validCols: Set[String],
        colTypes: Map[String, SqlType],
        searchCols: List[String],
        filters: List[FilterSpec],
        scopeOpt: Option[(String, List[SqlValue])],
        lq: ListQuery,
        excludeFilterKey: Option[String]
    ): (String, List[SqlValue]) = {
        let clauses0 = Nil;
        let params0 = Nil;

        let (c1, p1) = match scopeOpt {
            case Some((sqlFrag, ps)) => ("(${sqlFrag})" :: clauses0, List.append(List.reverse(ps), params0))
            case None                => (clauses0, params0)
        };

        let searchTerm = Types.querySearch(lq);
        let safeSearchCols = List.filter(c -> Set.memberOf(c, validCols), searchCols);
        let (c2, p2) = if (String.isEmpty(searchTerm) or List.isEmpty(safeSearchCols)) {
            (c1, p1)
        } else {
            let pat = "%${escapeLikePattern(searchTerm)}%";
            let parts = List.map(col -> {
                let qcol = Dialect.quoteIdent(col);
                match dialect {
                    case Dialect.Postgres => "CAST(${qcol} AS TEXT) ILIKE ? ESCAPE '\\'"
                    case _                => "LOWER(CAST(${qcol} AS TEXT)) LIKE LOWER(?) ESCAPE '\\'"
                }
            }, safeSearchCols);
            let exprSql = "(" + String.intercalate(" OR ", parts) + ")";
            let bindVals = List.map(_ -> ToSql.toSql(pat), safeSearchCols);
            (exprSql :: c1, List.append(List.reverse(bindVals), p1))
        };

        let (c3, p3) = List.foldLeft((acc, fs) -> {
            let (cs, ps) = acc;
            let fk = Filter.filterKey(fs);
            let col = Filter.filterColumn(fs);
            if (excludeFilterKey == Some(fk) or not Set.memberOf(col, validCols)) {
                acc
            } else {
                let qcol = Dialect.quoteIdent(col);
                let colTypeOpt = Map.get(col, colTypes);
                match Filter.filterKind(fs) {
                    case FilterKind.Exact(_) =>
                        match Types.queryFilter(fk, lq) {
                            case Some(v) =>
                                ("${qcol} = ?" :: cs, bindTypedFilterValue(colTypeOpt, dialect, v) :: ps)
                            case None => acc
                        }
                    case FilterKind.BoolFacet(_, _) =>
                        match Types.queryFilter(fk, lq) {
                            case Some(v) =>
                                ("${qcol} = ?" :: cs, bindTypedFilterValue(colTypeOpt, dialect, v) :: ps)
                            case None => acc
                        }
                    case FilterKind.TextContains =>
                        match Types.queryFilter(fk, lq) {
                            case Some(v) =>
                                let pat = "%${escapeLikePattern(v)}%";
                                let sql = match dialect {
                                    case Dialect.Postgres => "CAST(${qcol} AS TEXT) ILIKE ? ESCAPE '\\'"
                                    case _                => "LOWER(CAST(${qcol} AS TEXT)) LIKE LOWER(?) ESCAPE '\\'"
                                };
                                (sql :: cs, ToSql.toSql(pat) :: ps)
                            case None => acc
                        }
                    case FilterKind.DateRange =>
                        let (csA, psA) = match Types.queryFilter("${fk}_min", lq) {
                            case Some(v) => ("${qcol} >= ?" :: cs, ToSql.toSql(v) :: ps)
                            case None    => (cs, ps)
                        };
                        match Types.queryFilter("${fk}_max", lq) {
                            case Some(v) => ("${qcol} <= ?" :: csA, ToSql.toSql(v) :: psA)
                            case None    => (csA, psA)
                        }
                    case FilterKind.NumRange =>
                        let (csA, psA) = match Types.queryFilter("${fk}_min", lq) {
                            case Some(v) => ("${qcol} >= ?" :: cs, bindTypedFilterValue(colTypeOpt, dialect, v) :: ps)
                            case None    => (cs, ps)
                        };
                        match Types.queryFilter("${fk}_max", lq) {
                            case Some(v) => ("${qcol} <= ?" :: csA, bindTypedFilterValue(colTypeOpt, dialect, v) :: psA)
                            case None    => (csA, psA)
                        }
                }
            }
        }, (c2, p2), filters);

        if (List.isEmpty(c3)) ("", Nil)
        else ("WHERE " + String.intercalate(" AND ", List.reverse(c3)), List.reverse(p3))
    }

    def normalizeFacetKey(kind: FilterKind, rawKey: String): String = match kind {
        case FilterKind.BoolFacet(_, _) =>
            let low = String.toLowerCase(String.trim(rawKey));
            if (low == "1" or low == "t" or low == "true") "true" else "false"
        case _ => rawKey
    }

    def computeFacetCounts(
        dialect: Dialect,
        tableQuoted: String,
        validCols: Set[String],
        colTypes: Map[String, SqlType],
        searchCols: List[String],
        filters: List[FilterSpec],
        scopeOpt: Option[(String, List[SqlValue])],
        lq: ListQuery
    ): Map[String, Map[String, Int64]] \ {Db, DbError} =
        List.foldLeft((acc, fs) -> {
            let fk = Filter.filterKey(fs);
            let col = Filter.filterColumn(fs);
            let shouldCount = match Filter.filterKind(fs) {
                case FilterKind.Exact(_)        => true
                case FilterKind.BoolFacet(_, _) => true
                case _                          => false
            };
            if (not shouldCount or not Set.memberOf(col, validCols)) {
                acc
            } else {
                let qcol = Dialect.quoteIdent(col);
                let (whereSql, params) = buildWhere(
                    dialect, validCols, colTypes, searchCols, filters, scopeOpt, lq, Some(fk)
                );
                let sql = "SELECT CAST(${qcol} AS TEXT) AS fval, COUNT(*) AS cnt FROM ${tableQuoted} ${whereSql} GROUP BY ${qcol}";
                let rows = Db.queryRows(sql, params);
                let bucket = List.foldLeft((m, row) -> {
                    match Row.getString("fval", row) {
                        case Some(k) =>
                            let norm = normalizeFacetKey(Filter.filterKind(fs), k);
                            let n = Row.getInt64("cnt", row) |> Option.getWithDefault(0i64);
                            let prev = Map.getWithDefault(norm, 0i64, m);
                            Map.insert(norm, prev + n, m)
                        case None => m
                    }
                }, Map.empty(), rows);
                Map.insert(fk, bucket, acc)
            }
        }, Map.empty(), filters)

    // =========================================================================
    // Projection to `Resource` and `AdminPanel`
    // =========================================================================

    ///
    /// Projects `TableResource` into a full `Resource[id, row, form, {Db, DbError, Clock}]`
    /// so you can layer additional custom actions, detail cards, or hooks if desired.
    ///
    pub def toResource(tr: TableResource[id, row, form]): Resource[id, row, form, {Db, DbError, Clock}] = {
        let TableResource.TableResource(r) = tr;
        let tc = r#tableCodec;
        let validCols = List.foldLeft((s, c) -> Set.insert(c, s), Set.empty(), TableCodec.columns(tc));
        let colTypes = columnTypeMap(tc);
        let tableQuoted = Dialect.quoteIdent(TableCodec.name(tc));
        let selectCols = TableCodec.columns(tc) |> List.map(Dialect.quoteIdent) |> String.intercalate(", ");
        let pkQ = Dialect.quoteIdent(r#pkCol);
        let allowedSortSet = List.foldLeft((s, c) ->
            if (Set.memberOf(c, validCols)) Set.insert(c, s) else s,
            Set.empty(),
            r#sortCols
        );

        let resolveScope = actor -> match r#scopeSql {
            case Some(sf) => sf(actor)
            case None     => None
        };

        let listFn = (actor, lq) -> {
            let dialect = Db.dialect();
            let scopeOpt = resolveScope(actor);
            let (whereSql, params) = buildWhere(
                dialect, validCols, colTypes, r#searchCols, r#filters, scopeOpt, lq, None
            );
            let countRows = Db.queryRows("SELECT COUNT(*) AS cnt FROM ${tableQuoted} ${whereSql}", params);
            let total = match List.head(countRows) {
                case Some(cr) => Row.getInt64("cnt", cr) |> Option.getWithDefault(0i64)
                case None     => 0i64
            };
            let orderCol = match Types.querySortCol(lq) {
                case Some(sc) if Set.memberOf(sc, allowedSortSet) => sc
                case _ =>
                    match r#defaultSortCol {
                        case Some(dc) if Set.memberOf(dc, validCols) => dc
                        case _ => r#pkCol
                    }
            };
            let dirSql = if (Types.querySortDir(lq) == SortDir.Asc) "ASC" else "DESC";
            let lim = Types.queryPerPage(lq);
            let off = Page.offset(Types.queryPage(lq), lim);
            let listSql = "SELECT ${selectCols} FROM ${tableQuoted} ${whereSql} ORDER BY ${Dialect.quoteIdent(orderCol)} ${dirSql} LIMIT ? OFFSET ?";
            let rows = Db.queryRows(listSql, List.append(params, ToSql.toSql(lim) :: ToSql.toSql(off) :: Nil));
            let decoded = List.map(row -> TableCodec.decode(tc, row), rows);
            let facets = computeFacetCounts(
                dialect, tableQuoted, validCols, colTypes, r#searchCols, r#filters, scopeOpt, lq
            );
            Types.makeListResult(decoded, total, Types.queryPage(lq), lim)
                |> Types.withFacetCounts(facets)
        };

        let getFn = (actor, pid) -> {
            let scopeOpt = resolveScope(actor);
            let (whereSql, params) = match scopeOpt {
                case Some((sf, sp)) => ("WHERE ${pkQ} = ? AND (${sf})", (r#idToSql)(pid) :: sp)
                case None           => ("WHERE ${pkQ} = ?", (r#idToSql)(pid) :: Nil)
            };
            let rows = Db.queryRows("SELECT ${selectCols} FROM ${tableQuoted} ${whereSql} LIMIT 1", params);
            match List.head(rows) {
                case Some(row) => Some(TableCodec.decode(tc, row))
                case None      => None
            }
        };

        let insertQuotedPairs = pairs ->
            List.foldLeft(
                (ins, pair) -> {
                    let (cName, sqlVal) = pair;
                    Insert.setExpr(Dialect.quoteIdent(cName), Expr.raw("?", sqlVal :: Nil), ins)
                },
                Insert.table(tableQuoted),
                pairs
            );

        let createFn = (actor, formVal) -> {
            let scopeOpt = resolveScope(actor);
            let res = DbError.runToResult(() ->
                Db.transaction(() -> {
                    let createdRes = if (r#autoIncPk) {
                        let draft = (r#fromForm)(r#defaultId, formVal);
                        let newId64 = insertQuotedPairs(TableCodec.encodeNewPairs(tc, draft)) |> Insert.insertAndGetId;
                        match (r#fromInsertedId)(newId64) {
                            case Some(idVal) => Ok(idVal)
                            case None        => Err("Failed to map inserted primary key")
                        }
                    } else {
                        match r#pkFromForm {
                            case Some(pkFn) =>
                                let pkVal = pkFn(formVal);
                                let fullRow = (r#fromForm)(pkVal, formVal);
                                let _ = insertQuotedPairs(TableCodec.encodeAllPairs(tc, fullRow)) |> Insert.execute;
                                Ok(pkVal)
                            case None =>
                                Err("Non-autoincrement TableResource missing pkFromForm")
                        }
                    };
                    match createdRes {
                        case Ok(idVal) if Option.nonEmpty(scopeOpt) =>
                            if (Option.isEmpty(getFn(actor, idVal)))
                                DbError.raise(Kind.ConstraintViolation, "Created ${r#singularTitle} is outside your authorized scope")
                            else
                                Ok(idVal)
                        case other => other
                    }
                })
            );
            match res {
                case Ok(Ok(idVal))   => Ok(idVal)
                case Ok(Err(msg))    => Err(msg)
                case Err((_, dbMsg)) => Err("Database error: ${dbMsg}")
            }
        };

        let updateFn = (actor, pid, formVal, submittedVerOpt) ->
            if (Option.nonEmpty(r#versionCol) and Option.isEmpty(submittedVerOpt)) {
                Err("CONFLICT: This ${r#singularTitle} requires a version token. Please reload and retry.")
            } else {
                let scopeOpt = resolveScope(actor);
                let updatedRow = (r#fromForm)(pid, formVal);
                let pairs = TableCodec.encodeNewPairs(tc, updatedRow)
                    |> List.filter(match (colName, _) -> colName != r#pkCol);
                let res = DbError.runToResult(() ->
                    Db.transaction(() -> {
                        let u0 = List.foldLeft(
                            (acc, pair) -> {
                                let (cName, sqlVal) = pair;
                                Update.setExpr(Dialect.quoteIdent(cName), Expr.raw("?", sqlVal :: Nil), acc)
                            },
                            Update.table(tableQuoted),
                            pairs
                        );
                        let u1 = Update.whereRaw("${pkQ} = ?", (r#idToSql)(pid) :: Nil, u0);
                        let uScoped = match scopeOpt {
                            case Some((sf, sp)) => Update.whereRaw("(${sf})", sp, u1)
                            case None           => u1
                        };
                        let u2 = match (r#versionCol, submittedVerOpt) {
                            case (Some((vCol, _)), Some(sv)) if Set.memberOf(vCol, validCols) =>
                                let qv = Dialect.quoteIdent(vCol);
                                let vBind = bindTypedFilterValue(Map.get(vCol, colTypes), Db.dialect(), sv);
                                Update.whereRaw("${qv} = ?", vBind :: Nil, uScoped)
                            case _ => uScoped
                        };
                        let affected = Update.execute(u2);
                        if (affected > 0 and Option.nonEmpty(scopeOpt) and Option.isEmpty(getFn(actor, pid)))
                            DbError.raise(Kind.ConstraintViolation, "Updated ${r#singularTitle} cannot be moved outside your authorized scope")
                        else
                            affected
                    })
                );
                match res {
                    case Ok(0) if Option.nonEmpty(r#versionCol) =>
                        Err("CONFLICT: This ${r#singularTitle} was updated by someone else. Please reload and retry.")
                    case Ok(0) if Option.nonEmpty(scopeOpt) =>
                        Err("Not authorized to update this ${r#singularTitle}.")
                    case Ok(_)           => Ok(())
                    case Err((_, dbMsg)) => Err("Database error: ${dbMsg}")
                }
            };

        let deleteFn = (actor, pid) -> {
            let scopeOpt = resolveScope(actor);
            let (whereSql, params) = match scopeOpt {
                case Some((sf, sp)) => ("WHERE ${pkQ} = ? AND (${sf})", (r#idToSql)(pid) :: sp)
                case None           => ("WHERE ${pkQ} = ?", (r#idToSql)(pid) :: Nil)
            };
            let res = DbError.runToResult(() ->
                Db.execute("DELETE FROM ${tableQuoted} ${whereSql}", params)
            );
            match res {
                case Ok(_)           => Ok(())
                case Err((_, dbMsg)) => Err("Cannot delete ${r#singularTitle}: ${dbMsg}")
            }
        };

        let impactFn = pid ->
            List.filterMap(match (tblLabel, childTbl, fkCol) -> {
                let sql = "SELECT COUNT(*) AS cnt FROM ${Dialect.quoteIdent(childTbl)} WHERE ${Dialect.quoteIdent(fkCol)} = ?";
                let res = DbError.runToResult(() -> Db.queryRows(sql, (r#idToSql)(pid) :: Nil));
                match res {
                    case Ok(row :: _) =>
                        let n = Row.getInt64("cnt", row) |> Option.getWithDefault(0i64);
                        if (n > 0i64) Some(CascadeImpact.CascadeImpact({ tableLabel = tblLabel, count = n })) else None
                    case _ => None
                }
            }, r#childRefs);

        let base0 = Resource.make(r#slug, r#title, r#singularTitle, r#idToStr, r#parseId, listFn, getFn)
            |> Resource.withRowTitle(r#rowTitle)
            |> Resource.withColumns(r#columns)
            |> Resource.withSearchable(not List.isEmpty(r#searchCols))
            |> Resource.withSortable(Set.toList(allowedSortSet))
            |> Resource.withPerPage(r#defaultPerPage)
            |> Resource.withFilters(r#filters)
            |> Resource.withFieldsets(r#fieldsets);

        let base1 = match r#description {
            case Some(d) => Resource.withDescription(d, base0)
            case None    => base0
        };
        let base2 = match r#badge {
            case Some(b) => Resource.withBadge(b, base1)
            case None    => base1
        };
        let base3 = match r#defaultSortCol {
            case Some(dc) => Resource.withDefaultSort(dc, r#defaultSortDir, base2)
            case None     => base2
        };
        let base4 = Map.toList(r#widgets) |> List.foldLeft((acc, pair) -> {
            let (fn, w) = pair;
            Resource.withWidget(fn, w, acc)
        }, base3);
        let base5 = match r#detailHeaderFn {
            case Some(hf) => Resource.withDetailHeader(hf, base4)
            case None     => base4
        };
        let base6 = match r#detailCardsFn {
            case Some(cf) => Resource.withDetailCards(cf, base5)
            case None     => base5
        };
        let base7 = if (r#readOnly) {
            base6
        } else {
            let withForm = base6
                |> Resource.withForm(r#formCodec, r#toForm)
                |> Resource.onCreate(createFn)
                |> Resource.onDelete(deleteFn);
            match r#versionCol {
                case Some((_, extractVer)) =>
                    withForm |> Resource.onUpdateVersioned(extractVer, updateFn)
                case None =>
                    withForm |> Resource.onUpdate((a, i, f) -> updateFn(a, i, f, None))
            }
        };
        let base8 = if (r#csvExportEnabled) Resource.withCsvExport(base7) else base7;
        let base9 = if (List.isEmpty(r#childRefs)) base8 else Resource.withImpactPreview(impactFn, base8);
        let base10 = if (r#auditEnabled) {
            let slugStr = r#slug;
            Resource.withAuditHooks(
                (actor, recId, act, sum, diff) -> Audit.record(actor, slugStr, recId, act, sum, diff),
                recId -> Audit.listForRecord(slugStr, recId, 50),
                base9
            )
        } else {
            base9
        };
        let base11 = List.foldLeft((acc, a) -> Resource.withRowAction(a, acc), base10, r#rowActions);
        let base12 = List.foldLeft((acc, b) -> Resource.withBulkAction(b, acc), base11, r#bulkActions);
        List.foldLeft((acc, i) -> Resource.withInline(i, acc), base12, r#inlines)
    }

    ///
    /// Finalizes `TableResource` directly into an `AdminPanel[{Db, DbError, Clock}]`.
    ///
    pub def toPanel(tr: TableResource[id, row, form]): AdminPanel[{Db, DbError, Clock}] =
        Resource.toPanel(toResource(tr))

}
