pub mod Weft.Sql.Case {
    use Weft.Sql.Case
    use Weft.Sql.Expr
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// Immutable builder for SQL `CASE WHEN ... THEN ... ELSE ... END` expressions
    /// (both searched `CASE WHEN cond THEN val` and simple `CASE subject WHEN x THEN val`).
    ///
    /// Compiles directly into a composable `Weft.Sql.Expr` preserving exact bind parameter order!
    ///
    pub enum Case {
        case Case({
            subject  = Option[Expr],
            branches = List[(Expr, Expr)],
            elseExpr = Option[Expr]
        })
    }

    ///
    /// Starts a searched `CASE WHEN <cond> THEN <val> ... END` expression.
    ///
    pub def searched(): Case =
        Case.Case({
            subject  = None,
            branches = Nil,
            elseExpr = None
        })

    ///
    /// Starts a simple `CASE <subject> WHEN <match> THEN <val> ... END` expression.
    ///
    pub def of_(subject: Expr): Case =
        Case.Case({
            subject  = Some(subject),
            branches = Nil,
            elseExpr = None
        })

    ///
    /// Starts a simple `CASE <colName> WHEN ... END` expression targeting a column.
    ///
    pub def ofCol(colName: String): Case =
        of_(Expr.col(colName))

    ///
    /// Appends a `WHEN <condExpr> THEN <thenExpr>` branch.
    ///
    pub def when(condExpr: Expr, thenExpr: Expr, c: Case): Case = {
        let Case.Case(r) = c;
        Case.Case({ branches = (condExpr, thenExpr) :: r#branches | r })
    }

    ///
    /// Appends a `WHEN <condExpr> THEN ?` branch binding a typed Flix value.
    ///
    pub def whenVal(condExpr: Expr, thenVal: a, c: Case): Case with ToSql[a] =
        when(condExpr, Expr.lit(thenVal), c)

    ///
    /// Appends a `WHEN ? THEN ?` branch for simple `Case.of_` expressions.
    ///
    pub def whenMatchVal(matchVal: a, thenVal: b, c: Case): Case with ToSql[a], ToSql[b] =
        when(Expr.lit(matchVal), Expr.lit(thenVal), c)

    ///
    /// Sets the `ELSE <expr>` fallback branch.
    ///
    pub def else_(expr: Expr, c: Case): Case = {
        let Case.Case(r) = c;
        Case.Case({ elseExpr = Some(expr) | r })
    }

    ///
    /// Sets the `ELSE ?` fallback branch binding a typed Flix value.
    ///
    pub def elseVal(v: a, c: Case): Case with ToSql[a] =
        else_(Expr.lit(v), c)

    ///
    /// Finalizes the `CASE ... END` builder into a composable `Weft.Sql.Expr`.
    ///
    pub def end(c: Case): Expr = {
        let Case.Case(r) = c;
        let (subjSql, subjParams) = match r#subject {
            case None => ("CASE", Nil)
            case Some(se) =>
                let (s, ps) = Expr.toSql(se);
                ("CASE ${s}", ps)
        };
        let orderedBranches = List.reverse(r#branches);
        let branchParts = List.map(match (w, t) -> {
            let (ws, _) = Expr.toSql(w);
            let (ts, _) = Expr.toSql(t);
            "WHEN ${ws} THEN ${ts}"
        }, orderedBranches);
        let branchParams: List[SqlValue] = List.flatMap(match (w, t) -> {
            let (_, wp) = Expr.toSql(w);
            let (_, tp) = Expr.toSql(t);
            List.append(wp, tp)
        }, orderedBranches);
        let (elseSql, elseParams) = match r#elseExpr {
            case None => ("", Nil)
            case Some(ee) =>
                let (s, ps) = Expr.toSql(ee);
                (" ELSE ${s}", ps)
        };
        let whenBody = if (List.isEmpty(branchParts))
            ""
        else
            " " + String.intercalate(" ", branchParts);
        let allParams = List.append(subjParams, List.append(branchParams, elseParams));
        Expr.raw("${subjSql}${whenBody}${elseSql} END", allParams)
    }

    ///
    /// Finalizes `CASE ... END AS <alias>` into a labeled `Weft.Sql.Expr`.
    ///
    pub def endAs(asName: String, c: Case): Expr =
        Expr.as_(asName, end(c))

}
