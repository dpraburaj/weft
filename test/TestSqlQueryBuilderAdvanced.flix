mod TestSqlQueryBuilderAdvanced {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Weft.Db
    use Weft.Db.Sqlite
    use Weft.DbError
    use Weft.Migration
    use Weft.Page
    use Weft.Row
    use Weft.Sql
    use Weft.Sql.Case
    use Weft.Sql.Col
    use Weft.Sql.Cte
    use Weft.Sql.Delete
    use Weft.Sql.Dialect
    use Weft.Sql.Dialect.SqlType
    use Weft.Sql.Expr
    use Weft.Sql.Expr.CompOp
    use Weft.Sql.Expr.NullsOrder
    use Weft.Sql.Expr.SortDir
    use Weft.Sql.Func
    use Weft.Sql.Insert
    use Weft.Sql.Query
    use Weft.Sql.Schema
    use Weft.Sql.Schema.ForeignKeyAction
    use Weft.Sql.Table
    use Weft.Sql.Update
    use Weft.Sql.Window
    use Weft.Sql.Window.FrameBound
    use Weft.SqlValue
    use Weft.ToSql

    // =========================================================================
    // 1. Pure Compilation Tests: Dialect, Expr, Case, Func, Window, CTE, SetOps
    // =========================================================================

    @Test
    def testDialectPlaceholdersQuotingAndDebugSql(): Unit \ Assert = {
        assertEq(expected = "\"users\"", Dialect.quoteIdent("users"));
        assertEq(expected = "\"u\".\"full\"\"name\"", Dialect.quoteIdent("u.full\"name"));
        assertEq(expected = "\"u\".\"clean\"\"col\"", Dialect.quoteIdent("u.clean\u0000\"col"));

        // Postgres $1..$n placeholder rewriting must ignore ? inside string literals and double-quoted identifiers
        let rawSql = "SELECT \"col?\" FROM items WHERE note = 'what?' AND status = ? AND price >= ? AND tag = 'ok''?' AND id = ?";
        let pgSql = Dialect.formatPlaceholders(Dialect.Postgres, rawSql);
        assertEq(
            expected = "SELECT \"col?\" FROM items WHERE note = 'what?' AND status = $1 AND price >= $2 AND tag = 'ok''?' AND id = $3",
            pgSql
        );
        assertEq(expected = rawSql, Dialect.formatPlaceholders(Dialect.Sqlite, rawSql));

        // Debug SQL literal inlining
        let q = Query.table("users")
            |> Query.whereEq("name", "O'Brien")
            |> Query.whereEq("active", true)
            |> Query.whereEq("score", 42i64)
            |> Query.limit(5);
        assertEq(
            expected = "SELECT * FROM users WHERE (name = 'O''Brien') AND (active = TRUE) AND (score = 42) LIMIT 5",
            Query.toDebugSql(q)
        );

        let (pgQ, pgParams) = Query.toSqlWith(Dialect.Postgres, q);
        assertEq(
            expected = "SELECT * FROM users WHERE (name = $1) AND (active = $2) AND (score = $3) LIMIT $4",
            pgQ
        );
        assertEq(expected = 4, List.length(pgParams))
    }

    @Test
    def testExprArithmeticCaseFuncWindowCompilation(): Unit \ Assert = {
        // Arithmetic, CAST, CASE, Func, Window, and exact parameter order
        let discounted = Expr.mul(Expr.col("price_cents"), Expr.lit(90))
            |> e -> Expr.div(e, Expr.lit(100))
            |> Expr.as_("discounted_cents");

        let tierCase = Case.searched()
            |> Case.whenVal(Expr.gte("price_cents", 2000i64), "premium")
            |> Case.whenVal(Expr.gte("price_cents", 1000i64), "standard")
            |> Case.elseVal("budget")
            |> Case.endAs("tier");

        let runningTotal = Window.over(
            Window.spec()
                |> Window.partitionBy("category" :: Nil)
                |> Window.orderByNulls("price_cents", SortDir.Desc, NullsOrder.NullsLast)
                |> Window.rowsBetween(FrameBound.UnboundedPreceding, FrameBound.CurrentRow),
            Func.sumCol("price_cents")
        ) |> Expr.as_("running_total");

        let namedRank = Window.overNamed("w_cat", Window.denseRank()) |> Expr.as_("cat_rank");

        let q = Query.table("products")
            |> Query.selectCols(Expr.col("id") :: discounted :: tierCase :: runningTotal :: namedRank :: Nil)
            |> Query.whereEq("active", true)
            |> Query.window("w_cat", Window.spec() |> Window.partitionBy("category" :: Nil) |> Window.orderByAsc("id"))
            |> Query.orderByExprNulls(Expr.col("price_cents"), SortDir.Desc, Some(NullsOrder.NullsLast));

        let (sql, params) = Query.toSql(q);
        assertTrue(String.contains({substr = "((price_cents * ?) / ?) AS discounted_cents"}, sql));
        assertTrue(String.contains({substr = "CASE WHEN price_cents >= ? THEN ? WHEN price_cents >= ? THEN ? ELSE ? END AS tier"}, sql));
        assertTrue(String.contains({substr = "SUM(price_cents) OVER (PARTITION BY category ORDER BY price_cents DESC NULLS LAST ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running_total"}, sql));
        assertTrue(String.contains({substr = "DENSE_RANK() OVER w_cat AS cat_rank"}, sql));
        assertTrue(String.contains({substr = "WINDOW w_cat AS (PARTITION BY category ORDER BY id ASC)"}, sql));
        assertTrue(String.contains({substr = "ORDER BY price_cents DESC NULLS LAST"}, sql));
        assertEq(
            expected =
                SqlValue.int(90) ::
                SqlValue.int(100) ::
                SqlValue.int64(2000i64) ::
                SqlValue.text("premium") ::
                SqlValue.int64(1000i64) ::
                SqlValue.text("standard") ::
                SqlValue.text("budget") ::
                SqlValue.bool(true) ::
                Nil,
            params
        );

        // Tuple IN & JSON expressions
        let tup = Expr.tupleIn(
            "tenant_id" :: "sku" :: Nil,
            (ToSql.toSql(1) :: ToSql.toSql("A") :: Nil) ::
            (ToSql.toSql(2) :: ToSql.toSql("B") :: Nil) ::
            Nil
        );
        assertEq(
            expected = ("(tenant_id, sku) IN ((?, ?), (?, ?))", SqlValue.int(1) :: SqlValue.text("A") :: SqlValue.int(2) :: SqlValue.text("B") :: Nil),
            Expr.toSql(tup)
        );
        assertEq(expected = ("1 = 0", Nil), Expr.toSql(Expr.tupleIn("a" :: "b" :: Nil, Nil)));
        assertEq(expected = ("CAST(price AS DOUBLE PRECISION)", Nil), Expr.toSql(Expr.castAs(Dialect.Postgres, SqlType.Float, Expr.col("price"))));
        assertEq(expected = ("jsonb_exists(meta, ?)", SqlValue.text("tags") :: Nil), Expr.toSql(Expr.jsonHasKey("meta", "tags")));

        // Quantified subqueries use typed CompOp enum (prevents SQL injection via raw op string)
        let subq = Query.table("thresholds") |> Query.columns("limit_cents" :: Nil) |> Query.whereEq("tier", "vip");
        assertEq(
            expected = ("price_cents > ANY (SELECT limit_cents FROM thresholds WHERE tier = ?)", SqlValue.text("vip") :: Nil),
            Expr.toSql(Expr.anySubquery("price_cents", CompOp.Gt, subq))
        );
        assertEq(
            expected = ("sku ILIKE ALL (SELECT limit_cents FROM thresholds WHERE tier = ?)", SqlValue.text("vip") :: Nil),
            Expr.toSql(Expr.allSubquery("sku", CompOp.Ilike, subq))
        )
    }

    @Test
    def testAdvancedQueryJoinsCteSetOpsAndDmlCompilation(): Unit \ Assert = {
        // CTE + parameterized LEFT JOIN ON + LATERAL subquery join + DISTINCT ON + ROLLUP + FOR UPDATE NOWAIT
        let activeCte = Query.table("orders")
            |> Query.columns("id" :: "user_id" :: "total" :: Nil)
            |> Query.whereEq("status", "paid");

        let latestReview = Query.table("reviews")
            |> Query.columns("rating" :: Nil)
            |> Query.filter(Expr.colEq("reviews.user_id", "u.id"))
            |> Query.orderByDesc("created_at")
            |> Query.limit(1);

        let q = Query.tableAs("users", "u")
            |> Query.withCteDef(Cte.make("paid_orders", activeCte) |> Cte.materialized)
            |> Query.distinctOn("u.id" :: Nil)
            |> Query.columns("u.id" :: "po.total" :: "lr.rating" :: Nil)
            |> Query.leftJoinOn("paid_orders po", Expr.and_(Expr.colEq("po.user_id", "u.id"), Expr.gt("po.total", 100)))
            |> Query.lateralLeftJoinSubquery(latestReview, "lr", Expr.true_())
            |> Query.groupByRollup("u.id" :: "po.total" :: Nil)
            |> Query.forUpdateNowait;

        let (sql, params) = Query.toSql(q);
        assertTrue(String.startsWith({prefix = "WITH paid_orders AS MATERIALIZED (SELECT id, user_id, total FROM orders WHERE status = ?) SELECT DISTINCT ON (u.id)"}, sql));
        assertTrue(String.contains({substr = "LEFT JOIN paid_orders po ON (po.user_id = u.id) AND (po.total > ?)"}, sql));
        assertTrue(String.contains({substr = "LEFT JOIN LATERAL (SELECT rating FROM reviews WHERE reviews.user_id = u.id ORDER BY created_at DESC LIMIT ?) AS lr ON TRUE"}, sql));
        assertTrue(String.contains({substr = "GROUP BY ROLLUP (u.id, po.total)"}, sql));
        assertTrue(String.endsWith({suffix = "FOR UPDATE NOWAIT"}, sql));
        assertEq(
            expected = SqlValue.text("paid") :: SqlValue.int(100) :: SqlValue.int(1) :: Nil,
            params
        );

        // toCountSql lifts CTE to outer query
        let (cntSql, cntParams) = Query.toCountSql(q);
        assertTrue(String.startsWith({prefix = "WITH paid_orders AS MATERIALIZED (SELECT id, user_id, total FROM orders WHERE status = ?) SELECT COUNT(*) AS _weft_cnt FROM (SELECT DISTINCT ON (u.id)"}, cntSql));
        assertEq(expected = 3, List.length(cntParams));

        // Compound UNION ALL with outer ORDER BY & LIMIT
        let q1 = Query.table("a") |> Query.columns("id" :: Nil) |> Query.whereEq("kind", "x");
        let q2 = Query.table("b") |> Query.columns("id" :: Nil) |> Query.whereEq("kind", "y");
        let combined = q1 |> Query.unionAll(q2) |> Query.orderByAsc("id") |> Query.limit(10);
        let (uSql, uParams) = Query.toSql(combined);
        assertEq(
            expected = "SELECT id FROM a WHERE kind = ? UNION ALL SELECT id FROM b WHERE kind = ? ORDER BY id ASC LIMIT ?",
            uSql
        );
        assertEq(expected = SqlValue.text("x") :: SqlValue.text("y") :: SqlValue.int(10) :: Nil, uParams);

        // INSERT ... SELECT + full ON CONFLICT partial index + expression SET
        let insSel = Insert.fromSelect(
            "archive_orders",
            "id" :: "total" :: Nil,
            Query.table("orders") |> Query.columns("id" :: "total" :: Nil) |> Query.whereEq("status", "archived")
        ) |> Insert.onConflictDoUpdateWhereExprs(
            "id" :: Nil,
            Some(Expr.isNull("deleted_at")),
            ("total", Expr.add(Expr.col("archive_orders.total"), Expr.excluded("total"))) :: Nil,
            Some(Expr.gt("excluded.total", 0))
        );
        let (insSql, insParams) = Insert.toSql(insSel);
        assertEq(
            expected = "INSERT INTO archive_orders (id, total) SELECT id, total FROM orders WHERE status = ? ON CONFLICT (id) WHERE deleted_at IS NULL DO UPDATE SET total = (archive_orders.total + excluded.total) WHERE excluded.total > ?",
            insSql
        );
        assertEq(expected = SqlValue.text("archived") :: SqlValue.int(0) :: Nil, insParams);

        // UPDATE ... FROM ... + DELETE ... USING ...
        let updFrom = Update.tableAs("products", "p")
            |> Update.setExpr("price_cents", Expr.col("adj.new_price"))
            |> Update.fromTable("price_adjustments adj")
            |> Update.filter(Expr.colEq("adj.product_id", "p.id"))
            |> Update.whereEq("adj.batch", "q4");
        let (ufSql, ufParams) = Update.toSql(updFrom);
        assertEq(
            expected = "UPDATE products AS p SET price_cents = adj.new_price FROM price_adjustments adj WHERE (adj.product_id = p.id) AND (adj.batch = ?)",
            ufSql
        );
        assertEq(expected = SqlValue.text("q4") :: Nil, ufParams);

        let delUsing = Delete.tableAs("sessions", "s")
            |> Delete.usingTable("banned_users b")
            |> Delete.filter(Expr.colEq("s.user_id", "b.user_id"))
            |> Delete.whereEq("b.permanent", true);
        let (duSql, duParams) = Delete.toSql(delUsing);
        assertEq(
            expected = "DELETE FROM sessions AS s USING banned_users b WHERE (s.user_id = b.user_id) AND (b.permanent = ?)",
            duSql
        );
        assertEq(expected = SqlValue.bool(true) :: Nil, duParams)
    }

    @Test
    def testSchemaDdlSqliteAndPostgresRendering(): Unit \ Assert = {
        let usersTbl = Schema.createTable("users")
            |> Schema.ifNotExists
            |> Schema.column(Schema.idCol("id"))
            |> Schema.column(Schema.varcharCol("email", 255) |> Schema.notNull |> Schema.unique)
            |> Schema.column(Schema.boolCol("active") |> Schema.notNull |> Schema.defaultVal(true))
            |> Schema.column(Schema.jsonbCol("meta"))
            |> Schema.column(Schema.intCol("age") |> Schema.check(Expr.gte("age", 0)))
            |> Schema.column(Schema.timestampTzCol("created_at") |> Schema.defaultRaw("CURRENT_TIMESTAMP"));

        let ordersTbl = Schema.createTable("orders")
            |> Schema.column(Schema.idCol("id"))
            |> Schema.column(Schema.bigIntCol("user_id") |> Schema.notNull |> Schema.referencesOnDelete("users", "id", ForeignKeyAction.Cascade))
            |> Schema.column(Schema.bigIntCol("total_cents") |> Schema.notNull);

        let activeEmailIdx = Schema.createIndex("idx_users_active_email", "users", "email" :: Nil)
            |> Schema.uniqueIndex
            |> Schema.indexIfNotExists
            |> Schema.indexWhere(Expr.eq("active", true));

        let sqliteUsers = Schema.renderCreateTable(Dialect.Sqlite, usersTbl);
        assertTrue(String.contains({substr = "id INTEGER PRIMARY KEY AUTOINCREMENT"}, sqliteUsers));
        assertTrue(String.contains({substr = "email TEXT NOT NULL UNIQUE"}, sqliteUsers));
        assertTrue(String.contains({substr = "active INTEGER NOT NULL DEFAULT TRUE"}, sqliteUsers));
        assertTrue(String.contains({substr = "meta TEXT"}, sqliteUsers));
        assertTrue(String.contains({substr = "CHECK (age >= 0)"}, sqliteUsers));

        let pgUsers = Schema.renderCreateTable(Dialect.Postgres, usersTbl);
        assertTrue(String.contains({substr = "id BIGSERIAL PRIMARY KEY"}, pgUsers));
        assertTrue(String.contains({substr = "email VARCHAR(255) NOT NULL UNIQUE"}, pgUsers));
        assertTrue(String.contains({substr = "active BOOLEAN NOT NULL DEFAULT TRUE"}, pgUsers));
        assertTrue(String.contains({substr = "meta JSONB"}, pgUsers));
        assertTrue(String.contains({substr = "created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP"}, pgUsers));

        let pgOrders = Schema.renderCreateTable(Dialect.Postgres, ordersTbl);
        assertTrue(String.contains({substr = "user_id BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE"}, pgOrders));

        let idxSql = Schema.renderCreateIndex(Dialect.Postgres, activeEmailIdx);
        assertEq(
            expected = "CREATE UNIQUE INDEX IF NOT EXISTS idx_users_active_email ON users (email) WHERE active = TRUE",
            idxSql
        );

        let altStmts = Schema.renderAlterTable(
            Dialect.Postgres,
            Schema.alterTable("users")
                |> Schema.addColumn(Schema.textCol("bio"))
                |> Schema.renameColumn("bio", "about")
                |> Schema.dropColumn("about")
        );
        assertEq(
            expected =
                "ALTER TABLE users ADD COLUMN bio TEXT" ::
                "ALTER TABLE users RENAME COLUMN bio TO about" ::
                "ALTER TABLE users DROP COLUMN about" ::
                Nil,
            altStmts
        )
    }

    // =========================================================================
    // 2. Live End-to-End SQLite Execution Tests
    // =========================================================================

    def setupEcommerceAnalyticsSchema(): Unit \ {Db, DbError} = {
        let catsTbl = Schema.createTable("categories")
            |> Schema.column(Schema.idCol("id"))
            |> Schema.column(Schema.textCol("name") |> Schema.notNull)
            |> Schema.column(Schema.bigIntCol("parent_id"));

        let itemsTbl = Schema.createTable("items")
            |> Schema.column(Schema.idCol("id"))
            |> Schema.column(Schema.textCol("sku") |> Schema.notNull |> Schema.unique)
            |> Schema.column(Schema.textCol("name") |> Schema.notNull)
            |> Schema.column(Schema.textCol("category") |> Schema.notNull)
            |> Schema.column(Schema.bigIntCol("price_cents") |> Schema.notNull)
            |> Schema.column(Schema.intCol("stock") |> Schema.notNull |> Schema.defaultVal(0));

        let archiveTbl = Schema.createTable("items_archive")
            |> Schema.column(Schema.textCol("sku") |> Schema.primaryKey)
            |> Schema.column(Schema.bigIntCol("price_cents") |> Schema.notNull);

        let idx = Schema.createIndex("idx_items_cat", "items", "category" :: Nil)
            |> Schema.indexIfNotExists;

        let mig = Schema.toMigration(1, "init_analytics", Dialect.Sqlite, catsTbl :: itemsTbl :: archiveTbl :: Nil, idx :: Nil);
        let _ = Migration.runAll(mig :: Nil);
        ()
    }

    def seedAnalyticsData(): Unit \ {Db, DbError} = {
        // Hierarchical category tree: 1 Beverages -> 2 Coffee -> 3 Single Origin, 4 Espresso; 5 Tea
        let _ = Insert.batch("categories", "id" :: "name" :: "parent_id" :: Nil)
            |> Insert.addRow(ToSql.toSql(1i64) :: ToSql.toSql("Beverages") :: SqlValue.nullVal() :: Nil)
            |> Insert.addRow(ToSql.toSql(2i64) :: ToSql.toSql("Coffee") :: ToSql.toSql(1i64) :: Nil)
            |> Insert.addRow(ToSql.toSql(3i64) :: ToSql.toSql("Single Origin") :: ToSql.toSql(2i64) :: Nil)
            |> Insert.addRow(ToSql.toSql(4i64) :: ToSql.toSql("Espresso") :: ToSql.toSql(2i64) :: Nil)
            |> Insert.addRow(ToSql.toSql(5i64) :: ToSql.toSql("Tea") :: ToSql.toSql(1i64) :: Nil)
            |> Insert.execute;

        let _ = Insert.batch("items", "sku" :: "name" :: "category" :: "price_cents" :: "stock" :: Nil)
            |> Insert.addRow(ToSql.toSql("ESP-1") :: ToSql.toSql("House Espresso") :: ToSql.toSql("espresso") :: ToSql.toSql(1800i64) :: ToSql.toSql(10) :: Nil)
            |> Insert.addRow(ToSql.toSql("ESP-2") :: ToSql.toSql("Dark 100% Roast") :: ToSql.toSql("espresso") :: ToSql.toSql(1600i64) :: ToSql.toSql(0) :: Nil)
            |> Insert.addRow(ToSql.toSql("FIL-1") :: ToSql.toSql("Ethiopia Yirg") :: ToSql.toSql("filter") :: ToSql.toSql(2200i64) :: ToSql.toSql(5) :: Nil)
            |> Insert.addRow(ToSql.toSql("FIL-2") :: ToSql.toSql("Kenya_AA") :: ToSql.toSql("filter") :: ToSql.toSql(2600i64) :: ToSql.toSql(8) :: Nil)
            |> Insert.addRow(ToSql.toSql("TEA-1") :: ToSql.toSql("Matcha Reserve") :: ToSql.toSql("tea") :: ToSql.toSql(3000i64) :: ToSql.toSql(3) :: Nil)
            |> Insert.execute;
        ()
    }

    @Test
    def testSqliteRecursiveCteAndWindowFunctions(): Unit \ {Assert, IO} = {
        let res = DbError.runToResult(() -> Sqlite.withDb(Sqlite.inMemoryConfig(), () -> {
            setupEcommerceAnalyticsSchema();
            seedAnalyticsData();

            // 1. WITH RECURSIVE walking the full subtree under "Coffee" (id = 2)
            let baseQ = Query.table("categories")
                |> Query.selectCols(Expr.col("id") :: Expr.col("name") :: Expr.lit(0) :: Nil)
                |> Query.whereEq("id", 2i64);

            let recQ = Query.tableAs("categories", "c")
                |> Query.selectCols(
                    Expr.col("c.id") ::
                    Expr.col("c.name") ::
                    Expr.add(Expr.col("t.depth"), Expr.lit(1)) ::
                    Nil
                )
                |> Query.innerJoinOn("tree t", Expr.colEq("c.parent_id", "t.id"));

            let treeRows = Query.table("tree")
                |> Query.withRecursiveCte("tree", "id" :: "name" :: "depth" :: Nil, baseQ, recQ)
                |> Query.columns("name" :: "depth" :: Nil)
                |> Query.orderByAsc("depth")
                |> Query.orderByAsc("name")
                |> Query.fetchAllWith(r -> (Row.requireString("name", r), Row.requireInt("depth", r)));

            assertEq(
                expected = ("Coffee", 0) :: ("Espresso", 1) :: ("Single Origin", 1) :: Nil,
                treeRows
            );

            // 2. Window functions: ROW_NUMBER, LAG with default, running SUM + named WINDOW
            let winSpec = Window.spec()
                |> Window.partitionBy("category" :: Nil)
                |> Window.orderByAsc("price_cents");

            let runningSum = Window.over(
                winSpec |> Window.rowsBetween(FrameBound.UnboundedPreceding, FrameBound.CurrentRow),
                Func.sumCol("price_cents")
            ) |> Expr.as_("running_cents");

            let rn = Window.overNamed("w", Window.rowNumber()) |> Expr.as_("rn");
            let prevPrice = Window.overNamed("w", Window.lagWithDefault(Expr.col("price_cents"), 1, Expr.lit(0i64)))
                |> Expr.as_("prev_cents");

            let winRows = Query.table("items")
                |> Query.selectCols(Expr.col("sku") :: rn :: runningSum :: prevPrice :: Nil)
                |> Query.whereEq("category", "filter")
                |> Query.window("w", winSpec)
                |> Query.orderByAsc("price_cents")
                |> Query.fetchAllWith(r -> (
                    Row.requireString("sku", r),
                    Row.requireInt("rn", r),
                    Row.requireInt64("running_cents", r),
                    Row.requireInt64("prev_cents", r)
                ));

            assertEq(
                expected =
                    ("FIL-1", 1, 2200i64, 0i64) ::
                    ("FIL-2", 2, 4800i64, 2200i64) ::
                    Nil,
                winRows
            )
        }));
        assertTrue(Result.isOk(res))
    }

    @Test
    def testSqliteCaseFilteredAggregatesSubqueriesSetOpsAndEscapedLike(): Unit \ {Assert, IO} = {
        let res = DbError.runToResult(() -> Sqlite.withDb(Sqlite.inMemoryConfig(), () -> {
            setupEcommerceAnalyticsSchema();
            seedAnalyticsData();

            // 1. Filtered aggregates (`FILTER (WHERE ...)`) + CASE
            let inStockCount = Func.countAll()
                |> Func.filterWhere(Expr.gt("stock", 0))
                |> Expr.as_("in_stock_cnt");
            let totalStock = Func.sumCol("stock") |> Expr.as_("total_stock");

            let stats = Query.table("items")
                |> Query.selectCols(Expr.col("category") :: inStockCount :: totalStock :: Nil)
                |> Query.groupBy("category" :: Nil)
                |> Query.having(Expr.gteExpr(Func.countAll(), Expr.lit(2)))
                |> Query.orderByAsc("category")
                |> Query.fetchAllWith(r -> (
                    Row.requireString("category", r),
                    Row.requireInt("in_stock_cnt", r),
                    Row.requireInt("total_stock", r)
                ));
            assertEq(
                expected = ("espresso", 1, 10) :: ("filter", 2, 13) :: Nil,
                stats
            );

            // 2. Derived table (fromSubquery) + scalar subquery + tupleIn
            let avgPriceSubq = Query.table("items")
                |> Query.selectCols(Func.avgCol("price_cents") :: Nil);

            let aboveAvg = Query.fromSubquery(
                Query.table("items")
                    |> Query.columns("sku" :: "price_cents" :: Nil)
                    |> Query.filter(Expr.gtExpr(Expr.col("price_cents"), Expr.scalarSubquery(avgPriceSubq))),
                "expensive"
            )
                |> Query.columns("sku" :: Nil)
                |> Query.orderByAsc("sku")
                |> Query.fetchAllWith(Row.requireString("sku"));
            assertEq(expected = "FIL-2" :: "TEA-1" :: Nil, aboveAvg);

            let matchedTuples = Query.table("items")
                |> Query.columns("sku" :: Nil)
                |> Query.filter(Expr.tupleIn(
                    "category" :: "stock" :: Nil,
                    (ToSql.toSql("espresso") :: ToSql.toSql(10) :: Nil) ::
                    (ToSql.toSql("tea") :: ToSql.toSql(3) :: Nil) ::
                    Nil
                ))
                |> Query.orderByAsc("sku")
                |> Query.fetchAllWith(Row.requireString("sku"));
            assertEq(expected = "ESP-1" :: "TEA-1" :: Nil, matchedTuples);

            // 3. Compound UNION / EXCEPT + count
            let cheap = Query.table("items") |> Query.columns("sku" :: Nil) |> Query.whereLte("price_cents", 1800i64);
            let tea = Query.table("items") |> Query.columns("sku" :: Nil) |> Query.whereEq("category", "tea");
            let unionQ = cheap |> Query.union(tea) |> Query.orderByAsc("sku");
            assertEq(expected = 3i64, Query.count(unionQ));
            assertEq(expected = "ESP-1" :: "ESP-2" :: "TEA-1" :: Nil, Query.fetchAllWith(Row.requireString("sku"), unionQ));

            // 4. Safe escaped LIKE (`100%` and `_AA` must NOT act as SQL wildcards!)
            let pctMatch = Query.table("items")
                |> Query.whereContains("name", "100%")
                |> Query.fetchAllWith(Row.requireString("sku"));
            assertEq(expected = "ESP-2" :: Nil, pctMatch);

            let underscoreMatch = Query.table("items")
                |> Query.whereIcontains("name", "kenya_aa")
                |> Query.fetchAllWith(Row.requireString("sku"));
            assertEq(expected = "FIL-2" :: Nil, underscoreMatch)
        }));
        assertTrue(Result.isOk(res))
    }

    @Test
    def testSqliteInsertFromSelectUpsertAndUpdateFrom(): Unit \ {Assert, IO} = {
        let res = DbError.runToResult(() -> Sqlite.withDb(Sqlite.inMemoryConfig(), () -> {
            setupEcommerceAnalyticsSchema();
            seedAnalyticsData();

            // 1. INSERT ... SELECT
            let inserted = Insert.fromSelect(
                "items_archive",
                "sku" :: "price_cents" :: Nil,
                Query.table("items")
                    |> Query.columns("sku" :: "price_cents" :: Nil)
                    |> Query.whereEq("category", "espresso")
            ) |> Insert.execute;
            assertEq(expected = 2, inserted);

            // 2. Upsert with expression (`stock = items.stock + excluded.stock`)
            let updatedStock = Insert.table("items")
                |> Insert.set("sku", "ESP-1")
                |> Insert.set("name", "House Espresso")
                |> Insert.set("category", "espresso")
                |> Insert.set("price_cents", 1800i64)
                |> Insert.set("stock", 7)
                |> Insert.onConflictDoUpdateExprs(
                    "sku" :: Nil,
                    ("stock", Expr.add(Expr.col("items.stock"), Expr.excluded("stock"))) :: Nil
                )
                |> Insert.returning("stock" :: Nil)
                |> Insert.fetchOneWith(Row.requireInt("stock"));
            assertEq(expected = Some(17), updatedStock);

            // 3. UPDATE ... FROM (subquery) ...
            let adjSubq = Query.table("items_archive")
                |> Query.selectCols(Expr.col("sku") :: (Expr.add(Expr.col("price_cents"), Expr.lit(250i64)) |> Expr.as_("bumped")) :: Nil);
            let updCount = Update.table("items")
                |> Update.setExpr("price_cents", Expr.col("adj.bumped"))
                |> Update.fromSubquery(adjSubq, "adj")
                |> Update.filter(Expr.colEq("items.sku", "adj.sku"))
                |> Update.executeSafe;
            assertEq(expected = 2, updCount);

            let newEsp1Price = Query.table("items")
                |> Query.columns("price_cents" :: Nil)
                |> Query.whereEq("sku", "ESP-1")
                |> Query.fetchScalarInt64("price_cents");
            assertEq(expected = Some(2050i64), newEsp1Price)
        }));
        assertTrue(Result.isOk(res))
    }

    @Test
    def testSqliteExecuteSafeAndKeysetPagination(): Unit \ {Assert, IO} = {
        let res = DbError.runToResult(() -> Sqlite.withDb(Sqlite.inMemoryConfig(), () -> {
            setupEcommerceAnalyticsSchema();
            seedAnalyticsData();

            // executeSafe refuses unfiltered UPDATE and DELETE!
            let badUpd = DbError.runToResult(() -> Update.table("items") |> Update.set("stock", 0) |> Update.executeSafe);
            assertTrue(Result.isErr(badUpd));
            let badDel = DbError.runToResult(() -> Delete.table("items") |> Delete.executeSafe);
            assertTrue(Result.isErr(badDel));

            // Keyset / Cursor pagination walking all 5 items 2-at-a-time (id ASC)
            let decodeIdSku = r -> (Row.requireInt64("id", r), Row.requireString("sku", r));
            let cursorOf = match (id, _) -> "${id}";
            let baseQ = Query.table("items") |> Query.columns("id" :: "sku" :: Nil);

            let p1 = Query.keysetPaginateWith("id", SortDir.Asc, 2, (None: Option[Int64]), cursorOf, decodeIdSku, baseQ);
            assertEq(expected = 2, Page.keysetCount(p1));
            assertTrue(Page.keysetHasMore(p1));
            assertEq(expected = Some("2"), Page.keysetNextCursor(p1));

            let p2 = Query.keysetPaginateWith("id", SortDir.Asc, 2, Some(2i64), cursorOf, decodeIdSku, baseQ);
            assertEq(expected = 2, Page.keysetCount(p2));
            assertTrue(Page.keysetHasMore(p2));
            assertEq(expected = Some("4"), Page.keysetNextCursor(p2));

            let p3 = Query.keysetPaginateWith("id", SortDir.Asc, 2, Some(4i64), cursorOf, decodeIdSku, baseQ);
            assertEq(expected = 1, Page.keysetCount(p3));
            assertFalse(Page.keysetHasMore(p3));
            assertEq(expected = None, Page.keysetNextCursor(p3))
        }));
        assertTrue(Result.isOk(res))
    }

    @Test
    def testSqliteTypedColAggregatesAndSchemaMigrationRollback(): Unit \ {Assert, IO} = {
        let res = DbError.runToResult(() -> Sqlite.withDb(Sqlite.inMemoryConfig(), () -> {
            setupEcommerceAnalyticsSchema();
            seedAnalyticsData();

            let colPrice = Col.int64("price_cents");
            let colName = Col.text("name");
            let totalFilterPrice = Query.table("items")
                |> Query.selectCols((Col.sum(colPrice) |> Expr.as_("s")) :: Nil)
                |> Query.filter(Col.icontains(colName, "kenya"))
                |> Query.fetchScalarInt64("s");
            assertEq(expected = Some(2600i64), totalFilterPrice);

            let catsTbl = Schema.createTable("categories") |> Schema.column(Schema.idCol("id"));
            let itemsTbl = Schema.createTable("items") |> Schema.column(Schema.idCol("id"));
            let archiveTbl = Schema.createTable("items_archive") |> Schema.column(Schema.textCol("sku") |> Schema.primaryKey);
            let idx = Schema.createIndex("idx_items_cat", "items", "category" :: Nil);
            let mig = Schema.toMigration(1, "init_analytics", Dialect.Sqlite, catsTbl :: itemsTbl :: archiveTbl :: Nil, idx :: Nil);
            let rolled = Migration.rollbackLast(mig :: Nil);
            assertEq(expected = Some(1), rolled)
        }));
        assertTrue(Result.isOk(res))
    }

}
