mod TestSqlQueryBuilder {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Weft.Db
    use Weft.Db.Sqlite
    use Weft.Db.SqliteConfig
    use Weft.DbError
    use Weft.FromRow
    use Weft.Page
    use Weft.Row
    use Weft.Sql.Col
    use Weft.Sql.Delete
    use Weft.Sql.Expr
    use Weft.Sql.Insert
    use Weft.Sql.Query
    use Weft.Sql.SortDir
    use Weft.Sql.Table
    use Weft.Sql.Update
    use Weft.SqlValue
    use Weft.ToSql

    // Domain type implementing `FromRow`
    enum ProductRow {
        case ProductRow({
            id         = Int64,
            sku        = String,
            name       = String,
            category   = String,
            priceCents = Int64,
            stock      = Int32,
            note       = Option[String]
        })
    }

    instance FromRow[ProductRow] {
        pub def fromRow(r: Row): ProductRow \ DbError =
            ProductRow.ProductRow({
                id         = Col.read(colId(), r),
                sku        = Col.read(colSku(), r),
                name       = Col.read(colName(), r),
                category   = Col.read(colCategory(), r),
                priceCents = Col.read(colPrice(), r),
                stock      = Col.read(colStock(), r),
                note       = Col.read(colNote(), r)
            })
    }

    def colId(): Col[Int64]                = Col.int64("id")
    def colSku(): Col[String]              = Col.text("sku")
    def colName(): Col[String]             = Col.text("name")
    def colCategory(): Col[String]         = Col.text("category")
    def colPrice(): Col[Int64]             = Col.int64("price_cents")
    def colStock(): Col[Int32]             = Col.int("stock")
    def colNote(): Col[Option[String]]     = Col.nullableText("note")

    def productsTable(): Table[ProductRow] =
        Table.make(
            "products",
            "id" :: "sku" :: "name" :: "category" :: "price_cents" :: "stock" :: "note" :: Nil,
            FromRow.fromRow
        )

    // =========================================================================
    // 1. Pure SQL Compilation Tests (Zero IO!)
    // =========================================================================

    @Test
    def testPureQueryExprInsertUpdateDeleteCompilation(): Unit \ Assert = {
        // Complex SELECT with joins, dynamic filters, OR group, whitelisted ORDER BY, LIMIT/OFFSET, FOR UPDATE SKIP LOCKED
        let searchOpt = Some("  espresso  ");
        let emptyCat: Option[String] = Some("   ");
        let q = Query.tableAs("products", "p")
            |> Query.columns("p.id" :: "p.sku" :: "p.name" :: Nil)
            |> Query.leftJoin("categories c", "c.id = p.category_id")
            |> Query.whenNonBlank(emptyCat, (c, acc) -> Query.whereEq("p.category", c, acc))
            |> Query.whenNonBlank(searchOpt, (term, acc) -> {
                let pat = "%${term}%";
                Query.filter(
                    Expr.anyOf(Expr.ilike("p.name", pat) :: Expr.like("p.sku", pat) :: Nil),
                    acc
                )
            })
            |> Query.whereIn("p.status", "active" :: "featured" :: Nil)
            |> Query.orderByWhitelisted(
                ("price", "p.price_cents") :: ("name", "p.name") :: Nil,
                "price",
                "p.id",
                SortDir.Desc
            )
            |> Query.limit(20)
            |> Query.offset(40)
            |> Query.forUpdateSkipLocked;

        let (sql, params) = Query.toSql(q);
        assertEq(
            expected =
                "SELECT p.id, p.sku, p.name FROM products p " +
                "LEFT JOIN categories c ON c.id = p.category_id " +
                "WHERE ((LOWER(p.name) LIKE LOWER(?)) OR (p.sku LIKE ?)) AND (p.status IN (?, ?)) " +
                "ORDER BY p.price_cents DESC LIMIT ? OFFSET ? FOR UPDATE SKIP LOCKED",
            sql
        );
        assertEq(
            expected =
                SqlValue.text("%espresso%") ::
                SqlValue.text("%espresso%") ::
                SqlValue.text("active") ::
                SqlValue.text("featured") ::
                SqlValue.int(20) ::
                SqlValue.int(40) ::
                Nil,
            params
        );

        // toCountSql strips ORDER BY / LIMIT / OFFSET / lock clause
        let (cntSql, cntParams) = Query.toCountSql(q);
        assertTrue(String.startsWith({prefix = "SELECT COUNT(*) AS _weft_cnt FROM products p LEFT JOIN"}, cntSql));
        assertFalse(String.contains({substr = "ORDER BY"}, cntSql));
        assertFalse(String.contains({substr = "LIMIT"}, cntSql));
        assertEq(expected = 4, List.length(cntParams));

        // DISTINCT or GROUP BY wraps count in subquery
        let grouped = Query.table("orders")
            |> Query.columns("user_id" :: Nil)
            |> Query.groupBy("user_id" :: Nil)
            |> Query.having(Expr.gt("COUNT(*)", 2));
        let (gCntSql, gCntParams) = Query.toCountSql(grouped);
        assertEq(
            expected = "SELECT COUNT(*) AS _weft_cnt FROM (SELECT user_id FROM orders GROUP BY user_id HAVING COUNT(*) > ?) AS _weft_sub",
            gCntSql
        );
        assertEq(expected = SqlValue.int(2) :: Nil, gCntParams);

        // Empty IN / NOT IN produces valid safe SQL
        assertEq(expected = ("1 = 0", Nil), Expr.toSql(Expr.isIn("id", (Nil: List[Int64]))));
        assertEq(expected = ("1 = 1", Nil), Expr.toSql(Expr.notIn("id", (Nil: List[Int64]))));

        // INSERT with ToSql (including Option -> SqlNull) + ON CONFLICT DO UPDATE + RETURNING
        let noneNote: Option[String] = None;
        let ins = Insert.table("products")
            |> Insert.set("sku", "ETH-01")
            |> Insert.set("price_cents", 1800i64)
            |> Insert.set("note", noneNote)
            |> Insert.onConflictDoUpdate("sku" :: Nil, "price_cents" :: "note" :: Nil)
            |> Insert.returning("id" :: "sku" :: Nil);
        let (insSql, insParams) = Insert.toSql(ins);
        assertEq(
            expected = "INSERT INTO products (sku, price_cents, note) VALUES (?, ?, ?) ON CONFLICT (sku) DO UPDATE SET price_cents = excluded.price_cents, note = excluded.note RETURNING id, sku",
            insSql
        );
        assertEq(
            expected = SqlValue.text("ETH-01") :: SqlValue.int64(1800i64) :: SqlValue.nullVal() :: Nil,
            insParams
        );

        // UPDATE with setExpr1 + WHERE
        let upd = Update.table("products")
            |> Update.setExpr1("stock", "stock - ?", 3)
            |> Update.whereEq("id", 42i64)
            |> Update.whereGte("stock", 3);
        let (updSql, updParams) = Update.toSql(upd);
        assertEq(
            expected = "UPDATE products SET stock = stock - ? WHERE (id = ?) AND (stock >= ?)",
            updSql
        );
        assertEq(
            expected = SqlValue.int(3) :: SqlValue.int64(42i64) :: SqlValue.int(3) :: Nil,
            updParams
        );

        // DELETE with RETURNING
        let del = Delete.table("sessions")
            |> Delete.whereLte("expires_at_ms", 9999i64)
            |> Delete.returning("id" :: Nil);
        assertEq(
            expected = ("DELETE FROM sessions WHERE expires_at_ms <= ? RETURNING id", SqlValue.int64(9999i64) :: Nil),
            Delete.toSql(del)
        )
    }

