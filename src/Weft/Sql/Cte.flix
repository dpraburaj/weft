pub mod Weft.Sql.Cte {
    use Weft.Sql.Cte
    use Weft.Sql.Query
    use Weft.SqlValue

    ///
    /// Common Table Expression (`WITH [RECURSIVE] name [(cols)] AS [[NOT] MATERIALIZED] (...)`),
    /// composable on `Query`, `Insert`, `Update`, and `Delete` (matching SQLAlchemy's `.cte()`).
    ///
    pub enum Cte {
        case Cte({
            name         = String,
            columns      = List[String],
            recursive    = Bool,
            materialized = Option[Bool],
            bodySql      = String,
            bodyParams   = List[SqlValue]
        })
    }

    ///
    /// Creates a non-recursive CTE from `query` named `name`.
    ///
    pub def make(name: String, q: Query): Cte = {
        let (sql, params) = Query.toSql(q);
        Cte.Cte({
            name         = name,
            columns      = Nil,
            recursive    = false,
            materialized = None,
            bodySql      = sql,
            bodyParams   = params
        })
    }

    ///
    /// Creates a non-recursive CTE with explicit output column names.
    ///
    pub def withColumns(name: String, cols: List[String], q: Query): Cte = {
        let Cte.Cte(r) = make(name, q);
        Cte.Cte({ columns = cols | r })
    }

    ///
    /// Creates a `WITH RECURSIVE` CTE using `UNION ALL` between `baseQuery` and `recursiveQuery`.
    ///
    pub def recursive(
        name: String,
        cols: List[String],
        baseQuery: Query,
        recursiveQuery: Query
    ): Cte = {
        let (bSql, bParams) = Query.toSql(baseQuery);
        let (rSql, rParams) = Query.toSql(recursiveQuery);
        Cte.Cte({
            name         = name,
            columns      = cols,
            recursive    = true,
            materialized = None,
            bodySql      = "${bSql} UNION ALL ${rSql}",
            bodyParams   = List.append(bParams, rParams)
        })
    }

    ///
    /// Creates a `WITH RECURSIVE` CTE using deduplicating `UNION` between `baseQuery` and `recursiveQuery`.
    ///
    pub def recursiveUnion(
        name: String,
        cols: List[String],
        baseQuery: Query,
        recursiveQuery: Query
    ): Cte = {
        let (bSql, bParams) = Query.toSql(baseQuery);
        let (rSql, rParams) = Query.toSql(recursiveQuery);
        Cte.Cte({
            name         = name,
            columns      = cols,
            recursive    = true,
            materialized = None,
            bodySql      = "${bSql} UNION ${rSql}",
            bodyParams   = List.append(bParams, rParams)
        })
    }

    ///
    /// Adds PostgreSQL / SQLite 3.35+ `AS MATERIALIZED (...)` optimization hint.
    ///
    pub def materialized(cte: Cte): Cte = {
        let Cte.Cte(r) = cte;
        Cte.Cte({ materialized = Some(true) | r })
    }

    ///
    /// Adds PostgreSQL / SQLite 3.35+ `AS NOT MATERIALIZED (...)` optimization hint.
    ///
    pub def notMaterialized(cte: Cte): Cte = {
        let Cte.Cte(r) = cte;
        Cte.Cte({ materialized = Some(false) | r })
    }

    pub def name(cte: Cte): String =
        let Cte.Cte(r) = cte;
        r#name

    pub def isRecursive(cte: Cte): Bool =
        let Cte.Cte(r) = cte;
        r#recursive

    ///
    /// Renders an ordered list of CTEs into `("WITH [RECURSIVE] ... ", orderedParams)`.
    /// Returns `("", Nil)` when `ctes` is empty.
    ///
    pub def renderWithClause(ctes: List[Cte]): (String, List[SqlValue]) =
        if (List.isEmpty(ctes)) {
            ("", Nil)
        } else {
            let anyRec = List.exists(isRecursive, ctes);
            let kw = if (anyRec) "WITH RECURSIVE " else "WITH ";
            let defs = List.map(c -> {
                let Cte.Cte(r) = c;
                let colsSql = if (List.isEmpty(r#columns))
                    ""
                else
                    " (" + String.intercalate(", ", r#columns) + ")";
                let matSql = match r#materialized {
                    case Some(true)  => " MATERIALIZED"
                    case Some(false) => " NOT MATERIALIZED"
                    case None        => ""
                };
                "${r#name}${colsSql} AS${matSql} (${r#bodySql})"
            }, ctes);
            let params = List.flatMap(c -> {
                let Cte.Cte(r) = c;
                r#bodyParams
            }, ctes);
            ("${kw}${String.intercalate(", ", defs)} ", params)
        }

}
