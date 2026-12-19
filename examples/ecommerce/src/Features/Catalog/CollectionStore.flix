pub mod Features.Catalog.CollectionStore {
    use Features.Catalog.CatalogStore
    use Features.Catalog.CollectionStore
    use Shared.Domain.{Collection, NewCollection, Product}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Col
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Table
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue
    use weft::Weft.ToSql

    ///
    /// Focused domain effect for manual & automated/smart merchandising collections.
    ///
    pub eff CollectionStore {
        def listCollections(): List[Collection]
        def findCollectionById(cid: Int64): Option[Collection]
        def findCollectionByHandle(handle: String): Option[Collection]
        def listProductsInCollection(col: Collection): List[Product]
        def createCollection(spec: NewCollection): Int64
        def updateCollection(cid: Int64, title: String, description: String, ruleField: Option[String], ruleValue: Option[String]): Bool
        def addProductToCollection(collectionId: Int64, productId: Int64): Unit
        def removeProductFromCollection(collectionId: Int64, productId: Int64): Unit
    }

    pub def runPure(
        seedCollections: List[Collection],
        f: Unit -> a \ ef
    ): a \ (ef - CollectionStore) + CatalogStore =
        region rc {
            let colsRef = Ref.fresh(rc, seedCollections);
            let colLinksRef = Ref.fresh(rc, Set.empty());
            let nextColId = Ref.fresh(rc, 50i64);

            def colProducts(c: Collection): List[Product] \ {Read[rc], CatalogStore} = {
                let active = CatalogStore.listAllProducts() |> List.filter(p -> p#status == "active");
                if (c#collectionType == "smart") {
                    match (c#ruleField, c#ruleValue) {
                        case (Some("tag"), Some(tv)) =>
                            List.filter(p -> String.contains({substr = String.toLowerCase(tv)}, String.toLowerCase(p#tags)), active)
                        case (Some("category"), Some(cv)) =>
                            List.filter(p -> p#category == cv, active)
                        case (Some("on_sale"), _) =>
                            List.filter(p -> not Option.isEmpty(p#compareAtPriceCents), active)
                        case (Some("price_under"), Some(ms)) =>
                            let lim = Int64.fromString(ms) |> Option.getWithDefault(5000i64);
                            List.filter(p -> p#priceCents < lim, active)
                        case _ => active
                    }
                } else {
                    let links = Ref.get(colLinksRef);
                    List.filter(p -> Set.memberOf((c#id, p#id), links), active)
                }
            };

            run {
                f()
            } with handler CollectionStore {
                def listCollections(k) =
                    k(List.map(c -> { productCount = List.length(colProducts(c)) | c }, Ref.get(colsRef)))
                def findCollectionById(cid, k) =
                    k(List.find(c -> c#id == cid, Ref.get(colsRef)) |> Option.map(c -> { productCount = List.length(colProducts(c)) | c }))
                def findCollectionByHandle(h, k) =
                    k(List.find(c -> c#handle == h, Ref.get(colsRef)) |> Option.map(c -> { productCount = List.length(colProducts(c)) | c }))
                def listProductsInCollection(col, k) = k(colProducts(col))
                def createCollection(spec, k) = {
                    let id = Ref.get(nextColId);
                    Ref.put(id + 1i64, nextColId);
                    let col: Collection = {
                        id = id, handle = spec#handle, title = spec#title, description = spec#description,
                        collectionType = spec#collectionType, ruleField = spec#ruleField, ruleValue = spec#ruleValue,
                        productCount = 0
                    };
                    Ref.transform(xs -> List.append(xs, col :: Nil), colsRef);
                    k(id)
                }
                def updateCollection(cid, title, desc, rf, rv, k) = {
                    let exists = List.exists(c -> c#id == cid, Ref.get(colsRef));
                    Ref.transform(xs -> List.map(c ->
                        if (c#id == cid) { title = title, description = desc, ruleField = rf, ruleValue = rv | c } else c
                    , xs), colsRef);
                    k(exists)
                }
                def addProductToCollection(cid, pid, k) = {
                    Ref.transform(s -> Set.insert((cid, pid), s), colLinksRef);
                    k()
                }
                def removeProductFromCollection(cid, pid, k) = {
                    Ref.transform(s -> Set.remove((cid, pid), s), colLinksRef);
                    k()
                }
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - CollectionStore) + {Db, DbError} =
        run {
            f()
        } with handler CollectionStore {
            def listCollections(k)                      = k(dbListCollections())
            def findCollectionById(cid, k)              = k(dbFindCollectionById(cid))
            def findCollectionByHandle(h, k)            = k(dbFindCollectionByHandle(h))
            def listProductsInCollection(col, k)        = k(dbListProductsInCollection(col))
            def createCollection(spec, k)               = k(dbCreateCollection(spec))
            def updateCollection(cid, t, d, rf, rv, k)  = k(dbUpdateCollection(cid, t, d, rf, rv))
            def addProductToCollection(cid, pid, k)     = { dbAddProductToCollection(cid, pid); k() }
            def removeProductFromCollection(cid, pid, k) = { dbRemoveProductFromCollection(cid, pid); k() }
        }

    def decodeCollectionBase(r: Row): Collection \ DbError = {
        id             = Row.requireInt64("id", r),
        handle         = Row.requireString("handle", r),
        title          = Row.requireString("title", r),
        description    = Row.requireString("description", r),
        collectionType = Row.requireString("collection_type", r),
        ruleField      = Row.optionalString("rule_field", r),
        ruleValue      = Row.optionalString("rule_value", r),
        productCount   = 0
    }

    def dbListCollections(): List[Collection] \ {Db, DbError} = {
        let base = Query.table("collections")
            |> Query.columns("id" :: "handle" :: "title" :: "description" :: "collection_type" :: "rule_field" :: "rule_value" :: Nil)
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(decodeCollectionBase);
        List.map(c -> { productCount = List.length(dbListProductsInCollection(c)) | c }, base)
    }

    def dbFindCollectionById(cid: Int64): Option[Collection] \ {Db, DbError} =
        Query.table("collections")
            |> Query.columns("id" :: "handle" :: "title" :: "description" :: "collection_type" :: "rule_field" :: "rule_value" :: Nil)
            |> Query.whereEq("id", cid)
            |> Query.fetchOneWith(decodeCollectionBase)
            |> Option.map(c -> { productCount = List.length(dbListProductsInCollection(c)) | c })

    def dbFindCollectionByHandle(handle: String): Option[Collection] \ {Db, DbError} =
        Query.table("collections")
            |> Query.columns("id" :: "handle" :: "title" :: "description" :: "collection_type" :: "rule_field" :: "rule_value" :: Nil)
            |> Query.whereEq("handle", handle)
            |> Query.fetchOneWith(decodeCollectionBase)
            |> Option.map(c -> { productCount = List.length(dbListProductsInCollection(c)) | c })

    def dbListProductsInCollection(col: Collection): List[Product] \ {Db, DbError} = {
        let tbl = CatalogStore.productsTable();
        if (col#collectionType == "smart") {
            let base = Table.read(tbl) |> Query.whereEq("status", "active");
            let q = match (col#ruleField, col#ruleValue) {
                case (Some("tag"), Some(tagVal)) => base |> Query.filter(Col.like(Col.text("tags"), "%${tagVal}%"))
                case (Some("category"), Some(catVal)) => base |> Query.whereEq("category", catVal)
                case (Some("on_sale"), _) => base |> Query.whereNotNull("compare_at_price_cents")
                case (Some("price_under"), Some(maxStr)) =>
                    let maxCents = Int64.fromString(maxStr) |> Option.getWithDefault(5000i64);
                    base |> Query.whereLt("price_cents", maxCents)
                case _ => base
            };
            q |> Query.orderByAsc("id") |> Table.fetchAll(tbl)
        } else {
            Query.table("products")
                |> Query.columns(CatalogStore.productColumns())
                |> Query.whereEq("status", "active")
                |> Query.whereRaw("id IN (SELECT product_id FROM collection_products WHERE collection_id = ?)", ToSql.toSql(col#id) :: Nil)
                |> Query.orderByAsc("id")
                |> Query.fetchAllWith(CatalogStore.decodeProduct)
        }
    }

    def dbCreateCollection(spec: NewCollection): Int64 \ {Db, DbError} = {
        let rfVal = match spec#ruleField {
            case Some(s) if not String.isEmpty(String.trim(s)) => SqlValue.text(s)
            case _ => SqlValue.nullVal()
        };
        let rvVal = match spec#ruleValue {
            case Some(s) if not String.isEmpty(String.trim(s)) => SqlValue.text(s)
            case _ => SqlValue.nullVal()
        };
        Insert.table("collections")
            |> Insert.set("handle", spec#handle)
            |> Insert.set("title", spec#title)
            |> Insert.set("description", spec#description)
            |> Insert.set("collection_type", spec#collectionType)
            |> Insert.set("rule_field", rfVal)
            |> Insert.set("rule_value", rvVal)
            |> Insert.insertAndGetId
    }

    def dbUpdateCollection(cid: Int64, title: String, desc: String, rf: Option[String], rv: Option[String]): Bool \ {Db, DbError} = {
        let rfVal = match rf {
            case Some(s) if not String.isEmpty(String.trim(s)) => SqlValue.text(s)
            case _ => SqlValue.nullVal()
        };
        let rvVal = match rv {
            case Some(s) if not String.isEmpty(String.trim(s)) => SqlValue.text(s)
            case _ => SqlValue.nullVal()
        };
        Update.table("collections")
            |> Update.set("title", title)
            |> Update.set("description", desc)
            |> Update.set("rule_field", rfVal)
            |> Update.set("rule_value", rvVal)
            |> Update.whereEq("id", cid)
            |> Update.execute > 0
    }

    def dbAddProductToCollection(collectionId: Int64, productId: Int64): Unit \ {Db, DbError} = {
        let _ = Insert.batch("collection_products", "collection_id" :: "product_id" :: Nil)
            |> Insert.addRow(ToSql.toSql(collectionId) :: ToSql.toSql(productId) :: Nil)
            |> Insert.onConflictDoNothing("collection_id" :: "product_id" :: Nil)
            |> Insert.execute;
        ()
    }

    def dbRemoveProductFromCollection(collectionId: Int64, productId: Int64): Unit \ {Db, DbError} = {
        let _ = Delete.table("collection_products")
            |> Delete.whereEq("collection_id", collectionId)
            |> Delete.whereEq("product_id", productId)
            |> Delete.execute;
        ()
    }

}
