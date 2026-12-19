pub mod Features.Cart.CartStore {
    use Features.Cart.CartStore
    use Shared.Domain.{CartLine, GiftCard, PromoCode}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.JobQueue
    use weft::Weft.Json
    use weft::Weft.Row
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue
    use weft::Weft.ToSql

    ///
    /// High-level persistence store for shopping carts, discounts (code & automatic), and gift cards.
    ///
    pub eff CartStore {
        def countItems(ownerKey: String): Int32
        def getLines(ownerKey: String): List[CartLine]
        def addItem(ownerKey: String, productId: Int64, addQty: Int32): Unit
        def addVariantItem(ownerKey: String, variantId: Int64, productId: Int64, addQty: Int32): Unit
        def addVariantItemWithModifiers(ownerKey: String, variantId: Int64, productId: Int64, addQty: Int32, modSig: String, modSummary: String, modDeltaCents: Int64): Unit
        def setQuantity(ownerKey: String, idOrVariantId: Int64, qty: Int32): Unit
        def removeItem(ownerKey: String, idOrVariantId: Int64): Unit
        def clear(ownerKey: String): Unit
        def mergeGuestIntoUser(guestOwner: String, userOwner: String): Unit

        // Discounts (Promo Codes + Automatic)
        def findPromo(code: String): Option[PromoCode]
        def listActiveAutomaticDiscounts(): List[PromoCode]
        def listAllDiscounts(): List[PromoCode]
        def createDiscount(spec: PromoCode): Unit
        def toggleDiscount(code: String): Option[PromoCode]
        def deleteDiscount(code: String): Bool

        // Gift Cards
        def findGiftCard(code: String): Option[GiftCard]
        def listGiftCards(): List[GiftCard]
        def createGiftCard(code: String, initialCents: Int64, recipientEmail: String, note: String): Int64
        def toggleGiftCard(id: Int64): Bool
    }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - CartStore) + {Db, DbError, JobQueue} =
        run {
            f()
        } with handler CartStore {
            def countItems(owner, k)                  = k(dbCountItems(owner))
            def getLines(owner, k)                    = k(dbGetLines(owner))
            def addItem(owner, pid, qty, k)           = { dbAddProductDefaultVariant(owner, pid, qty); k() }
            def addVariantItem(owner, vid, pid, qty, k) = { dbAddVariantItemWithModifiers(owner, vid, pid, qty, "", "", 0i64); k() }
            def addVariantItemWithModifiers(owner, vid, pid, qty, msig, msum, mdelta, k) = {
                dbAddVariantItemWithModifiers(owner, vid, pid, qty, msig, msum, mdelta); k()
            }
            def setQuantity(owner, idVal, qty, k)     = { dbSetQuantity(owner, idVal, qty); k() }
            def removeItem(owner, idVal, k)           = { dbRemoveItem(owner, idVal); k() }
            def clear(owner, k)                       = { dbClear(owner); k() }
            def mergeGuestIntoUser(g, u, k)           = { dbMergeGuestIntoUser(g, u); k() }

            def findPromo(code, k)                    = k(dbFindPromo(code))
            def listActiveAutomaticDiscounts(k)       = k(dbListActiveAutomaticDiscounts())
            def listAllDiscounts(k)                   = k(dbListAllDiscounts())
            def createDiscount(spec, k)               = { dbCreateDiscount(spec); k() }
            def toggleDiscount(code, k)               = k(dbToggleDiscount(code))
            def deleteDiscount(code, k)               = k(dbDeleteDiscount(code))

            def findGiftCard(code, k)                 = k(dbFindGiftCard(code))
            def listGiftCards(k)                      = k(dbListGiftCards())
            def createGiftCard(c, amt, em, n, k)      = k(dbCreateGiftCard(c, amt, em, n))
            def toggleGiftCard(id, k)                 = k(dbToggleGiftCard(id))
        }

    pub def runPureEmpty(f: Unit -> a \ ef): a \ (ef - CartStore) =
        run {
            f()
        } with handler CartStore {
            def countItems(_, k)                  = k(0)
            def getLines(_, k)                    = k(Nil)
            def addItem(_, _, _, k)               = k()
            def addVariantItem(_, _, _, _, k)     = k()
            def addVariantItemWithModifiers(_, _, _, _, _, _, _, k) = k()
            def setQuantity(_, _, _, k)           = k()
            def removeItem(_, _, k)               = k()
            def clear(_, k)                       = k()
            def mergeGuestIntoUser(_, _, k)       = k()
            def findPromo(_, k)                   = k(None)
            def listActiveAutomaticDiscounts(k)   = k(Nil)
            def listAllDiscounts(k)               = k(Nil)
            def createDiscount(_, k)              = k()
            def toggleDiscount(_, k)              = k(None)
            def deleteDiscount(_, k)              = k(false)
            def findGiftCard(_, k)                = k(None)
            def listGiftCards(k)                  = k(Nil)
            def createGiftCard(_, _, _, _, k)     = k(0i64)
            def toggleGiftCard(_, k)              = k(false)
        }

    ///
    /// 100% pure region-scoped stateful in-memory `CartStore` for zero-DB, zero-IO vertical-slice unit tests.
    ///
    pub def runPure(
        catalogLookup: Int64 -> Option[(Int64, String, String, String, String, Int64, Int32)],
        seedPromos: List[PromoCode],
        seedGiftCards: List[GiftCard],
        f: Unit -> a \ ef
    ): a \ (ef - CartStore) =
        region rc {
            // Map[(ownerKey, variantId, modSig), (lineId, productId, qty, modSummary, modDeltaCents)]
            let itemsRef = Ref.fresh(rc, Map.empty());
            let nextLineId = Ref.fresh(rc, 1i64);
            let promosRef = Ref.fresh(rc, seedPromos);
            let gcsRef = Ref.fresh(rc, seedGiftCards);
            let nextGcId = Ref.fresh(rc, Int32.toInt64(List.length(seedGiftCards)) + 1i64);
            def freshLineId(): Int64 \ {Read[rc], Write[rc]} = { let i = Ref.get(nextLineId); Ref.put(i + 1i64, nextLineId); i };
            def linesFor(owner: String): List[CartLine] \ Read[rc] =
                Map.toList(Ref.get(itemsRef))
                    |> List.filterMap(match ((ok, vid, _), (lid, pid, qty, mSum, mDelta)) ->
                        if (ok != owner or qty <= 0) None
                        else match catalogLookup(vid) {
                            case None => None
                            case Some((_, vTitle, sku, slug, name, baseUnitCents, stock)) =>
                                let unit = baseUnitCents + mDelta;
                                Some({
                                    lineId = lid, variantId = vid, variantTitle = vTitle, productId = pid,
                                    sku = sku, slug = slug, name = name, unitCents = unit,
                                    quantity = qty, stock = stock,
                                    modifiersSummary = mSum, modifierDeltaCents = mDelta,
                                    lineTotalCents = unit * Int32.toInt64(qty)
                                })
                        }
                    )
                    |> List.sortWith((a, b) -> a#lineId <=> b#lineId);
            run {
                f()
            } with handler CartStore {
                def countItems(owner, k) =
                    k(List.foldLeft((acc, l) -> acc + l#quantity, 0, linesFor(owner)))
                def getLines(owner, k) =
                    k(linesFor(owner))
                def addItem(owner, pid, qty, k) = {
                    Ref.transform(m -> {
                        match Map.get((owner, pid, ""), m) {
                            case Some((lid, _, q, ms, md)) => Map.insert((owner, pid, ""), (lid, pid, q + qty, ms, md), m)
                            case None => Map.insert((owner, pid, ""), (freshLineId(), pid, qty, "", 0i64), m)
                        }
                    }, itemsRef);
                    k()
                }
                def addVariantItem(owner, vid, pid, qty, k) = {
                    Ref.transform(m -> {
                        match Map.get((owner, vid, ""), m) {
                            case Some((lid, _, q, ms, md)) => Map.insert((owner, vid, ""), (lid, pid, q + qty, ms, md), m)
                            case None => Map.insert((owner, vid, ""), (freshLineId(), pid, qty, "", 0i64), m)
                        }
                    }, itemsRef);
                    k()
                }
                def addVariantItemWithModifiers(owner, vid, pid, qty, msig, msum, mdelta, k) = {
                    Ref.transform(m -> {
                        match Map.get((owner, vid, msig), m) {
                            case Some((lid, _, q, _, _)) => Map.insert((owner, vid, msig), (lid, pid, q + qty, msum, mdelta), m)
                            case None => Map.insert((owner, vid, msig), (freshLineId(), pid, qty, msum, mdelta), m)
                        }
                    }, itemsRef);
                    k()
                }
                def setQuantity(owner, idVal, qty, k) = {
                    let entries = Map.toList(Ref.get(itemsRef));
                    let matchKeyOpt =
                        match List.find(match ((ok, _, _), (lid, _, _, _, _)) -> ok == owner and lid == idVal, entries) {
                            case Some((key, _)) => Some(key)
                            case None =>
                                List.find(match ((ok, vid, _), _) -> ok == owner and vid == idVal, entries) |> Option.map(fst)
                        };
                    match matchKeyOpt {
                        case None => ()
                        case Some(key) =>
                            if (qty <= 0)
                                Ref.transform(m -> Map.remove(key, m), itemsRef)
                            else
                                Ref.transform(m -> match Map.get(key, m) {
                                    case Some((lid, pid, _, ms, md)) => Map.insert(key, (lid, pid, qty, ms, md), m)
                                    case None => m
                                }, itemsRef)
                    };
                    k()
                }
                def removeItem(owner, idVal, k) = {
                    let entries = Map.toList(Ref.get(itemsRef));
                    let matchKeyOpt =
                        match List.find(match ((ok, _, _), (lid, _, _, _, _)) -> ok == owner and lid == idVal, entries) {
                            case Some((key, _)) => Some(key)
                            case None =>
                                List.find(match ((ok, vid, _), _) -> ok == owner and vid == idVal, entries) |> Option.map(fst)
                        };
                    Option.forEach(key -> Ref.transform(m -> Map.remove(key, m), itemsRef), matchKeyOpt);
                    k()
                }
                def clear(owner, k) = {
                    Ref.transform(m -> Map.filterWithKey((key, _) -> { let (ok, _, _) = key; ok != owner }, m), itemsRef);
                    k()
                }
                def mergeGuestIntoUser(g, u, k) = {
                    if (g != u) {
                        let guestEntries = Map.toList(Ref.get(itemsRef)) |> List.filter(match ((ok, _, _), _) -> ok == g);
                        List.forEach(match ((_, vid, msig), (_, pid, qty, msum, mdelta)) ->
                            Ref.transform(m -> {
                                match Map.get((u, vid, msig), m) {
                                    case Some((lid, _, q, _, _)) => Map.insert((u, vid, msig), (lid, pid, q + qty, msum, mdelta), m)
                                    case None => Map.insert((u, vid, msig), (freshLineId(), pid, qty, msum, mdelta), m)
                                }
                            }, itemsRef)
                        , guestEntries);
                        Ref.transform(m -> Map.filterWithKey((key, _) -> { let (ok, _, _) = key; ok != g }, m), itemsRef)
                    } else ();
                    k()
                }
                def findPromo(code, k) = {
                    let needle = String.toUpperCase(String.trim(code));
                    k(List.find(p -> p#active and String.toUpperCase(p#code) == needle, Ref.get(promosRef)))
                }
                def listActiveAutomaticDiscounts(k) =
                    k(List.filter(p -> p#active and p#automatic, Ref.get(promosRef)))
                def listAllDiscounts(k) =
                    k(Ref.get(promosRef))
                def createDiscount(spec, k) = {
                    Ref.transform(xs -> spec :: xs, promosRef);
                    k()
                }
                def toggleDiscount(code, k) = {
                    let needle = String.toUpperCase(String.trim(code));
                    let found = List.find(p -> String.toUpperCase(p#code) == needle, Ref.get(promosRef));
                    Ref.transform(xs -> List.map(p ->
                        if (String.toUpperCase(p#code) == needle) { active = not p#active | p } else p
                    , xs), promosRef);
                    k(Option.map(p -> { active = not p#active | p }, found))
                }
                def deleteDiscount(code, k) = {
                    let needle = String.toUpperCase(String.trim(code));
                    let before = List.length(Ref.get(promosRef));
                    Ref.transform(xs -> List.filter(p -> String.toUpperCase(p#code) != needle, xs), promosRef);
                    k(List.length(Ref.get(promosRef)) < before)
                }
                def findGiftCard(code, k) = {
                    let needle = String.toUpperCase(String.trim(code));
                    k(List.find(g -> g#active and String.toUpperCase(g#code) == needle, Ref.get(gcsRef)))
                }
                def listGiftCards(k) = k(Ref.get(gcsRef))
                def createGiftCard(code, initC, email, note, k) = {
                    let id = Ref.get(nextGcId);
                    Ref.put(id + 1i64, nextGcId);
                    let gc: GiftCard = {
                        id = id, code = String.toUpperCase(String.trim(code)),
                        initialCents = initC, balanceCents = initC, recipientEmail = email,
                        note = note, active = true, createdAt = "2026-01-01"
                    };
                    Ref.transform(xs -> gc :: xs, gcsRef);
                    k(id)
                }
                def toggleGiftCard(id, k) = {
                    let exists = List.exists(g -> g#id == id, Ref.get(gcsRef));
                    Ref.transform(xs -> List.map(g -> if (g#id == id) { active = not g#active | g } else g, xs), gcsRef);
                    k(exists)
                }
            }
        }

    // --- SQLite Repository Queries ---

    def dbCountItems(ownerKey: String): Int32 \ {Db, DbError} =
        Query.table("cart_items")
            |> Query.columns("COALESCE(SUM(quantity), 0) AS total" :: Nil)
            |> Query.whereEq("owner_key", ownerKey)
            |> Query.fetchOneWith(Row.requireInt("total"))
            |> Option.getWithDefault(0)

    def dbGetLines(ownerKey: String): List[CartLine] \ {Db, DbError} =
        Query.tableAs("cart_items", "c")
            |> Query.columns(
                "c.id AS line_id" :: "c.variant_id" :: "v.title AS variant_title" :: "c.product_id" ::
                "v.sku" :: "p.slug" :: "p.name" :: "v.price_cents" :: "c.quantity" :: "v.stock" ::
                "c.modifiers_summary" :: "c.modifier_delta_cents" :: Nil
            )
            |> Query.innerJoin("product_variants v", "v.id = c.variant_id")
            |> Query.innerJoin("products p", "p.id = c.product_id")
            |> Query.whereEq("c.owner_key", ownerKey)
            |> Query.orderByAsc("c.id")
            |> Query.fetchAllWith(r -> {
                let baseUnit = Row.requireInt64("price_cents", r);
                let modDelta = Row.requireInt64("modifier_delta_cents", r);
                let unit = baseUnit + modDelta;
                let qty = Row.requireInt("quantity", r);
                {
                    lineId             = Row.requireInt64("line_id", r),
                    variantId          = Row.requireInt64("variant_id", r),
                    variantTitle       = Row.requireString("variant_title", r),
                    productId          = Row.requireInt64("product_id", r),
                    sku                = Row.requireString("sku", r),
                    slug               = Row.requireString("slug", r),
                    name               = Row.requireString("name", r),
                    unitCents          = unit,
                    quantity           = qty,
                    stock              = Row.requireInt("stock", r),
                    modifiersSummary   = Row.requireString("modifiers_summary", r),
                    modifierDeltaCents = modDelta,
                    lineTotalCents     = unit * Int32.toInt64(qty)
                }
            })

    def dbAddProductDefaultVariant(ownerKey: String, productId: Int64, addQty: Int32): Unit \ {Db, DbError} = {
        let vidOpt = Query.table("product_variants")
            |> Query.columns("id" :: Nil)
            |> Query.whereEq("product_id", productId)
            |> Query.orderByAsc("position")
            |> Query.orderByAsc("id")
            |> Query.limit(1)
            |> Query.fetchOneWith(Row.requireInt64("id"));
        match vidOpt {
            case Some(vid) => dbAddVariantItemWithModifiers(ownerKey, vid, productId, addQty, "", "", 0i64)
            case None      => ()
        }
    }

    def dbAddVariantItemWithModifiers(
        ownerKey: String, variantId: Int64, productId: Int64, addQty: Int32,
        modSig: String, modSummary: String, modDeltaCents: Int64
    ): Unit \ {Db, DbError} = {
        let _ = Db.execute(
            "INSERT INTO cart_items (owner_key, variant_id, product_id, quantity, modifier_signature, modifiers_summary, modifier_delta_cents) " +
            "VALUES (?, ?, ?, ?, ?, ?, ?) " +
            "ON CONFLICT(owner_key, variant_id, modifier_signature) DO UPDATE SET " +
            "  quantity = quantity + excluded.quantity, modifiers_summary = excluded.modifiers_summary, " +
            "  modifier_delta_cents = excluded.modifier_delta_cents, updated_at = CURRENT_TIMESTAMP",
            SqlValue.text(ownerKey) :: SqlValue.int64(variantId) :: SqlValue.int64(productId) ::
            SqlValue.int(addQty) :: SqlValue.text(modSig) :: SqlValue.text(modSummary) ::
            SqlValue.int64(modDeltaCents) :: Nil
        );
        ()
    }

    def dbSetQuantity(ownerKey: String, idOrVariantId: Int64, qty: Int32): Unit \ {Db, DbError} =
        if (qty <= 0)
            dbRemoveItem(ownerKey, idOrVariantId)
        else {
            let n0 = Update.table("cart_items")
                |> Update.set("quantity", qty)
                |> Update.setRaw("updated_at", "CURRENT_TIMESTAMP")
                |> Update.whereEq("owner_key", ownerKey)
                |> Update.whereEq("id", idOrVariantId)
                |> Update.execute;
            if (n0 == 0) {
                let n1 = Update.table("cart_items")
                    |> Update.set("quantity", qty)
                    |> Update.setRaw("updated_at", "CURRENT_TIMESTAMP")
                    |> Update.whereEq("owner_key", ownerKey)
                    |> Update.whereEq("variant_id", idOrVariantId)
                    |> Update.execute;
                if (n1 == 0) {
                    let _ = Update.table("cart_items")
                        |> Update.set("quantity", qty)
                        |> Update.setRaw("updated_at", "CURRENT_TIMESTAMP")
                        |> Update.whereEq("owner_key", ownerKey)
                        |> Update.whereEq("product_id", idOrVariantId)
                        |> Update.execute;
                    ()
                } else ()
            } else ()
        }

    def dbRemoveItem(ownerKey: String, idOrVariantId: Int64): Unit \ {Db, DbError} = {
        let n0 = Delete.table("cart_items")
            |> Delete.whereEq("owner_key", ownerKey)
            |> Delete.whereEq("id", idOrVariantId)
            |> Delete.execute;
        if (n0 == 0) {
            let n1 = Delete.table("cart_items")
                |> Delete.whereEq("owner_key", ownerKey)
                |> Delete.whereEq("variant_id", idOrVariantId)
                |> Delete.execute;
            if (n1 == 0) {
                let _ = Delete.table("cart_items")
                    |> Delete.whereEq("owner_key", ownerKey)
                    |> Delete.whereEq("product_id", idOrVariantId)
                    |> Delete.execute;
                ()
            } else ()
        } else ()
    }

    def dbClear(ownerKey: String): Unit \ {Db, DbError} = {
        let _ = Delete.table("cart_items")
            |> Delete.whereEq("owner_key", ownerKey)
            |> Delete.execute;
        ()
    }

    def dbMergeGuestIntoUser(guestOwner: String, userOwner: String): Unit \ {Db, DbError} =
        if (guestOwner == userOwner) ()
        else
            Db.transaction(() -> {
                let rows = Query.table("cart_items")
                    |> Query.columns("variant_id" :: "product_id" :: "quantity" :: "modifier_signature" :: "modifiers_summary" :: "modifier_delta_cents" :: Nil)
                    |> Query.whereEq("owner_key", guestOwner)
                    |> Query.fetchAllWith(r -> (
                        Row.requireInt64("variant_id", r),
                        Row.requireInt64("product_id", r),
                        Row.requireInt("quantity", r),
                        Row.requireString("modifier_signature", r),
                        Row.requireString("modifiers_summary", r),
                        Row.requireInt64("modifier_delta_cents", r)
                    ));
                List.forEach(match (vid, pid, qty, msig, msum, mdelta) ->
                    dbAddVariantItemWithModifiers(userOwner, vid, pid, qty, msig, msum, mdelta)
                , rows);
                dbClear(guestOwner)
            })

    // --- Discounts ---

    def promoCols(): List[String] =
        "code" :: "kind" :: "value_cents" :: "percent_off" :: "free_ship" ::
        "min_subtotal_cents" :: "usage_limit" :: "usage_count" :: "expires_at" :: "automatic" :: "active" :: "description" :: Nil

    def decodePromo(r: Row): PromoCode \ DbError = {
        code             = Row.requireString("code", r),
        kind             = Row.requireString("kind", r),
        valueCents       = Row.requireInt64("value_cents", r),
        percentOff       = Row.requireInt("percent_off", r),
        freeShip         = Row.requireBool("free_ship", r),
        minSubtotalCents = Row.requireInt64("min_subtotal_cents", r),
        usageLimit       = Row.optionalInt("usage_limit", r),
        usageCount       = Row.requireInt("usage_count", r),
        expiresAt        = Row.optionalString("expires_at", r),
        automatic        = Row.requireBool("automatic", r),
        active           = Row.requireBool("active", r),
        description      = Row.requireString("description", r)
    }

    def dbFindPromo(code: String): Option[PromoCode] \ {Db, DbError} =
        Query.table("promo_codes")
            |> Query.columns(promoCols())
            |> Query.whereRaw("UPPER(code) = UPPER(?)", ToSql.toSql(String.trim(code)) :: Nil)
            |> Query.whereEq("active", 1)
            |> Query.fetchOneWith(decodePromo)

    def dbListActiveAutomaticDiscounts(): List[PromoCode] \ {Db, DbError} =
        Query.table("promo_codes")
            |> Query.columns(promoCols())
            |> Query.whereEq("automatic", 1)
            |> Query.whereEq("active", 1)
            |> Query.fetchAllWith(decodePromo)

    def dbListAllDiscounts(): List[PromoCode] \ {Db, DbError} =
        Query.table("promo_codes")
            |> Query.columns(promoCols())
            |> Query.orderByAsc("code")
            |> Query.fetchAllWith(decodePromo)

    def dbCreateDiscount(spec: PromoCode): Unit \ {Db, DbError} = {
        let limVal = match spec#usageLimit {
            case Some(n) if n > 0 => SqlValue.int(n)
            case _                => SqlValue.nullVal()
        };
        let expVal = match spec#expiresAt {
            case Some(s) if not String.isEmpty(String.trim(s)) => SqlValue.text(String.trim(s))
            case _ => SqlValue.nullVal()
        };
        let _ = Insert.table("promo_codes")
            |> Insert.set("code", String.toUpperCase(String.trim(spec#code)))
            |> Insert.set("kind", spec#kind)
            |> Insert.set("value_cents", Int64.max(0i64, spec#valueCents))
            |> Insert.set("percent_off", Int32.max(0, spec#percentOff))
            |> Insert.set("free_ship", if (spec#freeShip or spec#kind == "free_shipping") 1 else 0)
            |> Insert.set("min_subtotal_cents", Int64.max(0i64, spec#minSubtotalCents))
            |> Insert.set("usage_limit", limVal)
            |> Insert.set("usage_count", 0)
            |> Insert.set("expires_at", expVal)
            |> Insert.set("automatic", if (spec#automatic) 1 else 0)
            |> Insert.set("active", if (spec#active) 1 else 0)
            |> Insert.set("description", spec#description)
            |> Insert.execute;
        ()
    }

    def dbDeleteDiscount(code: String): Bool \ {Db, DbError} =
        Delete.table("promo_codes")
            |> Delete.whereRaw("UPPER(code) = UPPER(?)", ToSql.toSql(String.trim(code)) :: Nil)
            |> Delete.execute > 0

    def dbToggleDiscount(code: String): Option[PromoCode] \ {Db, DbError} = {
        let existing = Query.table("promo_codes")
            |> Query.columns(promoCols())
            |> Query.whereRaw("UPPER(code) = UPPER(?)", ToSql.toSql(String.trim(code)) :: Nil)
            |> Query.fetchOneWith(decodePromo);
        match existing {
            case None => None
            case Some(p) =>
                let nextActive = not p#active;
                let _ = Update.table("promo_codes")
                    |> Update.set("active", if (nextActive) 1 else 0)
                    |> Update.whereEq("code", p#code)
                    |> Update.execute;
                Some({ active = nextActive | p })
        }
    }

    // --- Gift Cards ---

    def decodeGiftCard(r: Row): GiftCard \ DbError = {
        id             = Row.requireInt64("id", r),
        code           = Row.requireString("code", r),
        initialCents   = Row.requireInt64("initial_cents", r),
        balanceCents   = Row.requireInt64("balance_cents", r),
        recipientEmail = Row.requireString("recipient_email", r),
        note           = Row.requireString("note", r),
        active         = Row.requireInt("active", r) != 0,
        createdAt      = Row.requireString("created_at", r)
    }

    def dbFindGiftCard(code: String): Option[GiftCard] \ {Db, DbError} =
        Query.table("gift_cards")
            |> Query.columns("id" :: "code" :: "initial_cents" :: "balance_cents" :: "recipient_email" :: "note" :: "active" :: "created_at" :: Nil)
            |> Query.whereRaw("UPPER(code) = UPPER(?)", ToSql.toSql(String.trim(code)) :: Nil)
            |> Query.whereEq("active", 1)
            |> Query.fetchOneWith(decodeGiftCard)

    def dbListGiftCards(): List[GiftCard] \ {Db, DbError} =
        Query.table("gift_cards")
            |> Query.columns("id" :: "code" :: "initial_cents" :: "balance_cents" :: "recipient_email" :: "note" :: "active" :: "created_at" :: Nil)
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(decodeGiftCard)

    def dbCreateGiftCard(code: String, initialCents: Int64, recipientEmail: String, note: String): Int64 \ {Db, DbError, JobQueue} = {
        let normCode = String.toUpperCase(String.trim(code));
        let id = Insert.table("gift_cards")
            |> Insert.set("code", normCode)
            |> Insert.set("initial_cents", initialCents)
            |> Insert.set("balance_cents", initialCents)
            |> Insert.set("recipient_email", String.trim(recipientEmail))
            |> Insert.set("note", note)
            |> Insert.set("active", 1)
            |> Insert.insertAndGetId;
        if (not String.isEmpty(String.trim(recipientEmail))) {
            let payload = Json.obj(
                ("email",         Json.str(String.trim(recipientEmail))) ::
                ("code",          Json.str(normCode)) ::
                ("amountDisplay", Json.str(Shared.Money.formatCents(initialCents))) ::
                ("note",          Json.str(note)) ::
                Nil
            );
            let _ = JobQueue.dispatch("giftcard.issued_email", payload);
            ()
        } else ();
        id
    }

    def dbToggleGiftCard(id: Int64): Bool \ {Db, DbError} = {
        let curOpt = Query.table("gift_cards")
            |> Query.columns("active" :: Nil)
            |> Query.whereEq("id", id)
            |> Query.fetchOneWith(Row.requireInt("active"));
        match curOpt {
            case None => false
            case Some(cur) =>
                let nextVal = if (cur != 0) 0 else 1;
                Update.table("gift_cards")
                    |> Update.set("active", nextVal)
                    |> Update.whereEq("id", id)
                    |> Update.execute > 0
        }
    }

}
