pub mod Weft.Sql.Func {
    use Weft.Sql.Expr
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// Composable SQL function library (inspired by SQLAlchemy's `func.*`).
    ///
    /// Every function produces a `Weft.Sql.Expr` that composes seamlessly with
    /// `Expr.as_`, `Window.over`, `Func.filterWhere`, `Query.select`, `Query.having`,
    /// `Query.orderByExpr`, `Update.setValExpr`, etc.
    ///

    // --- Generic SQL Function Calls ---

    ///
    /// Invokes any SQL function `name(arg1, arg2, ...)` preserving exact parameter ordering.
    ///
    pub def call(name: String, args: List[Expr]): Expr = {
        let argSql = args
            |> List.map(e -> fst(Expr.toSql(e)))
            |> String.intercalate(", ");
        let params: List[SqlValue] = List.flatMap(e -> snd(Expr.toSql(e)), args);
        Expr.raw("${name}(${argSql})", params)
    }

    pub def call0(name: String): Expr                               = Expr.raw("${name}()", Nil)
    pub def call1(name: String, e: Expr): Expr                      = call(name, e :: Nil)
    pub def call2(name: String, e1: Expr, e2: Expr): Expr           = call(name, e1 :: e2 :: Nil)
    pub def call3(name: String, e1: Expr, e2: Expr, e3: Expr): Expr = call(name, e1 :: e2 :: e3 :: Nil)

    ///
    /// Invokes `name(DISTINCT <expr>)` (e.g. `COUNT(DISTINCT user_id)`).
    ///
    pub def callDistinct(name: String, e: Expr): Expr = {
        let (s, ps) = Expr.toSql(e);
        Expr.raw("${name}(DISTINCT ${s})", ps)
    }

    // --- Aggregate Functions ---

    pub def countAll(): Expr                   = Expr.raw("COUNT(*)", Nil)
    pub def count(e: Expr): Expr               = call1("COUNT", e)
    pub def countCol(colName: String): Expr    = count(Expr.col(colName))
    pub def countDistinct(e: Expr): Expr       = callDistinct("COUNT", e)
    pub def countDistinctCol(colName: String): Expr = countDistinct(Expr.col(colName))

    pub def sum(e: Expr): Expr                 = call1("SUM", e)
    pub def sumCol(colName: String): Expr      = sum(Expr.col(colName))
    pub def sumDistinct(e: Expr): Expr         = callDistinct("SUM", e)

    pub def avg(e: Expr): Expr                 = call1("AVG", e)
    pub def avgCol(colName: String): Expr      = avg(Expr.col(colName))

    pub def min(e: Expr): Expr                 = call1("MIN", e)
    pub def minCol(colName: String): Expr      = min(Expr.col(colName))

    pub def max(e: Expr): Expr                 = call1("MAX", e)
    pub def maxCol(colName: String): Expr      = max(Expr.col(colName))

    ///
    /// SQLite `GROUP_CONCAT(expr, sep)` aggregate.
    ///
    pub def groupConcat(e: Expr, sep: String): Expr =
        call2("GROUP_CONCAT", e, Expr.lit(sep))

    ///
    /// PostgreSQL `STRING_AGG(expr, sep)` aggregate.
    ///
    pub def stringAgg(e: Expr, sep: String): Expr =
        call2("STRING_AGG", e, Expr.lit(sep))

    ///
    /// PostgreSQL `ARRAY_AGG(expr)` aggregate.
    ///
    pub def arrayAgg(e: Expr): Expr =
        call1("ARRAY_AGG", e)

    ///
    /// SQLite `json_group_array(expr)` aggregate.
    ///
    pub def jsonGroupArray(e: Expr): Expr =
        call1("json_group_array", e)

    ///
    /// PostgreSQL `json_agg(expr)` aggregate.
    ///
    pub def jsonAgg(e: Expr): Expr =
        call1("json_agg", e)

