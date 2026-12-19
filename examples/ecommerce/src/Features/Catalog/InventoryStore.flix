pub mod Features.Catalog.InventoryStore {
    use Features.Catalog.InventoryStore
    use Shared.Domain.{
        InventoryAdjustment, InventoryLocation, NewVariant, ProductVariant, UpdateVariantInput
    }
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.DbError.Kind
    use weft::Weft.PubSub
    use weft::Weft.Row
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue

    ///
    /// Focused domain effect for product variants, multi-location warehouses, and inventory audit ledger.
    ///
    pub eff InventoryStore {
        def listVariants(pid: Int64): List[ProductVariant]
        def listAllVariants(): List[ProductVariant]
        def findVariantById(vid: Int64): Option[ProductVariant]
        def findDefaultVariant(pid: Int64): Option[ProductVariant]
        def createVariant(spec: NewVariant): Int64
        def updateVariant(vid: Int64, input: UpdateVariantInput): Option[ProductVariant]
        def deleteVariant(vid: Int64): Bool
        def adjustVariantStock(vid: Int64, delta: Int32, reason: String, locationName: String, note: String): Option[ProductVariant]
        def setVariantStock(vid: Int64, newStock: Int32, reason: String, locationName: String, note: String): Option[ProductVariant]
        def listLocations(): List[InventoryLocation]
        def createLocation(name: String, city: String, country: String): Int64
        def listRecentAdjustments(limit: Int32): List[InventoryAdjustment]
    }

    pub def runPure(seedVariants: List[ProductVariant], f: Unit -> a \ ef): a \ (ef - InventoryStore) =
        region rc {
            let varsRef = Ref.fresh(rc, seedVariants);
            let locsRef = Ref.fresh(rc,
                { id = 1i64, name = "San Francisco Hub", city = "San Francisco, CA", country = "United States", isDefault = true } ::
                { id = 2i64, name = "Berlin Logistics", city = "Berlin", country = "Germany", isDefault = false } ::
                Nil
            );
            let adjsRef = Ref.fresh(rc, Nil);
            let nextVarId = Ref.fresh(rc, 200i64);
            let nextLocId = Ref.fresh(rc, 10i64);
            let nextAdjId = Ref.fresh(rc, 1i64);
            run {
                f()
            } with handler InventoryStore {
                def listVariants(pid, k) = k(List.filter(v -> v#productId == pid, Ref.get(varsRef)))
                def listAllVariants(k)   = k(Ref.get(varsRef))
                def findVariantById(vid, k) = k(List.find(v -> v#id == vid, Ref.get(varsRef)))
                def findDefaultVariant(pid, k) = k(List.find(v -> v#productId == pid, Ref.get(varsRef)))
                def createVariant(spec, k) = {
                    let vid = Ref.get(nextVarId);
                    Ref.put(vid + 1i64, nextVarId);
                    let pos = List.count(v -> v#productId == spec#productId, Ref.get(varsRef)) + 1;
                    let v: ProductVariant = {
                        id = vid, productId = spec#productId, title = spec#title, sku = spec#sku,
                        option1 = spec#option1, option2 = spec#option2, priceCents = spec#priceCents,
                        compareAtPriceCents = spec#compareAtPriceCents, costCents = spec#costCents,
                        stock = Int32.max(0, spec#stock), committed = 0,
                        trackInventory = spec#trackInventory, weightGrams = spec#weightGrams, position = pos
                    };
                    Ref.transform(xs -> List.append(xs, v :: Nil), varsRef);
                    k(vid)
                }
                def updateVariant(vid, inp, k) = {
                    match List.find(v -> v#id == vid, Ref.get(varsRef)) {
                        case None => k(None)
                        case Some(old) =>
                            let upd: ProductVariant = {
                                title = inp#title, sku = inp#sku, priceCents = inp#priceCents,
                                compareAtPriceCents = inp#compareAtPriceCents, costCents = inp#costCents,
                                stock = Int32.max(0, inp#stock), trackInventory = inp#trackInventory,
                                weightGrams = inp#weightGrams | old
                            };
                            Ref.transform(vs -> List.map(v -> if (v#id == vid) upd else v, vs), varsRef);
                            k(Some(upd))
                    }
                }
                def deleteVariant(vid, k) = {
                    match List.find(v -> v#id == vid, Ref.get(varsRef)) {
                        case None => k(false)
                        case Some(target) =>
                            let siblings = List.count(v -> v#productId == target#productId, Ref.get(varsRef));
                            if (siblings <= 1) k(false)
                            else {
                                Ref.transform(vs -> List.filter(v -> v#id != vid, vs), varsRef);
                                k(true)
                            }
                    }
                }
                def adjustVariantStock(vid, delta, reason, loc, note, k) = {
                    match List.find(v -> v#id == vid, Ref.get(varsRef)) {
                        case None => k(None)
                        case Some(v) =>
                            let nextQty = Int32.max(0, v#stock + delta);
                            let upd = { stock = nextQty | v };
                            Ref.transform(vs -> List.map(x -> if (x#id == vid) upd else x, vs), varsRef);
                            let aid = Ref.get(nextAdjId);
                            Ref.put(aid + 1i64, nextAdjId);
                            let adj: InventoryAdjustment = {
                                id = aid, variantId = vid, productName = v#title, variantTitle = v#title,
                                sku = v#sku, locationName = loc, delta = delta, newQty = nextQty,
                                reason = reason, note = note, createdAt = "2026-01-01"
                            };
                            Ref.transform(xs -> adj :: xs, adjsRef);
                            k(Some(upd))
                    }
                }
                def setVariantStock(vid, newStock, reason, loc, note, k) = {
                    match List.find(v -> v#id == vid, Ref.get(varsRef)) {
                        case None => k(None)
                        case Some(v) =>
                            let clamped = Int32.max(0, newStock);
                            let upd = { stock = clamped | v };
                            Ref.transform(vs -> List.map(x -> if (x#id == vid) upd else x, vs), varsRef);
                            let aid = Ref.get(nextAdjId);
                            Ref.put(aid + 1i64, nextAdjId);
                            let adj: InventoryAdjustment = {
                                id = aid, variantId = vid, productName = v#title, variantTitle = v#title,
                                sku = v#sku, locationName = loc, delta = clamped - v#stock, newQty = clamped,
                                reason = reason, note = note, createdAt = "2026-01-01"
                            };
                            Ref.transform(xs -> adj :: xs, adjsRef);
                            k(Some(upd))
                    }
                }
                def listLocations(k) = k(Ref.get(locsRef))
                def createLocation(name, city, country, k) = {
                    let id = Ref.get(nextLocId);
                    Ref.put(id + 1i64, nextLocId);
                    let loc: InventoryLocation = { id = id, name = name, city = city, country = country, isDefault = false };
                    Ref.transform(xs -> List.append(xs, loc :: Nil), locsRef);
                    k(id)
                }
                def listRecentAdjustments(lim, k) = k(List.take(lim, Ref.get(adjsRef)))
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - InventoryStore) + {Db, DbError, PubSub} =
        run {
            f()
        } with handler InventoryStore {
            def listVariants(pid, k)                = k(dbListVariants(pid))
            def listAllVariants(k)                  = k(dbListAllVariants())
            def findVariantById(vid, k)             = k(dbFindVariantById(vid))
            def findDefaultVariant(pid, k)          = k(dbFindDefaultVariant(pid))
            def createVariant(spec, k)              = k(dbCreateVariant(spec))
            def updateVariant(vid, inp, k)          = k(dbUpdateVariant(vid, inp))
            def deleteVariant(vid, k)               = k(dbDeleteVariant(vid))
            def adjustVariantStock(v, d, r, l, n, k) = k(dbAdjustVariantStock(v, d, r, l, n))
            def setVariantStock(v, s, r, l, n, k)   = k(dbSetVariantStock(v, s, r, l, n))
            def listLocations(k)                    = k(dbListLocations())
            def createLocation(n, c, co, k)         = k(dbCreateLocation(n, c, co))
            def listRecentAdjustments(lim, k)       = k(dbListRecentAdjustments(lim))
        }

    def variantCols(): List[String] =
        "id" :: "product_id" :: "title" :: "sku" :: "option1" :: "option2" ::
        "price_cents" :: "compare_at_price_cents" :: "cost_cents" ::
        "stock" :: "committed" :: "track_inventory" :: "weight_grams" :: "position" :: Nil

    def decodeVariant(r: Row): ProductVariant \ DbError = {
        let res = region rc {
            let errRef = Ref.fresh(rc, None);
            let reqS = col -> match Row.getString(col, r) {
                case Some(v) => v
                case None    => { Ref.put(Some("Expected String in column '${col}'"), errRef); "" }
            };
            let reqI = col -> match Row.getInt(col, r) {
                case Some(v) => v
                case None    => { Ref.put(Some("Expected Int32 in column '${col}'"), errRef); 0 }
            };
            let reqI64 = col -> match Row.getInt64(col, r) {
                case Some(v) => v
                case None    => { Ref.put(Some("Expected Int64 in column '${col}'"), errRef); 0i64 }
            };
            let optI64 = col -> if (Row.isNull(col, r)) None else match Row.getInt64(col, r) {
                case Some(v) => Some(v)
                case None    => { Ref.put(Some("Expected nullable Int64 in column '${col}'"), errRef); None }
            };
            let v = {
                id                  = reqI64("id"),
                productId           = reqI64("product_id"),
                title               = reqS("title"),
                sku                 = reqS("sku"),
                option1             = reqS("option1"),
                option2             = reqS("option2"),
                priceCents          = reqI64("price_cents"),
                compareAtPriceCents = optI64("compare_at_price_cents"),
                costCents           = reqI64("cost_cents"),
                stock               = reqI("stock"),
                committed           = reqI("committed"),
                trackInventory      = reqI("track_inventory") != 0,
                weightGrams         = reqI("weight_grams"),
                position            = reqI("position")
            };
            match Ref.get(errRef) {
                case Some(msg) => Err(msg)
                case None      => Ok(v)
            }
        };
        match res {
            case Ok(v)    => v
            case Err(msg) => DbError.raise(Kind.ColumnDecodeError, msg)
        }
    }

    def dbListVariants(pid: Int64): List[ProductVariant] \ {Db, DbError} =
        Query.table("product_variants")
            |> Query.columns(variantCols())
            |> Query.whereEq("product_id", pid)
            |> Query.orderByAsc("position")
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(decodeVariant)

    def dbListAllVariants(): List[ProductVariant] \ {Db, DbError} =
        Query.table("product_variants")
            |> Query.columns(variantCols())
            |> Query.orderByAsc("product_id")
            |> Query.orderByAsc("position")
            |> Query.fetchAllWith(decodeVariant)

    def dbFindVariantById(vid: Int64): Option[ProductVariant] \ {Db, DbError} =
        Query.table("product_variants") |> Query.columns(variantCols()) |> Query.whereEq("id", vid) |> Query.fetchOneWith(decodeVariant)

    def dbFindDefaultVariant(pid: Int64): Option[ProductVariant] \ {Db, DbError} =
        Query.table("product_variants")
            |> Query.columns(variantCols())
            |> Query.whereEq("product_id", pid)
            |> Query.orderByAsc("position")
            |> Query.orderByAsc("id")
            |> Query.limit(1)
            |> Query.fetchOneWith(decodeVariant)

    def dbCreateVariant(spec: NewVariant): Int64 \ {Db, DbError} = {
        let cmpVal = match spec#compareAtPriceCents {
            case Some(c) => SqlValue.int64(c)
            case None    => SqlValue.nullVal()
        };
        let nextPos = Query.table("product_variants") |> Query.whereEq("product_id", spec#productId) |> Query.count |> Int64.clampToInt32(min = 0, max = 999);
        let vid = Insert.table("product_variants")
            |> Insert.set("product_id", spec#productId)
            |> Insert.set("title", spec#title)
            |> Insert.set("sku", spec#sku)
            |> Insert.set("option1", spec#option1)
            |> Insert.set("option2", spec#option2)
            |> Insert.set("price_cents", spec#priceCents)
            |> Insert.set("compare_at_price_cents", cmpVal)
            |> Insert.set("cost_cents", Int64.max(0i64, spec#costCents))
            |> Insert.set("stock", Int32.max(0, spec#stock))
            |> Insert.set("committed", 0)
            |> Insert.set("track_inventory", if (spec#trackInventory) 1 else 0)
            |> Insert.set("weight_grams", Int32.max(1, spec#weightGrams))
            |> Insert.set("position", nextPos + 1)
            |> Insert.insertAndGetId;
        let _ = Insert.table("inventory_adjustments")
            |> Insert.set("variant_id", vid)
            |> Insert.set("location_name", dbDefaultLocationName())
            |> Insert.set("delta", Int32.max(0, spec#stock))
            |> Insert.set("new_qty", Int32.max(0, spec#stock))
            |> Insert.set("reason", "restock")
            |> Insert.set("note", "New variant added")
            |> Insert.execute;
        vid
    }

    def dbUpdateVariant(vid: Int64, inp: UpdateVariantInput): Option[ProductVariant] \ {Db, DbError} = {
        let cmpVal = match inp#compareAtPriceCents {
            case Some(c) => SqlValue.int64(c)
            case None    => SqlValue.nullVal()
        };
        let n = Update.table("product_variants")
            |> Update.set("title", inp#title)
            |> Update.set("sku", inp#sku)
            |> Update.set("price_cents", inp#priceCents)
            |> Update.set("compare_at_price_cents", cmpVal)
            |> Update.set("cost_cents", Int64.max(0i64, inp#costCents))
            |> Update.set("stock", Int32.max(0, inp#stock))
            |> Update.set("track_inventory", if (inp#trackInventory) 1 else 0)
            |> Update.set("weight_grams", Int32.max(1, inp#weightGrams))
            |> Update.whereEq("id", vid)
            |> Update.execute;
        if (n > 0) {
            let vOpt = dbFindVariantById(vid);
            Option.forEach(v -> syncProductDefaultStock(v#productId), vOpt);
            vOpt
        } else None
    }

    def dbDeleteVariant(vid: Int64): Bool \ {Db, DbError} =
        match dbFindVariantById(vid) {
            case None => false
            case Some(v) =>
                let cnt = Query.table("product_variants") |> Query.whereEq("product_id", v#productId) |> Query.count;
                if (cnt <= 1i64) false
                else {
                    let ok = Delete.table("product_variants") |> Delete.whereEq("id", vid) |> Delete.execute > 0;
                    if (ok) syncProductDefaultStock(v#productId) else ();
                    ok
                }
        }

    def syncProductDefaultStock(pid: Int64): Unit \ {Db, DbError} =
        match dbFindDefaultVariant(pid) {
            case Some(defV) =>
                let _ = Update.table("products") |> Update.set("stock", defV#stock) |> Update.whereEq("id", pid) |> Update.execute;
                ()
            case None => ()
        }

    def dbDefaultLocationName(): String \ {Db, DbError} =
        Query.table("inventory_locations")
            |> Query.columns("name" :: Nil)
            |> Query.orderByDesc("is_default")
            |> Query.orderByAsc("id")
            |> Query.limit(1)
            |> Query.fetchOneWith(Row.requireString("name"))
            |> Option.getWithDefault("Main Warehouse")

    def dbAdjustVariantStock(vid: Int64, delta: Int32, reason: String, locationName: String, note: String): Option[ProductVariant] \ {Db, DbError, PubSub} =
        match dbFindVariantById(vid) {
            case None => None
            case Some(v) => dbSetVariantStock(vid, Int32.max(0, v#stock + delta), reason, locationName, note)
        }

    def dbSetVariantStock(vid: Int64, newStock: Int32, reason: String, locationName: String, note: String): Option[ProductVariant] \ {Db, DbError, PubSub} = {
        let clamped = Int32.max(0, newStock);
        let loc = if (String.isEmpty(String.trim(locationName))) dbDefaultLocationName() else String.trim(locationName);
        let res = Db.transaction(() -> {
            match dbFindVariantById(vid) {
                case None => None
                case Some(v) =>
                    let delta = clamped - v#stock;
                    let _ = Update.table("product_variants") |> Update.set("stock", clamped) |> Update.whereEq("id", vid) |> Update.execute;
                    let _ = Insert.table("inventory_adjustments")
                        |> Insert.set("variant_id", vid)
                        |> Insert.set("location_name", loc)
                        |> Insert.set("delta", delta)
                        |> Insert.set("new_qty", clamped)
                        |> Insert.set("reason", reason)
                        |> Insert.set("note", note)
                        |> Insert.execute;
                    syncProductDefaultStock(v#productId);
                    Some({ stock = clamped | v })
            }
        });
        Option.forEach(v -> { let _ = PubSub.publish("inventory.events", "variant.stock:${v#sku}:${v#stock}"); () }, res);
        res
    }

    def dbListLocations(): List[InventoryLocation] \ {Db, DbError} =
        Query.table("inventory_locations")
            |> Query.columns("id" :: "name" :: "city" :: "country" :: "is_default" :: Nil)
            |> Query.orderByDesc("is_default")
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(r -> {
                id        = Row.requireInt64("id", r),
                name      = Row.requireString("name", r),
                city      = Row.requireString("city", r),
                country   = Row.requireString("country", r),
                isDefault = Row.requireInt("is_default", r) != 0
            })

    def dbCreateLocation(name: String, city: String, country: String): Int64 \ {Db, DbError} = {
        let existing = Query.table("inventory_locations") |> Query.count;
        Insert.table("inventory_locations")
            |> Insert.set("name", String.trim(name))
            |> Insert.set("city", String.trim(city))
            |> Insert.set("country", String.trim(country))
            |> Insert.set("is_default", if (existing == 0i64) 1 else 0)
            |> Insert.insertAndGetId
    }

    def dbListRecentAdjustments(limit: Int32): List[InventoryAdjustment] \ {Db, DbError} =
        Query.tableAs("inventory_adjustments", "a")
            |> Query.columns(
                "a.id" :: "a.variant_id" :: "p.name AS product_name" :: "v.title AS variant_title" ::
                "v.sku" :: "a.location_name" :: "a.delta" :: "a.new_qty" :: "a.reason" :: "a.note" :: "a.created_at" :: Nil
            )
            |> Query.innerJoin("product_variants v", "v.id = a.variant_id")
            |> Query.innerJoin("products p", "p.id = v.product_id")
            |> Query.orderByDesc("a.id")
            |> Query.limit(Int32.max(1, limit))
            |> Query.fetchAllWith(r -> {
                id           = Row.requireInt64("id", r),
                variantId    = Row.requireInt64("variant_id", r),
                productName  = Row.requireString("product_name", r),
                variantTitle = Row.requireString("variant_title", r),
                sku          = Row.requireString("sku", r),
                locationName = Row.requireString("location_name", r),
                delta        = Row.requireInt("delta", r),
                newQty       = Row.requireInt("new_qty", r),
                reason       = Row.requireString("reason", r),
                note         = Row.requireString("note", r),
                createdAt    = Row.requireString("created_at", r)
            })

}
