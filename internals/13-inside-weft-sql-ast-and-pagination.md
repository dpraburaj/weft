[← Previous: Chapter 12](12-connection-pools-sqlite-wal-and-savepoints.md) · [Table of Contents](README.md) · [Next: Chapter 14 →](14-tablecodec-schema-diff-and-migrations.md)

*Part IV · Relational Persistence, Schema Truth & Wire Drivers · Chapter 13*

# Inside `Weft.Sql.*`: Injection-Proof Relational ASTs, CTEs, Windows & Keyset Pagination

> *ORMs hide SQL until the afternoon a reporting query needs a recursive CTE, a filtered aggregate, and a window frame—and then fight you tooth and nail. Raw SQL strings give you full relational power, and blow up at 2 AM the first time an `IN (?)` list is empty or a JSONB `?` collides with JDBC.*

Open [`src/Weft/Sql.flix`](../src/Weft/Sql.flix) (`68` lines) and `src/Weft/Sql/` (`14` modules, `5,765` lines—`5,833` lines total). Designing a relational query layer for a statically typed functional language normally pulls authors toward one of two extremes:
- **Type-level relational algebras** (like Haskell's Opaleye/Beam or Scala's Slick) that lift every SQL table, join nullability, and grouping witness into host-language phantom types—turning a three-table `LEFT JOIN` with `COALESCE` and `ROW_NUMBER() OVER (...)` into a forty-line type-inference puzzle.
- **Thin string builders** where callers track `$1, $2` parameter indices or `?` parameter lists separately from SQL fragments, inviting off-by-one parameter drift, `WHERE col = NULL` logic bugs, and `IN ()` syntax crashes.

Weft's `Weft.Sql.*` engine takes a deliberately pragmatic third path inspired by **SQLAlchemy Core**, Elixir's **`Ecto.Query`**, and Kotlin's **jOOQ**: **SQL expressions, CTEs, window specs, queries, and DML statements are ordinary, immutable, composable Flix AST values that co-locate every `?` SQL fragment with its exact ordered `List[SqlValue]` bind parameters at the leaf, while adapting SQLite and PostgreSQL dialect differences mechanically at compile time.**

In this chapter, we tour the complete query, expression, DML, and pagination machinery across [`Expr.flix`](../src/Weft/Sql/Expr.flix) (`650` lines), [`Col.flix`](../src/Weft/Sql/Col.flix) (`275` lines), [`Dialect.flix`](../src/Weft/Sql/Dialect.flix) (`304` lines), [`Case.flix`](../src/Weft/Sql/Case.flix) (`118` lines), [`Func.flix`](../src/Weft/Sql/Func.flix) (`168` lines), [`Window.flix`](../src/Weft/Sql/Window.flix) (`200` lines), [`Cte.flix`](../src/Weft/Sql/Cte.flix) (`139` lines), [`Insert.flix`](../src/Weft/Sql/Insert.flix) (`342` lines), [`Update.flix`](../src/Weft/Sql/Update.flix) (`288` lines), [`Delete.flix`](../src/Weft/Sql/Delete.flix) (`220` lines), [`Table.flix`](../src/Weft/Sql/Table.flix) (`170` lines), [`Query.flix`](../src/Weft/Sql/Query.flix) (`1,017` lines), and [`Page.flix`](../src/Weft/Page.flix) (`144` lines)—leaving DDL (`Schema.flix` & `TableCodec.flix`) for Chapter 14.

---

## 1. Co-Located Bind Parameters, Null-Safe `Col[t]` & Tautology Guards (`Expr.flix` & `Col.flix`)

Open [`src/Weft/Sql/Expr.flix`](../src/Weft/Sql/Expr.flix) (`lines 21-23`). At the foundation of the entire 14-module SQL engine sits one two-field enum:

```flix
pub enum Expr with Eq {
    case Expr(String, List[SqlValue])
}
```

Every expression in `Weft.Sql.*`—arithmetic (`Expr.add`, `mul`, `concat`), `CAST` (`Expr.castAs(dialect, SqlType.Numeric(12, 2), e)`), `CASE` branches, `Func` calls, `Window.over` frames, scalar subqueries (`Expr.scalarSubquery(q)`), `EXISTS (SELECT ...)` (`Expr.exists(q)`), quantified comparisons (`Expr.anySubquery(col, CompOp.Eq, q)`), and boolean trees (`Expr.and_`, `or_`, `not_`)—pairs its SQL fragment directly with its ordered `List[SqlValue]`.

```mermaid
flowchart LR
    E1["Col.eq(colTenantId, 42)\nExpr(\"tenant_id = ?\", SqlInt(42) :: Nil)"] --> And["Expr.and_(e1, e2)"]
    E2["Expr.icontains(\"title\", \"50%_off\")\nExpr(\"LOWER(title) LIKE LOWER(?) ESCAPE ?\",\nSqlText(\"%50\\%\\_off%\") :: SqlText(\"\\\\\") :: Nil)"] --> And
    And --> Out["Expr(\"(tenant_id = ?) AND (LOWER(title) LIKE LOWER(?) ESCAPE ?)\",\nSqlInt(42) :: SqlText(\"%50\\%\\_off%\") :: SqlText(\"\\\\\") :: Nil)"]
```

Look at `Expr.join` (`Expr.flix:557-564`), the workhorse combinator used across every clause compiler:

```flix
pub def join(sep: String, exprs: List[Expr]): (String, List[SqlValue]) = {
    let (revSqls, revParamChunks) = List.foldLeft((acc, e) -> {
        let (ss, ps) = acc;
        let Expr.Expr(s, p) = e;
        (s :: ss, p :: ps)
    }, (Nil, Nil), exprs);
    (String.intercalate(sep, List.reverse(revSqls)), List.flatten(List.reverse(revParamChunks)))
}
```

