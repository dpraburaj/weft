pub mod Weft.Sql.Window {
    use Weft.Sql.Expr
    use Weft.Sql.Func
    use Weft.Sql.NullsOrder
    use Weft.Sql.SortDir
    use Weft.Sql.Window.FrameBound
    use Weft.Sql.Window.FrameUnit
    use Weft.Sql.Window.WindowSpec
    use Weft.SqlValue

    ///
    /// SQL window frame boundary (`UNBOUNDED PRECEDING`, `n PRECEDING`, `CURRENT ROW`,
    /// `n FOLLOWING`, `UNBOUNDED FOLLOWING`).
    ///
    pub enum FrameBound with Eq {
        case UnboundedPreceding
        case Preceding(Int32)
        case CurrentRow
        case Following(Int32)
        case UnboundedFollowing
    }

    instance ToString[FrameBound] {
        pub def toString(b: FrameBound): String = match b {
            case FrameBound.UnboundedPreceding => "UNBOUNDED PRECEDING"
            case FrameBound.Preceding(n)       => "${Int32.max(0, n)} PRECEDING"
            case FrameBound.CurrentRow         => "CURRENT ROW"
            case FrameBound.Following(n)       => "${Int32.max(0, n)} FOLLOWING"
            case FrameBound.UnboundedFollowing => "UNBOUNDED FOLLOWING"
        }
    }

    ///
    /// SQL window frame unit (`ROWS`, `RANGE`, `GROUPS`).
    ///
    pub enum FrameUnit with Eq {
        case Rows
        case Range
        case Groups
    }

    instance ToString[FrameUnit] {
        pub def toString(u: FrameUnit): String = match u {
            case FrameUnit.Rows   => "ROWS"
            case FrameUnit.Range  => "RANGE"
            case FrameUnit.Groups => "GROUPS"
        }
    }

    ///
    /// SQL window specification (`PARTITION BY ... ORDER BY ... ROWS/RANGE BETWEEN ... AND ...`),
    /// matching SQLAlchemy's `.over(partition_by=..., order_by=..., rows=..., range_=...)`.
    ///
    pub enum WindowSpec {
        case WindowSpec({
            baseWindow  = Option[String],
            partitions  = List[Expr],
            orderBys    = List[(Expr, SortDir, Option[NullsOrder])],
            frame       = Option[(FrameUnit, FrameBound, FrameBound)]
        })
    }

    // --- WindowSpec Builders ---

    pub def spec(): WindowSpec =
        WindowSpec.WindowSpec({
            baseWindow = None,
            partitions = Nil,
            orderBys   = Nil,
            frame      = None
        })

    ///
    /// References an existing named `WINDOW` clause as the base of this spec.
    ///
    pub def extending(windowName: String, ws: WindowSpec): WindowSpec = {
        let WindowSpec.WindowSpec(r) = ws;
        WindowSpec.WindowSpec({ baseWindow = Some(windowName) | r })
    }

    pub def partitionBy(cols: List[String], ws: WindowSpec): WindowSpec =
        partitionByExprs(List.map(Expr.col, cols), ws)

    pub def partitionByExprs(exprs: List[Expr], ws: WindowSpec): WindowSpec = {
        let WindowSpec.WindowSpec(r) = ws;
        WindowSpec.WindowSpec({ partitions = List.append(List.reverse(exprs), r#partitions) | r })
    }

    pub def orderBy(colName: String, dir: SortDir, ws: WindowSpec): WindowSpec =
        orderByExpr(Expr.col(colName), dir, None, ws)

    pub def orderByAsc(colName: String, ws: WindowSpec): WindowSpec =
        orderBy(colName, SortDir.Asc, ws)

    pub def orderByDesc(colName: String, ws: WindowSpec): WindowSpec =
        orderBy(colName, SortDir.Desc, ws)

    pub def orderByNulls(colName: String, dir: SortDir, nulls: NullsOrder, ws: WindowSpec): WindowSpec =
        orderByExpr(Expr.col(colName), dir, Some(nulls), ws)

    pub def orderByExpr(e: Expr, dir: SortDir, nullsOpt: Option[NullsOrder], ws: WindowSpec): WindowSpec = {
        let WindowSpec.WindowSpec(r) = ws;
        WindowSpec.WindowSpec({ orderBys = (e, dir, nullsOpt) :: r#orderBys | r })
    }

    pub def rowsBetween(startBound: FrameBound, endBound: FrameBound, ws: WindowSpec): WindowSpec = {
        let WindowSpec.WindowSpec(r) = ws;
        WindowSpec.WindowSpec({ frame = Some((FrameUnit.Rows, startBound, endBound)) | r })
    }

    pub def rangeBetween(startBound: FrameBound, endBound: FrameBound, ws: WindowSpec): WindowSpec = {
        let WindowSpec.WindowSpec(r) = ws;
        WindowSpec.WindowSpec({ frame = Some((FrameUnit.Range, startBound, endBound)) | r })
    }

    pub def groupsBetween(startBound: FrameBound, endBound: FrameBound, ws: WindowSpec): WindowSpec = {
        let WindowSpec.WindowSpec(r) = ws;
        WindowSpec.WindowSpec({ frame = Some((FrameUnit.Groups, startBound, endBound)) | r })
    }

    ///
    /// Compiles a `WindowSpec` into `(innerSpecSql, orderedParams)` (without outer parentheses).
    ///
    pub def toSpecSql(ws: WindowSpec): (String, List[SqlValue]) = {
        let WindowSpec.WindowSpec(r) = ws;
        let baseParts = match r#baseWindow {
            case Some(name) => name :: Nil
            case None       => Nil
        };
        let orderedParts = List.reverse(r#partitions);
        let (partList, partParams) = if (List.isEmpty(orderedParts)) {
            (Nil, Nil)
        } else {
            let pSql = orderedParts |> List.map(e -> fst(Expr.toSql(e))) |> String.intercalate(", ");
            let pParams = List.flatMap(e -> snd(Expr.toSql(e)), orderedParts);
            ("PARTITION BY ${pSql}" :: Nil, pParams)
        };
        let orderedOrders = List.reverse(r#orderBys);
        let (ordList, ordParams) = if (List.isEmpty(orderedOrders)) {
            (Nil, Nil)
        } else {
            let oSql = orderedOrders |> List.map(match (e, dir, nullsOpt) -> {
                let (es, _) = Expr.toSql(e);
                match nullsOpt {
                    case Some(n) => "${es} ${dir} ${n}"
                    case None    => "${es} ${dir}"
                }
            }) |> String.intercalate(", ");
            let oParams = List.flatMap(match (e, _, _) -> snd(Expr.toSql(e)), orderedOrders);
            ("ORDER BY ${oSql}" :: Nil, oParams)
        };
        let frameList = match r#frame {
            case Some((unit, startB, endB)) => "${unit} BETWEEN ${startB} AND ${endB}" :: Nil
            case None                       => Nil
        };
        let clauses = List.append(baseParts, List.append(partList, List.append(ordList, frameList)));
        (String.intercalate(" ", clauses), List.append(partParams, ordParams))
    }

    // --- OVER Combinators ---

    ///
    /// Attaches an inline `OVER (<windowSpec>)` clause to any aggregate or window function `Expr`.
    ///
    pub def over(ws: WindowSpec, fnExpr: Expr): Expr = {
        let (fnSql, fnParams) = Expr.toSql(fnExpr);
        let (specSql, specParams) = toSpecSql(ws);
        Expr.raw("${fnSql} OVER (${specSql})", List.append(fnParams, specParams))
    }

    ///
    /// Attaches a reference to a named `WINDOW` clause (`<fnExpr> OVER <windowName>`).
    ///
    pub def overNamed(windowName: String, fnExpr: Expr): Expr = {
        let (fnSql, fnParams) = Expr.toSql(fnExpr);
        Expr.raw("${fnSql} OVER ${windowName}", fnParams)
    }

    // --- Built-in Ranking & Value Window Functions ---

    pub def rowNumber(): Expr                      = Func.call0("ROW_NUMBER")
    pub def rank(): Expr                           = Func.call0("RANK")
    pub def denseRank(): Expr                      = Func.call0("DENSE_RANK")
    pub def ntile(buckets: Int32): Expr            = Func.call1("NTILE", Expr.lit(buckets))
    pub def percentRank(): Expr                    = Func.call0("PERCENT_RANK")
    pub def cumeDist(): Expr                       = Func.call0("CUME_DIST")

    pub def lag(e: Expr): Expr                     = Func.call1("LAG", e)
    pub def lagOffset(e: Expr, offset: Int32): Expr = Func.call2("LAG", e, Expr.lit(offset))
    pub def lagWithDefault(e: Expr, offset: Int32, defExpr: Expr): Expr =
        Func.call3("LAG", e, Expr.lit(offset), defExpr)

    pub def lead(e: Expr): Expr                    = Func.call1("LEAD", e)
    pub def leadOffset(e: Expr, offset: Int32): Expr = Func.call2("LEAD", e, Expr.lit(offset))
    pub def leadWithDefault(e: Expr, offset: Int32, defExpr: Expr): Expr =
        Func.call3("LEAD", e, Expr.lit(offset), defExpr)

    pub def firstValue(e: Expr): Expr              = Func.call1("FIRST_VALUE", e)
    pub def lastValue(e: Expr): Expr               = Func.call1("LAST_VALUE", e)
    pub def nthValue(e: Expr, n: Int32): Expr      = Func.call2("NTH_VALUE", e, Expr.lit(n))

}
