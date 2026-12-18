pub mod Features.Checkout.PostPurchaseStore {
    use Features.Checkout.PostPurchaseStore
    use Shared.Domain.{AbandonedCheckout, OrderAttribution, OrderExchange}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Random
    use weft::Weft.Row
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue

    ///
    /// Focused domain effect for Abandoned Checkout Recovery and Return Variant Exchanges.
    ///
    pub eff PostPurchaseStore {
        def saveAbandonedCheckout(userIdOpt: Option[Int64], email: String, itemsJson: String, subtotalCents: Int64, currencyCode: String): AbandonedCheckout
        def listAbandonedCheckouts(): List[AbandonedCheckout]
        def findAbandonedByToken(token: String): Option[AbandonedCheckout]
        def markRecoverySent(id: Int64): Option[AbandonedCheckout]
        def markAbandonedRecovered(tokenOrEmail: String): Unit
        def listOrderExchanges(orderId: Int64): List[OrderExchange]
        def listAllExchanges(): List[OrderExchange]
        def createOrderExchange(returnId: Int64, orderId: Int64, returnedVariantId: Int64, exchangeVariantId: Int64, qty: Int32, priceDiffCents: Int64): OrderExchange

        def saveOrderAttribution(orderId: Int64, utmSource: String, utmMedium: String, utmCampaign: String, landingPath: String, tipCents: Int64, orderTags: String): OrderAttribution
        def getOrderAttribution(orderId: Int64): Option[OrderAttribution]
        def listOrderAttributions(): List[OrderAttribution]
        def addOrderTag(orderId: Int64, tag: String): Option[OrderAttribution]
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - PostPurchaseStore) =
        region rc {
            let abRef = Ref.fresh(rc, (Nil: List[AbandonedCheckout]));
            let exRef = Ref.fresh(rc, (Nil: List[OrderExchange]));
            let attrRef = Ref.fresh(rc, (Nil: List[OrderAttribution]));
            let nextAb = Ref.fresh(rc, 1i64);
            let nextEx = Ref.fresh(rc, 1i64);
            let nextAttr = Ref.fresh(rc, 1i64);

            run {
                f()
            } with handler PostPurchaseStore {
                def saveAbandonedCheckout(uidOpt, email, itemsJson, sub, cur, k) = {
                    let cleanEmail = String.toLowerCase(String.trim(email));
                    match List.find(a -> a#customerEmail == cleanEmail and a#status == "open", Ref.get(abRef)) {
                        case Some(existing) =>
                            let upd = { itemsJson = itemsJson, subtotalCents = sub, currencyCode = cur, userId = uidOpt | existing };
                            Ref.transform(xs -> List.map(x -> if (x#id == existing#id) upd else x, xs), abRef);
                            k(upd)
                        case None =>
                            let id = Ref.get(nextAb);
                            Ref.put(id + 1i64, nextAb);
                            let rec: AbandonedCheckout = {
                                id = id, recoveryToken = "rec-pure-${id}", userId = uidOpt,
                                customerEmail = cleanEmail, itemsJson = itemsJson,
                                subtotalCents = sub, currencyCode = cur, status = "open",
                                recoverySentAt = "", createdAt = "2026-01-01", updatedAt = "2026-01-01"
                            };
                            Ref.transform(xs -> rec :: xs, abRef);
                            k(rec)
                    }
                }
                def listAbandonedCheckouts(k) = k(Ref.get(abRef))
                def findAbandonedByToken(tok, k) = k(List.find(a -> a#recoveryToken == tok, Ref.get(abRef)))
                def markRecoverySent(id, k) = {
                    match List.find(a -> a#id == id, Ref.get(abRef)) {
                        case None => k(None)
                        case Some(a) =>
                            let upd = { recoverySentAt = "2026-01-01T12:00:00Z" | a };
                            Ref.transform(xs -> List.map(x -> if (x#id == id) upd else x, xs), abRef);
                            k(Some(upd))
                    }
                }
                def markAbandonedRecovered(tokOrEmail, k) = {
                    let norm = String.toLowerCase(String.trim(tokOrEmail));
                    Ref.transform(xs -> List.map(a ->
                        if (a#recoveryToken == tokOrEmail or a#customerEmail == norm) { status = "recovered" | a } else a
                    , xs), abRef);
                    k()
                }
                def listOrderExchanges(oid, k) = k(List.filter(e -> e#orderId == oid, Ref.get(exRef)))
                def listAllExchanges(k) = k(Ref.get(exRef))
                def createOrderExchange(rid, oid, rvid, evid, qty, diff, k) = {
                    let id = Ref.get(nextEx);
                    Ref.put(id + 1i64, nextEx);
                    let ex: OrderExchange = {
                        id = id, returnId = rid, orderId = oid, returnedVariantId = rvid,
                        exchangeVariantId = evid, quantity = qty, priceDiffCents = diff,
                        status = "completed", createdAt = "2026-01-01"
                    };
                    Ref.transform(xs -> ex :: xs, exRef);
                    k(ex)
                }
                def saveOrderAttribution(oid, us, um, uc, lp, tip, tags, k) =
                    match List.find(a -> a#orderId == oid, Ref.get(attrRef)) {
                        case Some(ex) =>
                            let upd = { utmSource = us, utmMedium = um, utmCampaign = uc, landingPath = lp, tipCents = tip, orderTags = tags | ex };
                            Ref.transform(xs -> List.map(x -> if (x#id == ex#id) upd else x, xs), attrRef);
                            k(upd)
                        case None =>
                            let id = Ref.get(nextAttr);
                            Ref.put(id + 1i64, nextAttr);
                            let a: OrderAttribution = {
                                id = id, orderId = oid, utmSource = us, utmMedium = um,
                                utmCampaign = uc, landingPath = lp, tipCents = tip,
                                orderTags = tags, createdAt = "2026-01-01"
                            };
                            Ref.transform(xs -> a :: xs, attrRef);
                            k(a)
                    }
                def getOrderAttribution(oid, k) = k(List.find(a -> a#orderId == oid, Ref.get(attrRef)))
                def listOrderAttributions(k) = k(Ref.get(attrRef))
                def addOrderTag(oid, tag, k) = {
                    let cleanTag = String.trim(tag);
                    match List.find(a -> a#orderId == oid, Ref.get(attrRef)) {
                        case Some(ex) =>
                            let nextTags = if (String.isEmpty(ex#orderTags)) cleanTag else if (String.contains({substr = cleanTag}, ex#orderTags)) ex#orderTags else "${ex#orderTags},${cleanTag}";
                            let upd = { orderTags = nextTags | ex };
                            Ref.transform(xs -> List.map(x -> if (x#id == ex#id) upd else x, xs), attrRef);
                            k(Some(upd))
                        case None =>
                            let id = Ref.get(nextAttr);
                            Ref.put(id + 1i64, nextAttr);
                            let a: OrderAttribution = {
                                id = id, orderId = oid, utmSource = "", utmMedium = "",
                                utmCampaign = "", landingPath = "", tipCents = 0i64,
                                orderTags = cleanTag, createdAt = "2026-01-01"
                            };
                            Ref.transform(xs -> a :: xs, attrRef);
                            k(Some(a))
                    }
                }
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - PostPurchaseStore) + {Db, DbError, Random} =
        run {
            f()
        } with handler PostPurchaseStore {
            def saveAbandonedCheckout(u, em, ij, sub, cur, k)   = k(dbSaveAbandoned(u, em, ij, sub, cur))
            def listAbandonedCheckouts(k)                       = k(dbListAbandoned())
            def findAbandonedByToken(tok, k)                    = k(dbFindAbandoned(tok))
            def markRecoverySent(id, k)                         = k(dbMarkRecoverySent(id))
            def markAbandonedRecovered(te, k)                   = { dbMarkRecovered(te); k() }
            def listOrderExchanges(oid, k)                      = k(dbListExchangesForOrder(oid))
            def listAllExchanges(k)                             = k(dbListAllExchanges())
            def createOrderExchange(r, o, rv, ev, q, d, k)      = k(dbCreateExchange(r, o, rv, ev, q, d))
            def saveOrderAttribution(o, us, um, uc, lp, tp, tg, k) = k(dbSaveAttribution(o, us, um, uc, lp, tp, tg))
            def getOrderAttribution(oid, k)                     = k(dbGetAttribution(oid))
            def listOrderAttributions(k)                        = k(dbListAttributions())
            def addOrderTag(oid, tg, k)                         = k(dbAddOrderTag(oid, tg))
        }

    def abFromRow(r: Row): AbandonedCheckout \ DbError = {
        id = Row.requireInt64("id", r),
        recoveryToken = Row.requireString("recovery_token", r),
        userId = Row.optionalInt64("user_id", r),
        customerEmail = Row.requireString("customer_email", r),
        itemsJson = Row.requireString("items_json", r),
        subtotalCents = Row.requireInt64("subtotal_cents", r),
        currencyCode = Row.requireString("currency_code", r),
        status = Row.requireString("status", r),
        recoverySentAt = Row.requireString("recovery_sent_at", r),
        createdAt = Row.requireString("created_at", r),
        updatedAt = Row.requireString("updated_at", r)
    }

    def exFromRow(r: Row): OrderExchange \ DbError = {
        id = Row.requireInt64("id", r),
        returnId = Row.requireInt64("return_id", r),
        orderId = Row.requireInt64("order_id", r),
        returnedVariantId = Row.requireInt64("returned_variant_id", r),
        exchangeVariantId = Row.requireInt64("exchange_variant_id", r),
        quantity = Row.requireInt("quantity", r),
        priceDiffCents = Row.requireInt64("price_diff_cents", r),
        status = Row.requireString("status", r),
        createdAt = Row.requireString("created_at", r)
    }

    def dbSaveAbandoned(uidOpt: Option[Int64], email: String, itemsJson: String, sub: Int64, cur: String): AbandonedCheckout \ {Db, DbError, Random} = {
        let cleanEmail = String.toLowerCase(String.trim(email));
        let existingOpt = Query.table("abandoned_checkouts")
            |> Query.whereEq("customer_email", cleanEmail)
            |> Query.whereEq("status", "open")
            |> Query.orderByDesc("id")
            |> Query.limit(1)
            |> Query.fetchOneWith(abFromRow);
        match existingOpt {
            case Some(ex) =>
                let _ = Update.table("abandoned_checkouts")
                    |> Update.set("items_json", itemsJson)
                    |> Update.set("subtotal_cents", sub)
                    |> Update.set("currency_code", cur)
                    |> Update.whereEq("id", ex#id)
                    |> Update.execute;
                { itemsJson = itemsJson, subtotalCents = sub, currencyCode = cur | ex }
            case None =>
                let tok = "rec-" + Random.tokenHex(12);
                let uidVal = match uidOpt { case Some(u) => SqlValue.int64(u) case None => SqlValue.nullVal() };
                let id = Insert.table("abandoned_checkouts")
                    |> Insert.set("recovery_token", tok)
                    |> Insert.set("user_id", uidVal)
                    |> Insert.set("customer_email", cleanEmail)
                    |> Insert.set("items_json", itemsJson)
                    |> Insert.set("subtotal_cents", sub)
                    |> Insert.set("currency_code", cur)
                    |> Insert.set("status", "open")
                    |> Insert.insertAndGetId;
                {
                    id = id, recoveryToken = tok, userId = uidOpt, customerEmail = cleanEmail,
                    itemsJson = itemsJson, subtotalCents = sub, currencyCode = cur, status = "open",
                    recoverySentAt = "", createdAt = "now", updatedAt = "now"
                }
        }
    }

    def dbListAbandoned(): List[AbandonedCheckout] \ {Db, DbError} =
        Query.table("abandoned_checkouts")
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(abFromRow)

    def dbFindAbandoned(tok: String): Option[AbandonedCheckout] \ {Db, DbError} =
        Query.table("abandoned_checkouts")
            |> Query.whereEq("recovery_token", tok)
            |> Query.fetchOneWith(abFromRow)

    def dbMarkRecoverySent(id: Int64): Option[AbandonedCheckout] \ {Db, DbError} = {
        let _ = Update.table("abandoned_checkouts")
            |> Update.set("recovery_sent_at", "sent")
            |> Update.whereEq("id", id)
            |> Update.execute;
        Query.table("abandoned_checkouts") |> Query.whereEq("id", id) |> Query.fetchOneWith(abFromRow)
    }

    def dbMarkRecovered(tokOrEmail: String): Unit \ {Db, DbError} = {
        let norm = String.toLowerCase(String.trim(tokOrEmail));
        let _ = Db.execute(
            "UPDATE abandoned_checkouts SET status = 'recovered' WHERE recovery_token = ? OR LOWER(customer_email) = ?",
            SqlValue.text(tokOrEmail) :: SqlValue.text(norm) :: Nil
        );
        ()
    }

    def dbListExchangesForOrder(oid: Int64): List[OrderExchange] \ {Db, DbError} =
        Query.table("order_exchanges") |> Query.whereEq("order_id", oid) |> Query.orderByDesc("id") |> Query.fetchAllWith(exFromRow)

    def dbListAllExchanges(): List[OrderExchange] \ {Db, DbError} =
        Query.table("order_exchanges") |> Query.orderByDesc("id") |> Query.fetchAllWith(exFromRow)

    def dbCreateExchange(rid: Int64, oid: Int64, rvid: Int64, evid: Int64, qty: Int32, diff: Int64): OrderExchange \ {Db, DbError} = {
        let id = Insert.table("order_exchanges")
            |> Insert.set("return_id", rid)
            |> Insert.set("order_id", oid)
            |> Insert.set("returned_variant_id", rvid)
            |> Insert.set("exchange_variant_id", evid)
            |> Insert.set("quantity", qty)
            |> Insert.set("price_diff_cents", diff)
            |> Insert.set("status", "completed")
            |> Insert.insertAndGetId;
        {
            id = id, returnId = rid, orderId = oid, returnedVariantId = rvid,
            exchangeVariantId = evid, quantity = qty, priceDiffCents = diff,
            status = "completed", createdAt = "now"
        }
    }

    def attrFromRow(r: Row): OrderAttribution \ DbError = {
        id = Row.requireInt64("id", r),
        orderId = Row.requireInt64("order_id", r),
        utmSource = Row.requireString("utm_source", r),
        utmMedium = Row.requireString("utm_medium", r),
        utmCampaign = Row.requireString("utm_campaign", r),
        landingPath = Row.requireString("landing_path", r),
        tipCents = Row.requireInt64("tip_cents", r),
        orderTags = Row.requireString("order_tags", r),
        createdAt = Row.requireString("created_at", r)
    }

    def dbGetAttribution(oid: Int64): Option[OrderAttribution] \ {Db, DbError} =
        Query.table("order_attributions") |> Query.whereEq("order_id", oid) |> Query.fetchOneWith(attrFromRow)

    def dbListAttributions(): List[OrderAttribution] \ {Db, DbError} =
        Query.table("order_attributions") |> Query.orderByDesc("id") |> Query.fetchAllWith(attrFromRow)

    def dbSaveAttribution(oid: Int64, us: String, um: String, uc: String, lp: String, tip: Int64, tags: String): OrderAttribution \ {Db, DbError} =
        match dbGetAttribution(oid) {
            case Some(ex) =>
                let _ = Update.table("order_attributions")
                    |> Update.set("utm_source", us)
                    |> Update.set("utm_medium", um)
                    |> Update.set("utm_campaign", uc)
                    |> Update.set("landing_path", lp)
                    |> Update.set("tip_cents", tip)
                    |> Update.set("order_tags", tags)
                    |> Update.whereEq("id", ex#id)
                    |> Update.execute;
                { utmSource = us, utmMedium = um, utmCampaign = uc, landingPath = lp, tipCents = tip, orderTags = tags | ex }
            case None =>
                let id = Insert.table("order_attributions")
                    |> Insert.set("order_id", oid)
                    |> Insert.set("utm_source", us)
                    |> Insert.set("utm_medium", um)
                    |> Insert.set("utm_campaign", uc)
                    |> Insert.set("landing_path", lp)
                    |> Insert.set("tip_cents", tip)
                    |> Insert.set("order_tags", tags)
                    |> Insert.insertAndGetId;
                { id = id, orderId = oid, utmSource = us, utmMedium = um, utmCampaign = uc, landingPath = lp, tipCents = tip, orderTags = tags, createdAt = "now" }
        }

    def dbAddOrderTag(oid: Int64, tag: String): Option[OrderAttribution] \ {Db, DbError} = {
        let cleanTag = String.trim(tag);
        match dbGetAttribution(oid) {
            case Some(ex) =>
                let nextTags = if (String.isEmpty(ex#orderTags)) cleanTag else if (String.contains({substr = cleanTag}, ex#orderTags)) ex#orderTags else "${ex#orderTags},${cleanTag}";
                let _ = Update.table("order_attributions")
                    |> Update.set("order_tags", nextTags)
                    |> Update.whereEq("id", ex#id)
                    |> Update.execute;
                Some({ orderTags = nextTags | ex })
            case None =>
                Some(dbSaveAttribution(oid, "", "", "", "", 0i64, cleanTag))
        }
    }
}