Because SQL fragments and parameter lists are accumulated in lockstep in a single linear fold, **parameter-index drift is structurally impossible**, no matter how many parameterized subqueries nest inside `SELECT`, `FROM`, `JOIN ... ON`, `WHERE`, `HAVING`, or `ORDER BY`!

### 1. Typed Column Descriptors & Automatic `IS NULL` Promotion (`Col.flix:22-162`)

Open [`src/Weft/Sql/Col.flix`](../src/Weft/Sql/Col.flix) (`lines 22-162`). While string-based helpers like `Query.whereEq("status", "paid")` are convenient for quick queries, `Col[t]` gives compile-time column-type checking with zero macros or code generation:

```flix
pub enum Col[t] {
    case Col({
        table = Option[String],
        name  = String,
        read  = Row -> t \ DbError,
        write = t -> SqlValue
    })
}
```

Look at everything packed into those four fields:
1. **Bidirectional Codec (`read` + `write`):** `Col.int64("user_id")` pairs `Row.requireInt64("user_id")` with `SqlValue.int64`; `Col.nullableText("deleted_reason")` pairs `Row.optionalString("deleted_reason")` with `SqlValue.optionalText`; and `Col.custom(name, readFn, writeFn)` (`lines 33-43`) lets you define rich domain newtypes (`OrderId`, `MoneyCents`, `Email`) once and use them everywhere in `WHERE`, `INSERT`, `UPDATE`, and `Row` decoding!
2. **Table-Alias Qualification (`Col.of`, `lines 84-87`):** In multi-table joins (`FROM orders o INNER JOIN users u ON ...`), `let oId = Col.of("o", colId)` qualifies `Col.sqlRef(oId)` to `"o.id"` for `SELECT`, `WHERE`, `JOIN`, and `ORDER BY` (`Col.joinEq(oUserId, uId)` even enforces at compile time that both joined columns have the **exact same Flix type `t`** at `lines 236-237`!), while `Col.setInsert` and `Col.setUpdate` (`lines 248-255`) continue to use unqualified `Col.name(col)` as SQL `INSERT`/`UPDATE` target column grammar requires.
3. **Null-Safe `Col.eq` & `Col.neq` (`lines 152-162`):**
   ```flix
   pub def eq(col: Col[t], v: t): Expr =
       match write(col, v) {
           case SqlValue.SqlNull => Expr.isNull(sqlRef(col))
           case sv               => Expr.eq(sqlRef(col), sv)
       }

   pub def neq(col: Col[t], v: t): Expr =
       match write(col, v) {
           case SqlValue.SqlNull => Expr.isNotNull(sqlRef(col))
           case sv               => Expr.neq(sqlRef(col), sv)
       }
   ```
   In SQL's three-valued logic (`TRUE`, `FALSE`, `UNKNOWN`), `WHERE archived_at = NULL` evaluates to `UNKNOWN` and **silently returns zero rows**! When `colArchivedAt: Col[Option[Int64]]` is compared via `Col.eq(colArchivedAt, None)`, `write(col, None)` yields `SqlValue.SqlNull` and `Col.eq` automatically emits `archived_at IS NULL` (with `Nil` bind parameters!), while `Col.eq(colArchivedAt, Some(1735000000i64))` emits `archived_at = ?`! (When you explicitly want SQL-standard null-safe column-to-column equality, `Expr.isNotDistinctFrom(a, b)` at `Expr.flix:253` emits `a IS NOT DISTINCT FROM b`, supported natively by both PostgreSQL and SQLite 3.39+.)

### 2. Five More SQL Footguns Neutralized inside `Expr.flix`

Walk through [`src/Weft/Sql/Expr.flix`](../src/Weft/Sql/Expr.flix) (`lines 260-648`) to see how dynamic filter edge cases behave:

1. **Empty `IN` / `NOT IN` & Multi-Column `tupleIn` (`lines 344-409`):**
   In both SQLite and PostgreSQL, `WHERE id IN ()` throws a hard syntax error.
   - `Expr.isIn(colName, Nil)` (and `Expr.inExpr(target, Nil)`) returns **`Expr("1 = 0", Nil)`** (matches nothing, valid SQL everywhere).
   - `Expr.notIn(colName, Nil)` (and `Expr.notInExpr(target, Nil)`) returns **`Expr("1 = 1", Nil)`** (matches everything).
   - `Expr.tupleIn("tenant_id" :: "sku" :: Nil, rows)` (`lines 381-401`) normalizes each tuple row via `normalizeTupleRow(arity)` (truncating extra elements or padding missing ones with `SqlNull`) so `((?, ?), (?, ?))` arities can never mismatch `(tenant_id, sku)`—and returns `"1 = 0"` when `cols` or `rows` is empty!
