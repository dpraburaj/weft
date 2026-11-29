pub mod Features.Catalog.CatalogStore {
    use Features.Catalog.CatalogStore
    use Shared.Domain.{CatalogFilter, NewProduct, Product, ProductImage}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Page
    use weft::Weft.Row
    use weft::Weft.Sql.Col
    use weft::Weft.Sql.Expr
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Table
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue

    ///
    /// High-level persistence store for the Catalog vertical slice.
    /// Keeps all product SQL isolated from HTTP handlers, views, and domain logic.
    ///
    pub eff CatalogStore {
        def listProducts(filter: CatalogFilter): Page[Product]
        def listAllProducts(): List[Product]
        def findBySlug(slug: String): Option[Product]
        def findById(pid: Int64): Option[Product]
        def findImage(pid: Int64): Option[ProductImage]
        def createProduct(spec: NewProduct): Int64
        def updateStock(pid: Int64, newStock: Int32): Bool
    }

    ///
    /// SQLite/SQL implementation of `CatalogStore` backed by Weft's `Db` effect.
    ///
    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - CatalogStore) + {Db, DbError} =
        run {
            f()
        } with handler CatalogStore {
            def listProducts(filter, k)  = k(dbListProducts(filter))
            def listAllProducts(k)       = k(dbListAllProducts())
            def findBySlug(slug, k)      = k(dbFindBySlug(slug))
            def findById(pid, k)         = k(dbFindById(pid))
            def findImage(pid, k)        = k(dbFindImage(pid))
            def createProduct(spec, k)   = k(dbCreateProduct(spec))
            def updateStock(pid, st, k)  = k(dbUpdateStock(pid, st))
        }

    ///
    /// Pure read-only in-memory handler for unit-testing Catalog handlers with zero `Db` or `IO`.
    ///
    pub def runPureReadOnly(products: List[Product], f: Unit -> a \ ef): a \ (ef - CatalogStore) =
        run {
            f()
        } with handler CatalogStore {
            def listProducts(filter, k) =
                let filtered = products
                    |> List.filter(p -> match filter#category {
                        case Some(c) if not String.isEmpty(String.trim(c)) => p#category == String.trim(c)
                        case _ => true
                    })
                    |> List.filter(p -> match filter#search {
                        case Some(q) if not String.isEmpty(String.trim(q)) =>
                            let needle = String.toLowerCase(String.trim(q));
                            String.contains({substr = needle}, String.toLowerCase(p#name)) or
                            String.contains({substr = needle}, String.toLowerCase(p#description)) or
                            String.contains({substr = needle}, String.toLowerCase(p#sku))
                        case _ => true
                    });
                let total = Int32.toInt64(List.length(filtered));
                let pg = Page.normalizePage(filter#page);
                let pp = Page.clampPerPage(24, filter#perPage);
                let sliced = filtered |> List.drop(Page.offset(pg, pp)) |> List.take(pp);
                k(Page.make(sliced, pg, pp, total))
            def listAllProducts(k) = k(products)
            def findBySlug(slug, k) = k(List.find(p -> p#slug == slug, products))
            def findById(pid, k) = k(List.find(p -> p#id == pid, products))
            def findImage(_, k) = k(None)
            def createProduct(_, k) = k(0i64)
            def updateStock(_, _, k) = k(false)
        }

    // --- SQLite Repository Queries (Private to CatalogStore) ---

    def colId(): Col[Int64]          = Col.int64("id")
    def colSku(): Col[String]        = Col.text("sku")
    def colSlug(): Col[String]       = Col.text("slug")
    def colName(): Col[String]       = Col.text("name")
    def colCategory(): Col[String]   = Col.text("category")
    def colDescription(): Col[String] = Col.text("description")
    def colPriceCents(): Col[Int64]  = Col.int64("price_cents")
    def colStock(): Col[Int32]       = Col.int("stock")

    def productsTable(): Table[Product] =
        Table.make(
            "products",
            "id" :: "sku" :: "slug" :: "name" :: "category" :: "description" :: "price_cents" :: "stock" ::
            "CASE WHEN image_blob IS NOT NULL THEN 1 ELSE 0 END AS has_image" :: Nil,
            decodeProduct
        )

    def decodeProduct(r: Row): Product \ DbError = {
        id          = Col.read(colId(), r),
        sku         = Col.read(colSku(), r),
        slug        = Col.read(colSlug(), r),
        name        = Col.read(colName(), r),
        category    = Col.read(colCategory(), r),
        description = Col.read(colDescription(), r),
        priceCents  = Col.read(colPriceCents(), r),
        stock       = Col.read(colStock(), r),
        hasImage    = Row.requireInt("has_image", r) != 0
    }

    def dbListProducts(filter: CatalogFilter): Page[Product] \ {Db, DbError} = {
        let tbl = productsTable();
        let pp = Page.clampPerPage(24, filter#perPage);
        let baseQuery = Table.read(tbl)
            |> Query.whenNonBlank(filter#category, (c, q) ->
                Query.filter(Col.eq(colCategory(), c), q)
            )
            |> Query.whenNonBlank(filter#search, (term, q) -> {
                let pat = "%${term}%";
                Query.filter(
                    Expr.anyOf(
                        Col.like(colName(), pat) ::
                        Col.like(colDescription(), pat) ::
                        Col.like(colSku(), pat) ::
                        Nil
                    ),
                    q
                )
            });
        let sortedQuery = match filter#sort {
            case "price_asc"  => baseQuery |> Col.orderAsc(colPriceCents()) |> Col.orderAsc(colId())
            case "price_desc" => baseQuery |> Col.orderDesc(colPriceCents()) |> Col.orderAsc(colId())
            case "name_asc"   => baseQuery |> Col.orderAsc(colName()) |> Col.orderAsc(colId())
            case _            => baseQuery |> Col.orderAsc(colId())
        };
        Table.paginate(tbl, filter#page, pp, sortedQuery)
    }

    def dbListAllProducts(): List[Product] \ {Db, DbError} = {
        let tbl = productsTable();
        Table.read(tbl)
            |> Col.orderDesc(colId())
            |> Table.fetchAll(tbl)
    }

    def dbFindBySlug(slug: String): Option[Product] \ {Db, DbError} =
        Table.findBy(productsTable(), colSlug(), slug)

    def dbFindById(pid: Int64): Option[Product] \ {Db, DbError} =
        Table.findBy(productsTable(), colId(), pid)

    def dbFindImage(pid: Int64): Option[ProductImage] \ {Db, DbError} =
        Query.table("products")
            |> Query.columns("image_mime" :: "image_blob" :: Nil)
            |> Query.filter(Col.eq(colId(), pid))
            |> Query.whereNotNull("image_blob")
            |> Query.fetchOneWith(r -> {
                mime = Row.optionalString("image_mime", r) |> Option.getWithDefault("application/octet-stream"),
                data = Row.requireBlob("image_blob", r)
            })

    def dbCreateProduct(spec: NewProduct): Int64 \ {Db, DbError} = {
        let (mimeVal, blobVal) = match spec#image {
            case Some(img) => (SqlValue.text(img#mime), SqlValue.blob(img#data))
            case None      => (SqlValue.nullVal(), SqlValue.nullVal())
        };
        Table.insert(productsTable())
            |> Col.setInsert(colSku(), spec#sku)
            |> Col.setInsert(colSlug(), spec#slug)
            |> Col.setInsert(colName(), spec#name)
            |> Col.setInsert(colCategory(), spec#category)
            |> Col.setInsert(colDescription(), spec#description)
            |> Col.setInsert(colPriceCents(), spec#priceCents)
            |> Col.setInsert(colStock(), spec#stock)
            |> Insert.set("image_mime", mimeVal)
            |> Insert.set("image_blob", blobVal)
            |> Insert.insertAndGetId
    }

    def dbUpdateStock(pid: Int64, newStock: Int32): Bool \ {Db, DbError} =
        Table.update(productsTable())
            |> Col.setUpdate(colStock(), Int32.max(0, newStock))
            |> Update.filter(Col.eq(colId(), pid))
            |> Update.execute > 0

}