    ///
    /// SQL-standard filtered aggregate (`<aggExpr> FILTER (WHERE <condExpr>)`),
    /// supported natively by both SQLite 3.30+ and PostgreSQL!
    ///
    pub def filterWhere(condExpr: Expr, aggExpr: Expr): Expr = {
        let (as_, ap) = Expr.toSql(aggExpr);
        let (cs, cp) = Expr.toSql(condExpr);
        Expr.raw("${as_} FILTER (WHERE ${cs})", List.append(ap, cp))
    }

    // --- Null & Comparison Functions ---

    pub def coalesce(exprs: List[Expr]): Expr =
        call("COALESCE", exprs)

    pub def coalesce2(a: Expr, b: Expr): Expr =
        call2("COALESCE", a, b)

    pub def coalesceCol(colName: String, fallbackVal: a): Expr with ToSql[a] =
        coalesce2(Expr.col(colName), Expr.lit(fallbackVal))

    pub def nullif(a: Expr, b: Expr): Expr =
        call2("NULLIF", a, b)

    pub def greatest(exprs: List[Expr]): Expr =
        call("GREATEST", exprs)

    pub def least(exprs: List[Expr]): Expr =
        call("LEAST", exprs)

    // --- String Functions ---

    pub def lower(e: Expr): Expr                                  = call1("LOWER", e)
    pub def upper(e: Expr): Expr                                  = call1("UPPER", e)
    pub def trim(e: Expr): Expr                                   = call1("TRIM", e)
    pub def ltrim(e: Expr): Expr                                  = call1("LTRIM", e)
    pub def rtrim(e: Expr): Expr                                  = call1("RTRIM", e)
    pub def length(e: Expr): Expr                                 = call1("LENGTH", e)
    pub def substr(e: Expr, startPos: Int32, len: Int32): Expr    = call3("SUBSTR", e, Expr.lit(startPos), Expr.lit(len))
    pub def replace(e: Expr, src: String, dst: String): Expr      = call3("REPLACE", e, Expr.lit(src), Expr.lit(dst))
    pub def instr(e: Expr, needle: String): Expr                  = call2("INSTR", e, Expr.lit(needle))
    pub def concatWs(sep: String, exprs: List[Expr]): Expr        = call("CONCAT_WS", Expr.lit(sep) :: exprs)

    // --- Math Functions ---

    pub def abs(e: Expr): Expr                       = call1("ABS", e)
    pub def round(e: Expr): Expr                     = call1("ROUND", e)
    pub def roundTo(e: Expr, digits: Int32): Expr    = call2("ROUND", e, Expr.lit(digits))
    pub def ceil(e: Expr): Expr                      = call1("CEIL", e)
    pub def floor(e: Expr): Expr                     = call1("FLOOR", e)
    pub def power(base: Expr, exp: Expr): Expr       = call2("POWER", base, exp)
    pub def sqrt(e: Expr): Expr                      = call1("SQRT", e)
    pub def sign(e: Expr): Expr                      = call1("SIGN", e)

    // --- Date & Time Functions ---

    pub def currentTimestamp(): Expr                 = Expr.raw("CURRENT_TIMESTAMP", Nil)
    pub def currentDate(): Expr                      = Expr.raw("CURRENT_DATE", Nil)
    pub def currentTime(): Expr                      = Expr.raw("CURRENT_TIME", Nil)
    pub def now(): Expr                              = call0("NOW")

    ///
    /// PostgreSQL `DATE_TRUNC(unit, expr)` (e.g. `Func.dateTrunc("day", Expr.col("created_at"))`).
    ///
    pub def dateTrunc(unit: String, e: Expr): Expr =
        call2("DATE_TRUNC", Expr.lit(unit), e)

    ///
    /// SQL-standard `EXTRACT(<part> FROM <expr>)` (e.g. `Func.extract("YEAR", Expr.col("created_at"))`).
    ///
    pub def extract(part: String, e: Expr): Expr = {
        let (s, ps) = Expr.toSql(e);
        Expr.raw("EXTRACT(${part} FROM ${s})", ps)
    }

    ///
    /// SQLite `strftime(fmt, expr)` date formatting helper.
    ///
    pub def strftime(fmt: String, e: Expr): Expr =
        call2("strftime", Expr.lit(fmt), e)

}