    // =========================================================================
    // 2. End-to-End SQLite Execution Tests (Split into focused tests)
    // =========================================================================

    def initTestSchema(): Unit \ {Db, DbError} = {
        let _ = Db.executeSql(
            "CREATE TABLE products (" +
            "id INTEGER PRIMARY KEY AUTOINCREMENT, " +
            "sku TEXT NOT NULL UNIQUE, " +
            "name TEXT NOT NULL, " +
            "category TEXT NOT NULL, " +
            "price_cents INTEGER NOT NULL, " +
            "stock INTEGER NOT NULL, " +
            "note TEXT)"
        );
        let _ = Db.executeSql(
            "CREATE TABLE reviews (" +
            "id INTEGER PRIMARY KEY AUTOINCREMENT, " +
            "product_id INTEGER NOT NULL, " +
            "rating INTEGER NOT NULL)"
        );
        ()
    }

    def seedProducts(): Int64 \ {Db, DbError} = {
        let tbl = productsTable();
        let id1 = Table.insert(tbl)
            |> Col.setInsert(colSku(), "ESP-01")
            |> Col.setInsert(colName(), "Velvet Espresso")
            |> Col.setInsert(colCategory(), "espresso")
            |> Col.setInsert(colPrice(), 1800i64)
            |> Col.setInsert(colStock(), 10)
            |> Col.setInsert(colNote(), Some("House favorite"))
            |> Insert.insertAndGetId;
        let _ = Insert.batch("products", "sku" :: "name" :: "category" :: "price_cents" :: "stock" :: "note" :: Nil)
            |> Insert.addRow(ToSql.toSql("FIL-01") :: ToSql.toSql("Yirgacheffe Pour Over") :: ToSql.toSql("filter") :: ToSql.toSql(2200i64) :: ToSql.toSql(5) :: ToSql.toSql((None: Option[String])) :: Nil)
            |> Insert.addRow(ToSql.toSql("FIL-02") :: ToSql.toSql("Kenya AA Bright") :: ToSql.toSql("filter") :: ToSql.toSql(2400i64) :: ToSql.toSql(8) :: ToSql.toSql(Some("Citrus")) :: Nil)
            |> Insert.addRow(ToSql.toSql("ESP-02") :: ToSql.toSql("Dark Roast Blend") :: ToSql.toSql("espresso") :: ToSql.toSql(1600i64) :: ToSql.toSql(0) :: ToSql.toSql((None: Option[String])) :: Nil)
            |> Insert.execute;
        id1
    }

