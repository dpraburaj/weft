pub mod Features.Catalog.CatalogStore {
    use Features.Catalog.CatalogStore
    use Features.Catalog.CatalogStorePure
    use Features.Catalog.InventoryStore
    use Shared.Domain.{
        CatalogFilter, Category, NewProduct, Product, ProductImage,
        ProductImageMeta, UpdateProductInput
    }
    use Time.Clock
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Page
    use weft::Weft.Page.KeysetPage
    use weft::Weft.PubSub
    use weft::Weft.Row
    use weft::Weft.Sql.Col
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Expr
    use weft::Weft.Sql.Expr.SortDir
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Table
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue
    use weft::Weft.Storage
    use weft::Weft.StorageError
    use weft::Weft.ToSql

    ///
    /// Focused domain effect for Products, Multi-Image Galleries, and Categories.
    /// (Variants & Inventory -> `InventoryStore`, Collections -> `CollectionStore`,
    /// Reviews -> `ReviewStore`, Shipping/Tax -> `ShippingTaxStore`, Settings/CMS/Audit -> `StoreSettingsStore`.)
    ///
    pub eff CatalogStore {
        def listProducts(filter: CatalogFilter): Page[Product]
        def listProductsKeyset(afterId: Option[Int64], perPage: Int32): KeysetPage[Product]
        def listAllProducts(): List[Product]
        def findBySlug(slug: String): Option[Product]
        def findById(pid: Int64): Option[Product]
        def listRelatedProducts(pid: Int64, category: String, limit: Int32): List[Product]
        def findImage(pid: Int64): Option[ProductImage]
        def listProductImages(pid: Int64): List[ProductImageMeta]
        def findProductImageById(imgId: Int64): Option[ProductImage]
        def addProductImage(pid: Int64, mime: String, data: Vector[Int8], altText: String): Int64
        def deleteProductImage(imgId: Int64): Bool
        def createProduct(spec: NewProduct): Int64
        def updateProduct(pid: Int64, input: UpdateProductInput): Option[Product]
        def updateProductStatus(pid: Int64, status: String): Bool
        def deleteProduct(pid: Int64): Bool
        def updateStock(pid: Int64, newStock: Int32): Bool
        def listCategories(): List[Category]
        def createCategory(slug: String, name: String, description: String): Int64
        def createSubCategory(slug: String, name: String, description: String, parentIdOpt: Option[Int64]): Int64
        def deleteCategory(id: Int64): Bool
    }

    pub def runPure(
        seedProducts: List[Product],
        f: Unit -> a \ ef
    ): a \ (ef - CatalogStore) + InventoryStore =
        CatalogStorePure.runPure(seedProducts, f)

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - CatalogStore) + {Db, DbError, Storage, StorageError, PubSub, Clock} =
        run {
            f()
        } with handler CatalogStore {
            def listProducts(filter, k)             = k(dbListProducts(filter))
            def listProductsKeyset(afterId, pp, k)  = k(dbListProductsKeyset(afterId, pp))
            def listAllProducts(k)                  = k(dbListAllProducts())
            def findBySlug(slug, k)                 = k(dbFindBySlug(slug))
            def findById(pid, k)                    = k(dbFindById(pid))
            def listRelatedProducts(pid, cat, lim, k) = k(dbListRelatedProducts(pid, cat, lim))
            def findImage(pid, k)                   = k(dbFindImage(pid))
            def listProductImages(pid, k)           = k(dbListProductImages(pid))
            def findProductImageById(imgId, k)      = k(dbFindProductImageById(imgId))
            def addProductImage(pid, m, d, alt, k)  = k(dbAddProductImage(pid, m, d, alt))
            def deleteProductImage(imgId, k)        = k(dbDeleteProductImage(imgId))
            def createProduct(spec, k)              = k(dbCreateProduct(spec))
            def updateProduct(pid, inp, k)          = k(dbUpdateProduct(pid, inp))
            def updateProductStatus(pid, st, k)     = k(dbUpdateProductStatus(pid, st))
            def deleteProduct(pid, k)               = k(dbDeleteProduct(pid))
            def updateStock(pid, st, k)             = k(dbUpdateStock(pid, st))
            def listCategories(k)                   = k(dbListCategories())
            def createCategory(s, n, d, k)          = k(dbCreateCategory(s, n, d, None))
            def createSubCategory(s, n, d, pid, k)  = k(dbCreateCategory(s, n, d, pid))
            def deleteCategory(id, k)               = k(dbDeleteCategory(id))
        }

    // =========================================================================
    // SQLite Repository Queries
    // =========================================================================

    def colId(): Col[Int64]       = Col.int64("id")
    def colSku(): Col[String]     = Col.text("sku")
    def colSlug(): Col[String]    = Col.text("slug")
    def colName(): Col[String]    = Col.text("name")
    def colCategory(): Col[String]= Col.text("category")
    def colStatus(): Col[String]  = Col.text("status")
    def colTags(): Col[String]    = Col.text("tags")
    def colDesc(): Col[String]    = Col.text("description")
    def colPrice(): Col[Int64]    = Col.int64("price_cents")

    pub def productColumns(): List[String] =
        "id" :: "sku" :: "slug" :: "name" :: "category" :: "vendor" :: "status" :: "tags" ::
        "description" :: "meta_title" :: "meta_description" :: "price_cents" :: "compare_at_price_cents" :: "stock" ::
        "(CASE WHEN image_key IS NOT NULL OR image_blob IS NOT NULL OR EXISTS (SELECT 1 FROM product_images pi WHERE pi.product_id = products.id) THEN 1 ELSE 0 END) AS has_image" ::
        "image_key" ::
        "COALESCE((SELECT v.id FROM product_variants v WHERE v.product_id = products.id ORDER BY v.position ASC, v.id ASC LIMIT 1), products.id) AS default_variant_id" ::
        "(SELECT COUNT(*) FROM product_variants v WHERE v.product_id = products.id) AS variant_count" ::
        Nil

    pub def productsTable(): Table[Product] =
        Table.make("products", productColumns(), decodeProduct)

    pub def decodeProduct(r: Row): Product \ DbError = {
        id                  = Col.read(colId(), r),
        sku                 = Col.read(colSku(), r),
        slug                = Col.read(colSlug(), r),
        name                = Col.read(colName(), r),
        category            = Col.read(colCategory(), r),
        vendor              = Row.requireString("vendor", r),
        status              = Row.requireString("status", r),
        tags                = Row.requireString("tags", r),
        description         = Col.read(colDesc(), r),
        metaTitle           = Row.requireString("meta_title", r),
        metaDescription     = Row.requireString("meta_description", r),
        priceCents          = Col.read(colPrice(), r),
        compareAtPriceCents = Row.optionalInt64("compare_at_price_cents", r),
        stock               = Row.requireInt("stock", r),
        hasImage            = Row.requireInt("has_image", r) != 0,
        imageKey            = Row.optionalString("image_key", r),
        defaultVariantId    = Row.requireInt64("default_variant_id", r),
        variantCount        = Row.requireInt("variant_count", r)
    }

    def expandCategorySlugs(selectedSlug: String, cats: List[Category]): List[String] = {
        let trimmed = String.trim(selectedSlug);
        match List.find(c -> c#slug == trimmed, cats) {
            case None => trimmed :: Nil
            case Some(parent) =>
                let childSlugs = cats
                    |> List.filter(c -> c#parentId == Some(parent#id))
                    |> List.map(c -> c#slug);
                trimmed :: childSlugs
        }
    }

    def categoryInExpr(slugs: List[String]): Expr =
        match slugs {
            case Nil          => Col.eq(colCategory(), "")
            case s :: Nil     => Col.eq(colCategory(), s)
            case s :: rest    => List.foldLeft((acc, sl) -> Expr.or_(acc, Col.eq(colCategory(), sl)), Col.eq(colCategory(), s), rest)
        }

    def applyFilters(filter: CatalogFilter, cats: List[Category], q: Query): Query = {
        let q0 = q |> Query.filter(Col.eq(colStatus(), "active"));
        let q1 = match filter#category {
            case Some(cat) if not String.isEmpty(String.trim(cat)) =>
                let slugs = expandCategorySlugs(cat, cats);
                q0 |> Query.filter(categoryInExpr(slugs))
            case _ => q0
        };
        let q2 = match filter#tag {
            case Some(t) if not String.isEmpty(String.trim(t)) =>
                q1 |> Query.filter(Col.like(colTags(), "%${String.trim(t)}%"))
            case _ => q1
        };
        let q3 = match filter#search {
            case Some(s) if not String.isEmpty(String.trim(s)) =>
                let pat = "%${String.trim(s)}%";
                q2 |> Query.filter(Expr.or_(
                    Expr.or_(Col.like(colName(), pat), Col.like(colDesc(), pat)),
                    Expr.or_(Col.like(colSku(), pat), Col.like(colTags(), pat))
                ))
            case _ => q2
        };
        let q4 = match filter#minPriceCents {
            case Some(mn) if mn > 0i64 => q3 |> Query.whereGte("price_cents", mn)
            case _ => q3
        };
        let q5 = match filter#maxPriceCents {
            case Some(mx) if mx > 0i64 => q4 |> Query.whereLte("price_cents", mx)
            case _ => q4
        };
        if (filter#inStockOnly) q5 |> Query.whereGt("stock", 0) else q5
    }

    def applySort(sort: String, q: Query): Query =
        match sort {
            case "price_asc"  => q |> Col.orderAsc(colPrice()) |> Col.orderAsc(colId())
            case "price_desc" => q |> Col.orderDesc(colPrice()) |> Col.orderAsc(colId())
            case "newest"     => q |> Col.orderDesc(colId())
            case "name"       => q |> Col.orderAsc(colName())
            case _            => q |> Col.orderAsc(colId())
        }

    def dbListProducts(filter: CatalogFilter): Page[Product] \ {Db, DbError} = {
        let tbl = productsTable();
        let cats = dbListCategories();
        let filtered = Table.read(tbl) |> applyFilters(filter, cats);
        let total = filtered |> Query.count;
        let pg = Page.normalizePage(filter#page);
        let pp = Int32.max(1, filter#perPage);
        let items = filtered
            |> applySort(filter#sort)
            |> Query.limit(pp)
            |> Query.offset(Page.offset(pg, pp))
            |> Table.fetchAll(tbl);
        Page.make(items, pg, pp, total)
    }

    def dbListProductsKeyset(afterId: Option[Int64], perPage: Int32): KeysetPage[Product] \ {Db, DbError} = {
        let tbl = productsTable();
        let limit = Int32.max(1, Int32.min(100, perPage));
        Table.read(tbl)
            |> Query.keysetPaginateWith("id", SortDir.Asc, limit, afterId, p -> "${p#id}", decodeProduct)
    }

    def dbListAllProducts(): List[Product] \ {Db, DbError} = {
        let tbl = productsTable();
        Table.read(tbl) |> Col.orderDesc(colId()) |> Table.fetchAll(tbl)
    }

    def dbFindBySlug(slug: String): Option[Product] \ {Db, DbError} =
        Table.findBy(productsTable(), colSlug(), slug)

    def dbFindById(pid: Int64): Option[Product] \ {Db, DbError} =
        Table.findBy(productsTable(), colId(), pid)

    def dbListRelatedProducts(pid: Int64, category: String, lim: Int32): List[Product] \ {Db, DbError} =
        Table.read(productsTable())
            |> Query.filter(Col.eq(colStatus(), "active"))
            |> Query.filter(Col.eq(colCategory(), category))
            |> Query.whereNeq("id", pid)
            |> Col.orderAsc(colId())
            |> Query.limit(Int32.max(1, lim))
            |> Table.fetchAll(productsTable())

    def dbFindImage(pid: Int64): Option[ProductImage] \ {Db, DbError, Storage, StorageError} = {
        let rowOpt = Query.table("products")
            |> Query.columns("image_key" :: "image_mime" :: "image_blob" :: Nil)
            |> Query.whereEq("id", pid)
            |> Query.fetchOneWith(r -> (
                Row.optionalString("image_key", r),
                Row.optionalString("image_mime", r),
                Row.optionalBlob("image_blob", r)
            ));
        let primaryOpt = match rowOpt {
            case Some((Some(key), mimeOpt, _)) =>
                Storage.getOpt(key) |> Option.map(bs -> {
                    mime = Option.getWithDefault("application/octet-stream", mimeOpt),
                    data = bs
                })
            case Some((None, Some(mime), Some(blob))) =>
                Some({ mime = mime, data = blob })
            case _ => None
        };
        match primaryOpt {
            case Some(img) => Some(img)
            case None =>
                match List.head(dbListProductImages(pid)) {
                    case Some(meta) => dbFindProductImageById(meta#id)
                    case None       => None
                }
        }
    }

    def dbListProductImages(pid: Int64): List[ProductImageMeta] \ {Db, DbError} =
        Query.table("product_images")
            |> Query.columns("id" :: "product_id" :: "image_key" :: "mime" :: "alt_text" :: "position" :: Nil)
            |> Query.whereEq("product_id", pid)
            |> Query.orderByAsc("position")
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(r -> {
                id        = Row.requireInt64("id", r),
                productId = Row.requireInt64("product_id", r),
                imageKey  = Row.requireString("image_key", r),
                mime      = Row.requireString("mime", r),
                altText   = Row.requireString("alt_text", r),
                position  = Row.requireInt("position", r)
            })

    def dbFindProductImageById(imgId: Int64): Option[ProductImage] \ {Db, DbError, Storage, StorageError} = {
        let metaOpt = Query.table("product_images")
            |> Query.columns("image_key" :: "mime" :: Nil)
            |> Query.whereEq("id", imgId)
            |> Query.fetchOneWith(r -> (Row.requireString("image_key", r), Row.requireString("mime", r)));
        match metaOpt {
            case None => None
            case Some((key, mime)) =>
                Storage.getOpt(key) |> Option.map(bs -> {
                    mime = mime,
                    data = bs
                })
        }
    }

    def dbAddProductImage(pid: Int64, mime: String, data: Vector[Int8], altText: String): Int64 \ {Db, DbError, Storage, StorageError, Clock} = {
        let ext = if (String.contains({substr = "png"}, mime)) "png" else if (String.contains({substr = "svg"}, mime)) "svg" else if (String.contains({substr = "webp"}, mime)) "webp" else "jpg";
        let key = "products/gallery-${pid}-${Clock.now()}.${ext}";
        Storage.put(key, data);
        let cnt = Query.table("product_images") |> Query.whereEq("product_id", pid) |> Query.count |> Int64.clampToInt32(min = 0, max = 999);
        Insert.table("product_images")
            |> Insert.set("product_id", pid)
            |> Insert.set("image_key", key)
            |> Insert.set("mime", mime)
            |> Insert.set("alt_text", altText)
            |> Insert.set("position", cnt + 1)
            |> Insert.insertAndGetId
    }

    def dbDeleteProductImage(imgId: Int64): Bool \ {Db, DbError} =
        Delete.table("product_images") |> Delete.whereEq("id", imgId) |> Delete.execute > 0

    def dbCreateProduct(spec: NewProduct): Int64 \ {Db, DbError, Storage, StorageError, PubSub, Clock} = {
        let (imgKeyVal, imgMimeVal) = match spec#image {
            case Some(img) =>
                let ext = if (String.contains({substr = "png"}, img#mime)) "png" else if (String.contains({substr = "svg"}, img#mime)) "svg" else "jpg";
                let key = "products/${spec#slug}-${Clock.now()}.${ext}";
                Storage.put(key, img#data);
                (SqlValue.text(key), SqlValue.text(img#mime))
            case None =>
                (SqlValue.nullVal(), SqlValue.nullVal())
        };
        let cmpVal = match spec#compareAtPriceCents {
            case Some(c) => SqlValue.int64(c)
            case None    => SqlValue.nullVal()
        };
        let pid = Db.transaction(() -> {
            let newPid = Insert.table("products")
                |> Insert.set("sku", spec#sku)
                |> Insert.set("slug", spec#slug)
                |> Insert.set("name", spec#name)
                |> Insert.set("category", spec#category)
                |> Insert.set("vendor", spec#vendor)
                |> Insert.set("status", spec#status)
                |> Insert.set("tags", spec#tags)
                |> Insert.set("description", spec#description)
                |> Insert.set("meta_title", if (String.isEmpty(spec#metaTitle)) spec#name else spec#metaTitle)
                |> Insert.set("meta_description", if (String.isEmpty(spec#metaDescription)) spec#description else spec#metaDescription)
                |> Insert.set("price_cents", spec#priceCents)
                |> Insert.set("compare_at_price_cents", cmpVal)
                |> Insert.set("stock", spec#stock)
                |> Insert.set("image_mime", imgMimeVal)
                |> Insert.set("image_key", imgKeyVal)
                |> Insert.insertAndGetId;
            let vid = Insert.table("product_variants")
                |> Insert.set("product_id", newPid)
                |> Insert.set("title", "Default")
                |> Insert.set("sku", spec#sku)
                |> Insert.set("option1", "Default")
                |> Insert.set("option2", "")
                |> Insert.set("price_cents", spec#priceCents)
                |> Insert.set("compare_at_price_cents", cmpVal)
                |> Insert.set("cost_cents", spec#priceCents / 2i64)
                |> Insert.set("stock", spec#stock)
                |> Insert.set("committed", 0)
                |> Insert.set("track_inventory", 1)
                |> Insert.set("weight_grams", 250)
                |> Insert.set("position", 1)
                |> Insert.insertAndGetId;
            let defLoc = dbDefaultLocationName();
            let _ = Insert.table("inventory_adjustments")
                |> Insert.set("variant_id", vid)
                |> Insert.set("location_name", defLoc)
                |> Insert.set("delta", spec#stock)
                |> Insert.set("new_qty", spec#stock)
                |> Insert.set("reason", "restock")
                |> Insert.set("note", "Initial product creation")
                |> Insert.execute;
            newPid
        });
        let _ = PubSub.publish("catalog.events", "product.created:${pid}:${spec#sku}");
        pid
    }

    def dbUpdateProduct(pid: Int64, inp: UpdateProductInput): Option[Product] \ {Db, DbError, PubSub} = {
        let cmpVal = match inp#compareAtPriceCents {
            case Some(c) => SqlValue.int64(c)
            case None    => SqlValue.nullVal()
        };
        let n = Update.table("products")
            |> Update.set("name", inp#name)
            |> Update.set("category", inp#category)
            |> Update.set("vendor", inp#vendor)
            |> Update.set("status", inp#status)
            |> Update.set("tags", inp#tags)
            |> Update.set("description", inp#description)
            |> Update.set("meta_title", inp#metaTitle)
            |> Update.set("meta_description", inp#metaDescription)
            |> Update.set("price_cents", inp#priceCents)
            |> Update.set("compare_at_price_cents", cmpVal)
            |> Update.whereEq("id", pid)
            |> Update.execute;
        if (n > 0) {
            let _ = PubSub.publish("catalog.events", "product.updated:${pid}");
            dbFindById(pid)
        } else None
    }

    def dbUpdateProductStatus(pid: Int64, status: String): Bool \ {Db, DbError, PubSub} = {
        let ok = Update.table("products") |> Update.set("status", status) |> Update.whereEq("id", pid) |> Update.execute > 0;
        if (ok) { let _ = PubSub.publish("catalog.events", "product.status:${pid}:${status}"); () } else ();
        ok
    }

    def dbDeleteProduct(pid: Int64): Bool \ {Db, DbError, PubSub} = {
        let ok = Delete.table("products") |> Delete.whereEq("id", pid) |> Delete.execute > 0;
        if (ok) { let _ = PubSub.publish("catalog.events", "product.deleted:${pid}"); () } else ();
        ok
    }

    def dbUpdateStock(pid: Int64, newStock: Int32): Bool \ {Db, DbError, PubSub} = {
        let clamped = Int32.max(0, newStock);
        let ok = Db.transaction(() -> {
            let updated = Update.table("products") |> Update.set("stock", clamped) |> Update.whereEq("id", pid) |> Update.execute > 0;
            match dbFindDefaultVariantStock(pid) {
                case Some((vid, curStock)) =>
                    let delta = clamped - curStock;
                    let _ = Update.table("product_variants") |> Update.set("stock", clamped) |> Update.whereEq("id", vid) |> Update.execute;
                    let _ = Insert.table("inventory_adjustments")
                        |> Insert.set("variant_id", vid)
                        |> Insert.set("location_name", dbDefaultLocationName())
                        |> Insert.set("delta", delta)
                        |> Insert.set("new_qty", clamped)
                        |> Insert.set("reason", "correction")
                        |> Insert.set("note", "Quick stock update")
                        |> Insert.execute;
                    ()
                case None => ()
            };
            updated
        });
        if (ok) { let _ = PubSub.publish("inventory.events", "stock.updated:${pid}:${clamped}"); () } else ();
        ok
    }

    // --- Categories ---

    def dbListCategories(): List[Category] \ {Db, DbError} =
        Query.table("categories")
            |> Query.columns("id" :: "slug" :: "name" :: "description" :: "position" :: "parent_id" :: Nil)
            |> Query.orderByAsc("position")
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(r -> {
                id          = Row.requireInt64("id", r),
                slug        = Row.requireString("slug", r),
                name        = Row.requireString("name", r),
                description = Row.requireString("description", r),
                position    = Row.requireInt("position", r),
                parentId    = Row.optionalInt64("parent_id", r)
            })

    def dbCreateCategory(slug: String, name: String, desc: String, parentIdOpt: Option[Int64]): Int64 \ {Db, DbError} = {
        let nextPos = Query.table("categories") |> Query.count |> Int64.clampToInt32(min = 0, max = 999);
        let pVal = match parentIdOpt {
            case Some(p) => SqlValue.int64(p)
            case None    => SqlValue.nullVal()
        };
        Insert.table("categories")
            |> Insert.set("slug", slug)
            |> Insert.set("name", name)
            |> Insert.set("description", desc)
            |> Insert.set("position", nextPos + 1)
            |> Insert.set("parent_id", pVal)
            |> Insert.insertAndGetId
    }

    def dbDeleteCategory(id: Int64): Bool \ {Db, DbError} =
        Delete.table("categories") |> Delete.whereEq("id", id) |> Delete.execute > 0


    def dbFindDefaultVariantStock(pid: Int64): Option[(Int64, Int32)] \ {Db, DbError} =
        Query.table("product_variants")
            |> Query.columns("id" :: "stock" :: Nil)
            |> Query.whereEq("product_id", pid)
            |> Query.orderByAsc("position")
            |> Query.orderByAsc("id")
            |> Query.limit(1)
            |> Query.fetchOneWith(r -> (Row.requireInt64("id", r), Row.requireInt("stock", r)))

    def dbDefaultLocationName(): String \ {Db, DbError} =
        Query.table("inventory_locations")
            |> Query.columns("name" :: Nil)
            |> Query.orderByDesc("is_default")
            |> Query.orderByAsc("id")
            |> Query.limit(1)
            |> Query.fetchOneWith(Row.requireString("name"))
            |> Option.getWithDefault("Main Warehouse")

}