2. **Wildcard-Escaped & Dialect-Portable `LIKE` (`escapeLike` & `icontains`, `lines 260-316`):**
   ```flix
   pub def escapeLike(rawText: String): String =
       rawText
           |> String.replace({src = "\\"}, {dst = "\\\\"})
           |> String.replace({src = "%"}, {dst = "\\%"})
           |> String.replace({src = "_"}, {dst = "\\_"})
   ```
   Notice the order of replacements: `\` **must** be escaped to `\\` *first* before `%` → `\%` and `_` → `\_` (otherwise `%` would become `\%` and then `\\%`!). `Expr.startsWith`, `endsWith`, `contains`, and case-insensitive `istartsWith`, `iendsWith`, `icontains` all pair `escapeLike` with `ESCAPE ?` (`"\\"`), and `ilike` emits `LOWER(${colName}) LIKE LOWER(?)` so case-insensitive search behaves identically on SQLite and PostgreSQL.
3. **Optional Filter Combinators (`whenAll` & `whenAny`, `lines 641-648`):**
   Search endpoints frequently combine 5–6 optional query parameters (`categoryOpt`, `minPriceOpt`, `qOpt`). `Expr.whenAll(opts: List[Option[Expr]])` filters out `None`s and joins present predicates with parenthesized `AND` (`"1 = 1"` if all are `None`), while `Expr.whenAny(opts)` joins present predicates with parenthesized `OR` (`"1 = 0"` if all are `None`), complementing `Query.when`, `Query.whenSome`, and `Query.whenNonBlank` (`Query.flix:403-418`).
4. **JSON / JSONB Navigation Without JDBC `?` Collisions (`lines 438-463`):**
   `Expr.flix` provides five JSON helpers:
   - `Expr.jsonExtract(colName, path)` → `json_extract(col, ?)` (SQLite JSON1)
   - `Expr.jsonGet(colName, key)` → `(col -> ?)` (PostgreSQL & SQLite 3.38+)
   - `Expr.jsonGetText(colName, key)` → `(col ->> ?)` (PostgreSQL & SQLite 3.38+)
   - `Expr.jsonContains(colName, jsonLiteral)` → `col @> CAST(? AS jsonb)` (PostgreSQL GIN-indexed containment)
   - **`Expr.jsonHasKey(colName, key)` → `jsonb_exists(col, ?)`** (PostgreSQL key existence—deliberately emitting the built-in `jsonb_exists` function rather than the symbolic `?` operator, which `org.postgresql.Driver` misinterprets as a JDBC bind parameter!).
5. **Verbatim Recursive Tautology Detection (`isTautology`, `Expr.flix:590-626`):**
   Suppose an engineer writes:
   ```flix
   Delete.table("sessions")
       |> Delete.filter(Expr.whenAll(optUserIdFilter :: optTenantFilter :: Nil))
       |> Delete.executeSafe
   ```
   On a bug path where both `optUserIdFilter` and `optTenantFilter` are `None`, `Expr.whenAll(Nil)` produces `Expr("1 = 1", Nil)`! A naive `not List.isEmpty(r#wheres)` guard sees a 1-element `wheres` list and **wipes the entire `sessions` table!**

   Read `Expr.isTautology` verbatim (`Expr.flix:590-626`), used by both `Update.executeSafe` (`Update.flix:254-260`) and `Delete.executeSafe` (`Delete.flix:196-202`):

   ```flix
   pub def isTautology(e: Expr): Bool = {
       let Expr.Expr(sql, params) = e;
       if (not List.isEmpty(params)) false
       else {
           def stripOuterParens(s: String): String = {
               let t = String.trim(s);
               let n = String.length(t);
               if (n >= 2 and String.charAt(0, t) == '(' and String.charAt(n - 1, t) == ')') {
                   // Only strip matching outer parens (depth stays > 0 until the last char)
                   def balanced(i: Int32, depth: Int32): Bool =
                       if (i >= n - 1) depth == 1
                       else {
                           let c = String.charAt(i, t);
                           let nextD = if (c == '(') depth + 1 else if (c == ')') depth - 1 else depth;
                           if (nextD <= 0) false else balanced(i + 1, nextD)
                       };
                   if (balanced(1, 1)) stripOuterParens(String.slice({start = 1}, {end = n - 1}, t))
                   else t
               } else t
           };
           def collapseSpaces(s: String): String =
               String.words(s) |> String.intercalate(" ");
           def checkTaut(raw: String): Bool = {
               let inner = stripOuterParens(raw) |> collapseSpaces |> String.toUpperCase;
               let noSpaces = String.replace({src = " "}, {dst = ""}, inner);
               if (String.isEmpty(noSpaces) or noSpaces == "1=1" or noSpaces == "TRUE")
                   true
               else if (String.contains({substr = " AND "}, inner)) {
                   let parts = String.splitOn({substr = " AND "}, inner);
                   not List.isEmpty(parts) and List.forAll(checkTaut, parts)
               } else {
                   false
               }
           };
           checkTaut(sql)
       }
   }
   ```

   Look at `balanced(1, 1)` inside `stripOuterParens`: why not just check `startsWith("(")` and `endsWith(")")`? Because in `"(a = b) AND (1 = 1)"`, the string starts with `'('` and ends with `')'`, **but those parentheses do NOT match each other** (`nextD` drops to `0` at index 6!). `balanced(1, 1)` strips outer parentheses *only* when `depth` stays `> 0` across the entire interior, then splits top-level `AND` conjuncts recursively so `((1 = 1) AND (TRUE))` is rejected as a tautology while `((deleted_at IS NOT NULL) AND (1 = 1))` passes cleanly!

---

## 2. Inside `Dialect.flix`: The `$tag$`- & JSONB-Aware Placeholder State Machine

Open [`src/Weft/Sql/Dialect.flix`](../src/Weft/Sql/Dialect.flix) (`lines 1-304`). `Dialect` (`Standard | Sqlite | Postgres`) serves three distinct responsibilities:
1. **Safe Identifier Quoting (`quoteIdent`, `lines 49-56`):** Strips `\u0000` NUL bytes, escapes embedded `"` as `""`, and quotes qualified segments individually (`"u.email"` → `"\"u\".\"email\""`).
2. **Portable `SqlType` Rendering (`renderType`, `lines 61-105`):** Maps 15 portable `SqlType` variants cleanly per dialect (`SqlType.BigInt` → `"INTEGER"` on SQLite vs. `"BIGINT"` on Postgres; `SqlType.Blob` → `"BLOB"` vs. `"BYTEA"`; `SqlType.Jsonb` → `"TEXT"` vs. `"JSONB"`; `SqlType.Uuid` → `"TEXT"` vs. `"UUID"`).
3. **Lexical Placeholder Rewriting (`rewriteNumberedPlaceholders` & `toDebugSql`, `lines 125-302`):**
   Notice a crucial distinction in how queries execute vs. render:
   - When executing against JDBC (`Query.fetchAll`, `Insert.execute`, `Update.execute`, `Delete.execute`), **both SQLite's JDBC driver and PostgreSQL's `org.postgresql.Driver` require `?` positional placeholders in `conn.prepareStatement(sql)`!** That is why `Query.toJdbcSql` keeps `?` placeholders on all dialects.
   - When generating native PostgreSQL `$1, $2, ...` SQL (`Query.toSqlWith(Dialect.Postgres, q)`, say for `psql` scripts, `pg_stat_statements` comparisons, or external non-JDBC drivers) or human-readable debug SQL (`Query.toDebugSql(q)`), Weft runs `replacePlaceholders` (`Dialect.flix:176-302`).

Read the core state machine of `replacePlaceholders` verbatim (`Dialect.flix:202-299`):

```flix
def loop(
    i: Int32,
    mode: Int32,
    escapeSingle: Bool,
    blockDepth: Int32,
    dollarTag: Option[String]
): Unit \ ef + Write[rc] =
    if (i >= len) ()
    else match dollarTag {
        case Some(tag) =>
            if (startsWithAt(i, tag)) {
                StringBuilder.appendString(tag, sb);
                loop(i + String.length(tag), 0, false, 0, None)
            } else {
                StringBuilder.append(String.charAt(i, sql), sb);
                loop(i + 1, 0, false, 0, Some(tag))
            }
        case None =>
            let ch = String.charAt(i, sql);
            let nextCh = if (i + 1 < len) Some(String.charAt(i + 1, sql)) else None;
            match mode {
                case 1 => // inside '...' or E'...'
                    if (escapeSingle and ch == '\\' and i + 1 < len) {
                        StringBuilder.append(ch, sb);
                        StringBuilder.append(String.charAt(i + 1, sql), sb);
                        loop(i + 2, 1, true, 0, None)
                    } else if (ch == '\'' and nextCh == Some('\'')) {
                        StringBuilder.appendString("''", sb);
                        loop(i + 2, 1, escapeSingle, 0, None)
                    } else if (ch == '\'') {
                        StringBuilder.append(ch, sb);
                        loop(i + 1, 0, false, 0, None)
                    } else {
                        StringBuilder.append(ch, sb);
                        loop(i + 1, 1, escapeSingle, 0, None)
                    }
                case 2 => // inside "..."
                    StringBuilder.append(ch, sb);
                    if (ch == '"' and nextCh == Some('"')) { StringBuilder.append('"', sb); loop(i + 2, 2, false, 0, None) }
                    else if (ch == '"') loop(i + 1, 0, false, 0, None)
                    else loop(i + 1, 2, false, 0, None)
                case 3 => // inside -- line comment
                    StringBuilder.append(ch, sb);
                    if (ch == '\n') loop(i + 1, 0, false, 0, None) else loop(i + 1, 3, false, 0, None)
                case 4 => // inside /* nested block comment */
                    if (ch == '/' and nextCh == Some('*')) {
                        StringBuilder.appendString("/*", sb);
                        loop(i + 2, 4, false, blockDepth + 1, None)
                    } else if (ch == '*' and nextCh == Some('/')) {
                        StringBuilder.appendString("*/", sb);
                        if (blockDepth <= 1) loop(i + 2, 0, false, 0, None)
                        else loop(i + 2, 4, false, blockDepth - 1, None)
                    } else {
                        StringBuilder.append(ch, sb);
                        loop(i + 1, 4, false, blockDepth, None)
                    }
                case _ =>
                    if ((ch == 'E' or ch == 'e') and nextCh == Some('\'') and
                        (i == 0 or not isIdentChar(String.charAt(i - 1, sql)))) {
                        StringBuilder.append(ch, sb);
                        StringBuilder.append('\'', sb);
                        loop(i + 2, 1, true, 0, None)
                    } else if (ch == '\'') { ... }
                    ...
                    } else if (ch == '?') {
                        // Leave PostgreSQL JSONB ?| and ?& operators intact
                        if (nextCh == Some('|') or nextCh == Some('&')) {
                            StringBuilder.append(ch, sb);
                            loop(i + 1, 0, false, 0, None)
                        } else {
                            StringBuilder.appendString(onPlaceholder(), sb);
                            loop(i + 1, 0, false, 0, None)
                        }
                    } else { ... }
```

Look at all six lexical hazards handled cleanly in one single pass:
1. Standard single-quoted strings `'what?'` with doubled `''` escapes (`mode = 1, escapeSingle = false`),
2. PostgreSQL backslash-escaped string literals `E'it\'s a question?'` (`mode = 1, escapeSingle = true`, checking `not isIdentChar(sql[i - 1])` so `WHERE CODE'...'` isn't mistaken for `E'...'`!),
3. Double-quoted SQL identifiers `"is_active?"` with `""` escapes (`mode = 2`),
4. Single-line `-- what about ?\n` comments (`mode = 3`),
5. **Nested** PostgreSQL C-style block comments `/* outer /* inner ? */ still comment ? */` (`mode = 4` tracking `blockDepth`),
6. PostgreSQL dollar-quoted literals `$$body with ?$$` and `$fn$body with ?$fn$` (`dollarTag = Some(tag)`), **and** PostgreSQL multi-character JSONB any/all key operators **`?|` and `?&`** (`lines 287-289`), which are preserved untouched while standalone `?` slots become `$1, $2, ...`!

---

## 3. Composable Analytical SQL: `Case`, `Func`, `Window`, `Cte` & Full `ON CONFLICT` DML

Many query builders handle basic `SELECT ... WHERE` fine, then collapse into raw string concatenation the moment you write an analytical dashboard or an atomic inventory upsert. Notice how cleanly Weft's expression and DML modules compose:

### 1. `Case.flix`, `Func.flix`, `Window.flix` & `Cte.flix`

- **Searched & Simple `CASE` ([`src/Weft/Sql/Case.flix`](../src/Weft/Sql/Case.flix), `118` lines):**
  Supports both searched `Case.searched() |> Case.whenVal(Expr.gt("total_cents", 10000), "vip") |> Case.elseVal("standard") |> Case.endAs("tier")` and simple `Case.ofCol("status") |> Case.whenMatchVal(1, "open") |> Case.end`. Look at `Case.end` (`lines 83-110`): it appends `subjParams ++ branchParams ++ elseParams` in exact left-to-right SQL evaluation order and produces a standard `Expr` usable in `SELECT`, `ORDER BY`, `GROUP BY`, or `UPDATE ... SET`!
- **Filtered & Dialect Aggregates ([`src/Weft/Sql/Func.flix`](../src/Weft/Sql/Func.flix), `168` lines):**
  Alongside standard `countAll`, `countDistinct`, `sum`, `avg`, `coalesce`, `nullif`, `greatest`, `least`, `dateTrunc`, `extract`, and `strftime`, inspect **`Func.filterWhere(condExpr, aggExpr)`** (`lines 91-95`):
  ```flix
  pub def filterWhere(condExpr: Expr, aggExpr: Expr): Expr = {
      let (as_, ap) = Expr.toSql(aggExpr);
      let (cs, cp) = Expr.toSql(condExpr);
      Expr.raw("${as_} FILTER (WHERE ${cs})", List.append(ap, cp))
  }
  ```
  Both PostgreSQL and SQLite 3.30+ execute `COUNT(*) FILTER (WHERE status = ?)` natively—letting a single table scan compute 5 conditional KPI counts without slow `CASE WHEN` branches!
- **Window Specifications & Frame Bounds ([`src/Weft/Sql/Window.flix`](../src/Weft/Sql/Window.flix), `200` lines):**
  `Window.WindowSpec` models `baseWindow` (`Window.extending("w")`), `partitions` (`PARTITION BY`), `orderBys` (`ORDER BY ... ASC/DESC [NULLS FIRST/LAST]`), and typed frame triples `(FrameUnit, FrameBound, FrameBound)` where `FrameUnit` is `Rows | Range | Groups` and `FrameBound` (`lines 15-21`) is `UnboundedPreceding | Preceding(Int32) | CurrentRow | Following(Int32) | UnboundedFollowing`. Calling `Window.lagWithDefault(Expr.col("revenue"), 1, Expr.lit(0)) |> Window.over(ws)` concatenates `fnParams` (`1`, `0`) ahead of `specParams` (`PARTITION BY` / `ORDER BY` expression params), or references a query-level named `Query.window("w", ws)` via `Window.overNamed("w", fnExpr)`.
- **`WITH` & `WITH RECURSIVE` CTEs ([`src/Weft/Sql/Cte.flix`](../src/Weft/Sql/Cte.flix), `139` lines):**
  `Cte.make(name, q)`, `Cte.recursive(name, cols, baseQuery, recursiveQuery)` (`UNION ALL`), and `Cte.recursiveUnion(...)` (`UNION`) support optional PostgreSQL / SQLite 3.35+ planner hints **`Cte.materialized`** (`AS MATERIALIZED (...)`) and **`Cte.notMaterialized`** (`AS NOT MATERIALIZED (...)`). Look at `Cte.renderWithClause` (`lines 113-137`): if *any* CTE in a multi-CTE list has `recursive == true`, it automatically emits `"WITH RECURSIVE "` once at the head of the `WITH` block, and attaches seamlessly not only to `Query`, **but also to `Insert.withCteDef`, `Update.withCteDef`, and `Delete.withCteDef`!**

### 2. Multi-Row Batch `Insert`, Full Partial-Index Upserts & Multi-Table `Update`/`Delete`

Open [`src/Weft/Sql/Insert.flix`](../src/Weft/Sql/Insert.flix) (`lines 17-342`), [`src/Weft/Sql/Update.flix`](../src/Weft/Sql/Update.flix) (`lines 20-288`), and [`src/Weft/Sql/Delete.flix`](../src/Weft/Sql/Delete.flix) (`lines 19-220`):
- **Three `Insert` Modes + Empty-Batch Guard:**
  1. Single-row expression map: `Insert.table("orders") |> Insert.set("sku", "A1") |> Insert.setExpr("expires_at", ...)` (emitting `INSERT INTO orders DEFAULT VALUES` if `singleCols` is empty).
  2. Multi-row batch: `Insert.batch("order_items", "order_id" :: "sku" :: "qty" :: Nil) |> Insert.addRow(...) |> Insert.addRow(...)`. Notice lines `303-304` in `Insert.execute` (and lines `318` / `328` in `fetchAllWith` / `fetchOneWith`): **if `batchCols` is non-empty and `batchRows` is `Nil`, `Insert.execute` short-circuits and returns `0` (or `Nil` rows) without issuing a database roundtrip or accidental `DEFAULT VALUES` row!**
  3. `INSERT INTO ... SELECT`: `Insert.fromSelect("archive_orders", cols, selectQuery)`.
- **Full Four-Slot `ON CONFLICT` Upsert AST (`Insert.flix:31-34, 178-190, 265-285`):**
  Look at `ConflictAction.DoUpdate`:
  ```flix
  case DoUpdate(List[String], Option[Expr], List[(String, Expr)], Option[Expr])
  //            conflictCols  targetWhere   assignments           updateWhere
  ```
  Why **two** separate `Option[Expr]` `WHERE` clauses (`targetWhere` *and* `updateWhere`)?
  - `targetWhere` compiles to `ON CONFLICT (tenant_id, email) WHERE deleted_at IS NULL`—required by both PostgreSQL and SQLite to match a **partial unique index**!
  - `assignments` accepts arbitrary `Expr`s using `Expr.excluded("qty")` (e.g., `("qty", Expr.add(Expr.col("inventory.qty"), Expr.excluded("qty")))`).
  - `updateWhere` compiles to `DO UPDATE SET ... WHERE inventory.updated_at < excluded.updated_at`—preventing out-of-order event replays from overwriting newer state!
  - And look at `Insert.fetchAllWith` / `Update.fetchAllWith` / `Delete.fetchAllWith`: whenever `RETURNING` is used, all three call **`Db.writeQueryMap`** (never `Db.queryMap`), guaranteeing that `INSERT/UPDATE/DELETE ... RETURNING` routes to `writerConn` on WAL-pooled SQLite even outside an explicit transaction!
- **Joined `UPDATE ... FROM ...`, `DELETE ... USING ...` & `Table[a]` Descriptors (`Update.flix:98-225`, `Delete.flix:58-172`, `Table.flix:24-168`):**
  - Relational bulk mutations regularly join another table or derived subquery: `Update.tableAs("inventory", "inv") |> Update.setExpr("price_cents", Expr.col("p.new_cents")) |> Update.fromSubquery(stagedPricesQuery, "p") |> Update.filter(Expr.colEq("inv.sku", "p.sku"))` (supported natively by both PostgreSQL and SQLite 3.33+), and `Delete.tableAs("sessions", "s") |> Delete.usingTable("banned_users b") |> Delete.filter(Expr.colEq("s.user_id", "b.id"))` on PostgreSQL. Notice `Update.toSql` (`lines 194-225`) and `Delete.toSql` (`lines 151-172`) flatten bind parameters in exact clause emission order (`withParams :: setParams :: fromParams :: whereParams :: returningParams` for `UPDATE`, and `withParams :: usingParams :: whereParams :: returningParams` for `DELETE`), while `Update.execute` (`lines 239-247`) safely returns `0` if `assignments` is empty rather than emitting invalid `UPDATE tbl SET WHERE ...` SQL!
  - Finally, [`src/Weft/Sql/Table.flix`](../src/Weft/Sql/Table.flix) (`170` lines) packages `(name: String, columns: List[String], decode: Row -> a \ DbError)` into a stateless `Table[a]` value: `Table.readAs("o", ordersTable)` (`lines 64-79`) automatically qualifies bare column names in `columns` as `"o.id"`, `"o.total_cents"` (leaving already-qualified or aliased projections intact), giving repository modules concise `Table.findBy(ordersTable, colId, id)`, `Table.paginate`, and `Table.keysetPaginate` helpers with **zero hidden ORM state, zero identity-map memory leaks, and zero implicit lazy-loading queries.**

---

## 4. Inside `Query.flix` & `Page.flix`: `UNION` Subquery Wrapping, `toCountSql` & *O*(1) Keyset Pagination

Open [`src/Weft/Sql/Query.flix`](../src/Weft/Sql/Query.flix) (`lines 1-1017`). Beyond `SELECT` projections, `DISTINCT ON`, parameterized `JOIN ... ON <Expr>`, `LEFT JOIN LATERAL (<subq>)` (`lines 306-309`), `GROUP BY ROLLUP` / `CUBE`, and row locks (`FOR UPDATE`, `FOR UPDATE NOWAIT`, `FOR UPDATE SKIP LOCKED`, `FOR SHARE`, `FOR NO KEY UPDATE`, `FOR KEY SHARE` at `lines 553-581`), three compiler passes inside `Query.flix` solve notorious relational edge cases.

### 1. Verbatim `addCompound`: Automatic Subquery Wrapping for Set Operations (`Query.flix:460-483`)

In standard SQL and SQLite, individual branches of `UNION`, `UNION ALL`, `INTERSECT`, or `EXCEPT` **cannot** carry their own `ORDER BY`, `LIMIT`, `OFFSET`, `WITH` CTEs, or `FOR UPDATE` clauses unless wrapped in a derived-table subquery (`SELECT * FROM (...) AS alias`). Read `hasBranchModifiers` and `addCompound` verbatim (`Query.flix:460-483`):

```flix
def hasBranchModifiers(r: QueryRec): Bool =
    not List.isEmpty(r#ctes) or
    not List.isEmpty(r#orderBys) or
    Option.nonEmpty(r#limitOpt) or
    Option.nonEmpty(r#offsetOpt) or
    Option.nonEmpty(r#lockClause)

def addCompound(op: SetOp, other: Query, q: Query): Query = {
    let Query.Query(rOther) = other;
    let (rawOtherSql, otherParams) = toSql(other);
    let otherSql = if (hasBranchModifiers(rOther))
        "SELECT * FROM (${rawOtherSql}) AS _weft_u"
    else
        rawOtherSql;
    let Query.Query(r) = q;
    if (hasBranchModifiers(r)) {
        let (rawLeftSql, leftParams) = toSql(q);
        let wrappedLeft = emptyWithSource(FromSource.Subquery(rawLeftSql, leftParams, "_weft_ul"));
        let Query.Query(rw) = wrappedLeft;
        Query.Query({ compounds = (op, otherSql, otherParams) :: rw#compounds | rw })
    } else {
        Query.Query({ compounds = (op, otherSql, otherParams) :: r#compounds | r })
    }
}
```

Whenever you combine `topPinned |> Query.limit(3) |> Query.unionAll(recentPosts |> Query.limit(10))`, `addCompound` wraps the left branch in `SELECT * FROM (...) AS _weft_ul` and the right branch in `SELECT * FROM (...) AS _weft_u` automatically, while simple modifier-free `SELECT id FROM a UNION SELECT id FROM b` compiles flat with zero extra subquery overhead!

### 2. Verbatim `toCountSql` & `hasAggregateColumns` AST Inspector (`Query.flix:683-731`)

Read `stripOuterModifiers`, `hasAggregateExpr`, `hasAggregateColumns`, and `toCountSql` verbatim (`Query.flix:683-731`):

```flix
def stripOuterModifiers(r: QueryRec): Query =
    Query.Query({
        ctes       = Nil,
        orderBys   = Nil,
        limitOpt   = None,
        offsetOpt  = None,
        lockClause = None
        | r
    })

def hasAggregateExpr(e: Expr): Bool = {
    let (rawSql, _) = Expr.toSql(e);
    let upper = String.toUpperCase(rawSql);
    let aggs =
        "COUNT(" :: "SUM(" :: "AVG(" :: "MIN(" :: "MAX(" ::
        "GROUP_CONCAT(" :: "STRING_AGG(" :: "ARRAY_AGG(" ::
        "JSON_AGG(" :: "JSONB_AGG(" :: "BOOL_AND(" :: "BOOL_OR(" ::
        "EVERY(" :: "TOTAL(" :: Nil;
    List.exists(fn -> String.contains({substr = fn}, upper), aggs)
}

def hasAggregateColumns(cols: List[Expr]): Bool =
    List.exists(hasAggregateExpr, cols)

pub def toCountSql(q: Query): (String, List[SqlValue]) = {
    let Query.Query(r) = q;
    let (withSql, withParams) = Cte.renderWithClause(List.reverse(r#ctes));
    let needsWrap =
        r#isDistinct or
        not List.isEmpty(r#distinctOn) or
        not List.isEmpty(r#groupBys) or
        not List.isEmpty(r#havings) or
        not List.isEmpty(r#windows) or
        not List.isEmpty(r#compounds) or
        hasAggregateColumns(r#columns);
    if (needsWrap) {
        let (innerSql, innerParams) = toSql(stripOuterModifiers(r));
        ("${withSql}SELECT COUNT(*) AS _weft_cnt FROM (${innerSql}) AS _weft_sub", List.append(withParams, innerParams))
    } else {
        let (bodySql, bodyParams) = buildFromJoinWhereGroupHavingWindow(r);
        ("${withSql}SELECT COUNT(*) AS _weft_cnt${bodySql}", List.append(withParams, bodyParams))
    }
}
```

Trace three subtle bugs `toCountSql` prevents:
1. **Ungrouped Aggregate Projections (`hasAggregateColumns`):** Suppose `q` is `SELECT MAX(price) FROM products` (zero `GROUP BY` clauses, returning **1** summary row even when `products` has 50,000 rows!). Without `hasAggregateColumns(r#columns)`, rewriting `SELECT ...` to `SELECT COUNT(*) FROM products` would return `50,000` instead of `1`!
2. **CTE Lifting (`stripOuterModifiers` sets `ctes = Nil` inside `_weft_sub`):** When `q` carries `WITH active_orgs AS (...)` *and* `GROUP BY`, `withSql` is emitted **at the top level** (`WITH active_orgs AS (...) SELECT COUNT(*) AS _weft_cnt FROM (SELECT ... GROUP BY ...) AS _weft_sub`) rather than nesting `WITH` inside `FROM (...)` where older SQLite builds and cross-branch references fail—and `withParams` stays ordered ahead of `innerParams`!
3. **Stripping Projections & `ORDER BY` Parameters on Flat Queries:** On the fast `not needsWrap` path, `toCountSql` calls `buildFromJoinWhereGroupHavingWindow(r)` directly—discarding any bind parameters that existed *only* inside `SELECT` column expressions (e.g., `CASE WHEN tier = ? ...` in `r#columns`) or `ORDER BY` expressions, so parameter count always matches the stripped SQL text! (Right below `toCountSql`, `toExistsSqlFor` at `lines 741-780` applies the exact same care for `Query.exists`, even preserving `OFFSET > 0` and `LIMIT 0` inside `_weft_exists` so `Query.table("users") |> Query.limit(0) |> Query.exists` accurately returns `false`!)

### 3. Verbatim `keysetPaginateTieBreakWith`, `Page.flix` & Tamper-Safe Base64URL Cursors (`Query.flix:942-1015` & `Page.flix:1-144`)

For admin tables under ~10,000 rows that want page numbers (`1, 2, 3 ... 18`), `Query.paginateWith` (`Query.flix:915-929`) pairs `Query.count(q)` with `Page.offset(pg, pp)` (`Page.flix:92-96`, which promotes `(pg - 1)` and `pp` to **`Int64` before multiplying** and clamps to `2_147_483_647` so `?page=999999999&perPage=100` never overflows `Int32` into a negative SQL `OFFSET`!).

For infinite feeds, public catalogs, and multi-million-row event logs, `OFFSET` pagination degrades at *O*(offset) and shifts/duplicates items whenever new rows are inserted at the top of the feed. Read `keysetPaginateTieBreakWith` verbatim (`Query.flix:976-1015`):

```flix
pub def keysetPaginateTieBreakWith(
    orderCol: String,
    tieCol: String,
    dir: SortDir,
    perPage: Int32,
    afterCursor: Option[(c1, c2)],
    cursorOf: a -> String \ ef1,
    decode: Row -> a \ ef2,
    q: Query
): KeysetPage[a] \ {Db, DbError} + ef1 + ef2 with ToSql[c1], ToSql[c2] = {
    let pp = Int32.max(1, Int32.min(perPage, 2147483646));
    let filtered = match afterCursor {
        case None => q
        case Some((v1, v2)) =>
            let pred = match dir {
                case SortDir.Asc =>
                    Expr.or_(
                        Expr.gt(orderCol, v1),
                        Expr.and_(Expr.eq(orderCol, v1), Expr.gt(tieCol, v2))
                    )
                case SortDir.Desc =>
                    Expr.or_(
                        Expr.lt(orderCol, v1),
                        Expr.and_(Expr.eq(orderCol, v1), Expr.lt(tieCol, v2))
                    )
            };
            filter(pred, q)
    };
    let Query.Query(rf) = filtered;
    let cleanQ = Query.Query({ orderBys = Nil, offsetOpt = None | rf });
    let fetched = cleanQ
        |> orderBy(orderCol, dir)
        |> orderBy(tieCol, dir)
        |> limit(pp + 1)
        |> fetchAllWith(decode);
    let hasMore = List.length(fetched) > pp;
    let pageItems = if (hasMore) List.take(pp, fetched) else fetched;
    let nextCur = if (hasMore) Option.map(cursorOf, List.last(pageItems)) else None;
    Page.keyset(pageItems, pp, hasMore, nextCur)
}
```

Study four details in `keysetPaginateTieBreakWith` and [`src/Weft/Page.flix`](../src/Weft/Page.flix):
1. **`pp + 1` Lookahead Without `COUNT(*)` (`Int32` Overflow Guard at `line 986`):** Clamping `perPage` to `[1, 2_147_483_646]` ensures `pp + 1` never overflows `Int32.maxValue()`. Fetching one extra lookahead row determines `hasMore` in the **same single B-tree index scan**, and `nextCur` is computed via `cursorOf` on `List.last(pageItems)` *only* when `hasMore == true` (`None` on the final page!).
2. **Stale Modifier Clearing (`line 1005`):** `Query.Query({ orderBys = Nil, offsetOpt = None | rf })` clears any accidental pre-existing `ORDER BY` or `OFFSET` on `q` before attaching `ORDER BY ${orderCol} ${dir}, ${tieCol} ${dir} LIMIT ?`—guaranteeing the SQL sort order always matches the keyset predicate!
3. **Exact Lexicographic Tie-Breaking:** With a composite index `CREATE INDEX idx_events_ts_id ON events (created_at_ms DESC, id DESC)`, `((created_at_ms < ?) OR ((created_at_ms = ?) AND (id < ?)))` never skips or repeats two events recorded in the exact same millisecond, executing in *O*(log *N*) whether on page 1 or page 500,000.
4. **Tamper-Safe Opaque Base64URL JSON Cursors Over the Wire:** Notice why `cursorOf: a -> String \ ef1` and `afterCursor: Option[(c1, c2)]` are decoupled! In HTTP endpoints returning `Page.keysetToJson(encodeItem, page)` (`Page.flix:65-74`: `{"items":[...],"perPage":20,"hasMore":true,"nextCursor":"..."}`), you encode `(createdAtMs, id)` into a compact JSON tuple `[1735689600123, 9042]`, wrap it with `Crypto.base64UrlEncode` (or HMAC-authenticate it via **`Crypto.signValueForPurpose(secret, "cursor:events", b64)`** from Chapter 10!), and decode incoming `?cursor=...` with `Crypto.base64UrlDecode` + `Json.parse` + `FromJson` into `Option[(Int64, Int64)]`. Any truncated, corrupted, or attacker-forged cursor string fails decoding cleanly into `None` (or `HttpError.badRequest("Invalid cursor")`) **before ever reaching SQL**, and even accepted values bind strictly through `ToSql` `?` parameters!

---

## 5. Mainstream Comparison: Relational Query Layers

| Dimension | Hibernate / JPA (Java) | jOOQ (Java/Kotlin) | `sqlx` (Rust) | Prisma / Drizzle (TypeScript) | `Ecto.Query` (Elixir) | **Weft (`Weft.Sql.*`)** |
|---|---|---|---|---|---|---|
| **Codegen / Live-DB Compile Dependency** | None, *heavy runtime reflection proxies* | Requires pre-compile DB schema codegen | `query!` proc-macro requires live DB running during `cargo check`! | Prisma requires external `prisma generate` binary | Zero codegen (Elixir macros) | **Zero codegen, zero macros, zero live DB needed during `flix check`!** |
| **Analytical SQL (Recursive CTEs, Windows, `FILTER`, `LATERAL`)** | Drops down to untyped native SQL strings | First-class DSL | Raw SQL strings (loses dynamic composition) | Prisma drops to `$queryRaw`; Drizzle partial | Good macro + `fragment(...)` support | **First-class composable AST (`Cte`, `Window`, `Func.filterWhere`, `Case`, `lateralLeftJoinSubquery`)** |
| **Unfiltered `UPDATE` / `DELETE` Guard** | Executes full-table wipe silently | Optional runtime `ExecuteListener` plugin | Executes full-table wipe silently | Prisma requires `where: {}`; Drizzle executes | Executes all matching query rows | **`Update.executeSafe` & `Delete.executeSafe` recursively detect `((1 = 1) AND TRUE)` via `Expr.isTautology`!** |
| **Cross-Dialect SQLite + Postgres** | HQL breaks on `ON CONFLICT` & JSONB | Full commercial/OSS dialect translation | Separate `Sqlite` vs `Postgres` types & `$1` vs `?` strings! | Separate provider configs | Separate adapter quirks | **Same AST runs on SQLite WAL & Postgres (`LIMIT -1`, `ilike`, `jsonb_exists`, `$1` vs `?` lexer)** |
| ***N* + 1 Hidden Lazy-Loading Traps** | Chronic (`LazyInitializationException` & hidden `SELECT`s) | Impossible (explicit SQL) | Impossible (explicit SQL) | Impossible (explicit `include`/`with`) | Impossible (explicit `Repo.preload`) | **Impossible (`Row` decoding is pure; SQL requires explicit `\ Db` effect!)** |

Next, Chapter 14 shows how `TableCodec[row]`, `Weft.Sql.Schema`, and `Weft.Migration` close the loop between this SQL AST and your live database catalog—making schema drift impossible and linting migrations for zero-downtime rolling deploys.

---

[← Previous: Chapter 12](12-connection-pools-sqlite-wal-and-savepoints.md) · [Table of Contents](README.md) · [Next: Chapter 14 →](14-tablecodec-schema-diff-and-migrations.md)