    @Test
    def testSqliteBatchInsertUpsertAndReturning(): Unit \ {Assert, IO} = {
        let res = DbError.runToResult(() -> Sqlite.withDb(SqliteConfig.inMemory(), () -> {
            initTestSchema();
            let id1 = seedProducts();
            assertEq(expected = 1i64, id1);

            let upsertedOpt = Insert.table("products")
                |> Insert.set("sku", "ESP-01")
                |> Insert.set("name", "Velvet Espresso Reserve")
                |> Insert.set("category", "espresso")
                |> Insert.set("price_cents", 1950i64)
                |> Insert.set("stock", 12)
                |> Insert.set("note", Some("Updated"))
                |> Insert.onConflictDoUpdate("sku" :: Nil, "name" :: "price_cents" :: "stock" :: "note" :: Nil)
                |> Insert.returning("id" :: "sku" :: "name" :: "category" :: "price_cents" :: "stock" :: "note" :: Nil)
                |> Insert.fetchOne;
            match upsertedOpt {
                case Some(ProductRow.ProductRow(p)) =>
                    assertEq(expected = "Velvet Espresso Reserve", p#name);
                    assertEq(expected = 1950i64, p#priceCents);
                    assertEq(expected = 12, p#stock)
                case None => Assert.fail("Expected RETURNING row from upsert")
            }
        }));
        assertTrue(Result.isOk(res))
    }

    @Test
    def testSqliteTypedTableFindPaginateIlikeAndJoin(): Unit \ {Assert, IO} = {
        let res = DbError.runToResult(() -> Sqlite.withDb(SqliteConfig.inMemory(), () -> {
            initTestSchema();
            let id1 = seedProducts();
            let tbl = productsTable();

            match Table.findBy(tbl, colSku(), "FIL-02") {
                case Some(ProductRow.ProductRow(p)) =>
                    assertEq(expected = "Kenya AA Bright", p#name);
                    assertEq(expected = Some("Citrus"), p#note)
                case None => Assert.fail("Expected FIL-02 product")
            };
            assertTrue(Table.existsWhere(tbl, Col.eq(colCategory(), "filter")));
            assertEq(expected = 2i64, Table.countWhere(tbl, Col.eq(colCategory(), "filter")));

            let page1 = Table.read(tbl)
                |> Query.filter(Col.gt(colStock(), 0))
                |> Col.orderAsc(colPrice())
                |> Table.paginate(tbl, 1, 2);
            assertEq(expected = 3i64, Page.totalItems(page1));
            assertEq(expected = 2, Page.totalPages(page1));
            assertEq(expected = 2, List.length(Page.items(page1)));
            assertTrue(Page.hasNext(page1));

            let page2 = Table.read(tbl)
                |> Query.filter(Col.gt(colStock(), 0))
                |> Col.orderAsc(colPrice())
                |> Table.paginate(tbl, 2, 2);
            assertEq(expected = 1, List.length(Page.items(page2)));
            assertFalse(Page.hasNext(page2));

            let foundKenya: List[ProductRow] = Query.table("products")
                |> Query.whereIlike("name", "%kenya%")
                |> Query.fetchAll;
            assertEq(expected = 1, List.length(foundKenya));

            let _ = Insert.table("reviews")
                |> Insert.set("product_id", id1)
                |> Insert.set("rating", 5)
                |> Insert.execute;
            let pId = Col.of("p", colId());
            let rPid = Col.of("r", Col.int64("product_id"));
            let joined = Table.readAs("p", tbl)
                |> Query.innerJoin("reviews r", Col.joinEq(pId, rPid))
                |> Query.filter(Col.gte(Col.of("r", Col.int("rating")), 5))
                |> Table.fetchAll(tbl);
            assertEq(expected = 1, List.length(joined))
        }));
        assertTrue(Result.isOk(res))
    }

    @Test
    def testSqliteAtomicUpdateDeleteAndTransactionResultRollback(): Unit \ {Assert, IO} = {
        let res = DbError.runToResult(() -> Sqlite.withDb(SqliteConfig.inMemory(), () -> {
            initTestSchema();
            let id1 = seedProducts();
            let tbl = productsTable();

            let rollbackOutcome: Result[String, Unit] = Db.transactionResult(() -> {
                let updated = Update.table("products")
                    |> Update.setExpr1("stock", "stock - ?", 5)
                    |> Update.whereEq("id", id1)
                    |> Update.whereGte("stock", 5)
                    |> Update.execute;
                assertEq(expected = 1, updated);
                Err("payment declined -> rollback!")
            });
            assertEq(expected = Err("payment declined -> rollback!"), rollbackOutcome);

            match Table.findBy(tbl, colId(), id1) {
                case Some(ProductRow.ProductRow(p)) => assertEq(expected = 10, p#stock)
                case None => Assert.fail("Expected product 1 after rollback")
            };

            let deleted = Table.deleteBy(tbl, colSku(), "ESP-02");
            assertEq(expected = 1, deleted);
            assertEq(expected = 3, List.length(Table.all(tbl)))
        }));
        assertTrue(Result.isOk(res))
    }

}
