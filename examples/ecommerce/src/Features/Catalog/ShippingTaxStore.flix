pub mod Features.Catalog.ShippingTaxStore {
    use Features.Catalog.ShippingTaxStore
    use Shared.Domain
    use Shared.Domain.{ShippingRate, TaxRule}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue

    ///
    /// Focused domain effect for configurable shipping methods/thresholds and regional tax rules.
    ///
    pub eff ShippingTaxStore {
        def listShippingRates(activeOnly: Bool): List[ShippingRate]
        def saveShippingRate(code: String, name: String, description: String, priceCents: Int64, freeOverCents: Option[Int64], active: Bool): Int64
        def deleteShippingRate(id: Int64): Bool
        def listTaxRules(activeOnly: Bool): List[TaxRule]
        def saveTaxRule(country: String, stateRegion: String, name: String, rateBps: Int64, active: Bool): Int64
        def deleteTaxRule(id: Int64): Bool
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - ShippingTaxStore) =
        region rc {
            let shipsRef = Ref.fresh(rc, Domain.defaultShippingRates(7500i64));
            let taxesRef = Ref.fresh(rc, Domain.defaultTaxRules());
            let nextShipId = Ref.fresh(rc, 20i64);
            let nextTaxId = Ref.fresh(rc, 20i64);
            run {
                f()
            } with handler ShippingTaxStore {
                def listShippingRates(activeOnly, k) = {
                    let all = Ref.get(shipsRef);
                    k(if (activeOnly) List.filter(r -> r#active, all) else all)
                }
                def saveShippingRate(code, name, desc, priceCents, freeOverOpt, active, k) = {
                    let normCode = Shared.Money.slugify(code);
                    let exists = List.exists(r -> r#code == normCode, Ref.get(shipsRef));
                    if (exists) {
                        Ref.transform(xs -> List.map(r ->
                            if (r#code == normCode) { name = name, description = desc, priceCents = priceCents, freeOverCents = freeOverOpt, active = active | r }
                            else r
                        , xs), shipsRef);
                        k(List.find(r -> r#code == normCode, Ref.get(shipsRef)) |> Option.map(r -> r#id) |> Option.getWithDefault(1i64))
                    } else {
                        let id = Ref.get(nextShipId);
                        Ref.put(id + 1i64, nextShipId);
                        let rec: ShippingRate = {
                            id = id, code = normCode, name = name, description = desc,
                            priceCents = priceCents, freeOverCents = freeOverOpt, active = active,
                            position = Int64.clampToInt32(min = 1, max = 999, id)
                        };
                        Ref.transform(xs -> List.append(xs, rec :: Nil), shipsRef);
                        k(id)
                    }
                }
                def deleteShippingRate(id, k) = {
                    let before = List.length(Ref.get(shipsRef));
                    Ref.transform(xs -> List.filter(r -> r#id != id, xs), shipsRef);
                    k(List.length(Ref.get(shipsRef)) < before)
                }
                def listTaxRules(activeOnly, k) = {
                    let all = Ref.get(taxesRef);
                    k(if (activeOnly) List.filter(r -> r#active, all) else all)
                }
                def saveTaxRule(country, reg, name, rateBps, active, k) = {
                    let id = Ref.get(nextTaxId);
                    Ref.put(id + 1i64, nextTaxId);
                    let rec: TaxRule = { id = id, country = country, stateRegion = reg, name = name, rateBps = rateBps, active = active };
                    Ref.transform(xs ->
                        let kept = List.filter(t -> not (String.toUpperCase(t#country) == String.toUpperCase(country) and String.toUpperCase(t#stateRegion) == String.toUpperCase(reg)), xs);
                        List.append(kept, rec :: Nil)
                    , taxesRef);
                    k(id)
                }
                def deleteTaxRule(id, k) = {
                    let before = List.length(Ref.get(taxesRef));
                    Ref.transform(xs -> List.filter(r -> r#id != id, xs), taxesRef);
                    k(List.length(Ref.get(taxesRef)) < before)
                }
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - ShippingTaxStore) + {Db, DbError} =
        run {
            f()
        } with handler ShippingTaxStore {
            def listShippingRates(ao, k) = k(dbListShippingRates(ao))
            def saveShippingRate(code, name, desc, price, free, act, k) =
                k(dbSaveShippingRate(code, name, desc, price, free, act))
            def deleteShippingRate(id, k) = k(dbDeleteShippingRate(id))
            def listTaxRules(ao, k)       = k(dbListTaxRules(ao))
            def saveTaxRule(c, r, n, bps, act, k) = k(dbSaveTaxRule(c, r, n, bps, act))
            def deleteTaxRule(id, k)      = k(dbDeleteTaxRule(id))
        }

    def dbListShippingRates(activeOnly: Bool): List[ShippingRate] \ {Db, DbError} = {
        let q = Query.table("shipping_rates")
            |> Query.columns("id" :: "code" :: "name" :: "description" :: "price_cents" :: "free_over_cents" :: "active" :: "position" :: Nil);
        let q2 = if (activeOnly) q |> Query.whereEq("active", 1) else q;
        q2 |> Query.orderByAsc("position") |> Query.orderByAsc("id")
            |> Query.fetchAllWith(r -> {
                id            = Row.requireInt64("id", r),
                code          = Row.requireString("code", r),
                name          = Row.requireString("name", r),
                description   = Row.requireString("description", r),
                priceCents    = Row.requireInt64("price_cents", r),
                freeOverCents = Row.optionalInt64("free_over_cents", r),
                active        = Row.requireInt("active", r) != 0,
                position      = Row.requireInt("position", r)
            })
    }

    def dbSaveShippingRate(code: String, name: String, desc: String, priceCents: Int64, freeOverOpt: Option[Int64], active: Bool): Int64 \ {Db, DbError} = {
        let freeVal = match freeOverOpt {
            case Some(c) if c > 0i64 => SqlValue.int64(c)
            case _                   => SqlValue.nullVal()
        };
        let normCode = Shared.Money.slugify(code);
        let existing = Query.table("shipping_rates") |> Query.columns("id" :: Nil) |> Query.whereEq("code", normCode) |> Query.fetchOneWith(Row.requireInt64("id"));
        match existing {
            case Some(id) =>
                let _ = Update.table("shipping_rates")
                    |> Update.set("name", name)
                    |> Update.set("description", desc)
                    |> Update.set("price_cents", Int64.max(0i64, priceCents))
                    |> Update.set("free_over_cents", freeVal)
                    |> Update.set("active", if (active) 1 else 0)
                    |> Update.whereEq("id", id)
                    |> Update.execute;
                id
            case None =>
                let pos = Query.table("shipping_rates") |> Query.count |> Int64.clampToInt32(min = 0, max = 999);
                Insert.table("shipping_rates")
                    |> Insert.set("code", normCode)
                    |> Insert.set("name", name)
                    |> Insert.set("description", desc)
                    |> Insert.set("price_cents", Int64.max(0i64, priceCents))
                    |> Insert.set("free_over_cents", freeVal)
                    |> Insert.set("active", if (active) 1 else 0)
                    |> Insert.set("position", pos + 1)
                    |> Insert.insertAndGetId
        }
    }

    def dbDeleteShippingRate(id: Int64): Bool \ {Db, DbError} =
        Delete.table("shipping_rates") |> Delete.whereEq("id", id) |> Delete.execute > 0

    def dbListTaxRules(activeOnly: Bool): List[TaxRule] \ {Db, DbError} = {
        let q = Query.table("tax_rules")
            |> Query.columns("id" :: "country" :: "region" :: "name" :: "rate_bps" :: "active" :: Nil);
        let q2 = if (activeOnly) q |> Query.whereEq("active", 1) else q;
        q2 |> Query.orderByAsc("country") |> Query.orderByAsc("region")
            |> Query.fetchAllWith(r -> {
                id          = Row.requireInt64("id", r),
                country     = Row.requireString("country", r),
                stateRegion = Row.requireString("region", r),
                name        = Row.requireString("name", r),
                rateBps     = Row.requireInt64("rate_bps", r),
                active      = Row.requireInt("active", r) != 0
            })
    }

    def dbSaveTaxRule(country: String, reg: String, name: String, rateBps: Int64, active: Bool): Int64 \ {Db, DbError} = {
        let cleanC = String.trim(country);
        let cleanR = String.toUpperCase(String.trim(reg));
        let existing = Query.table("tax_rules")
            |> Query.columns("id" :: Nil)
            |> Query.whereEq("country", cleanC)
            |> Query.whereEq("region", cleanR)
            |> Query.fetchOneWith(Row.requireInt64("id"));
        match existing {
            case Some(id) =>
                let _ = Update.table("tax_rules")
                    |> Update.set("name", name)
                    |> Update.set("rate_bps", Int64.max(0i64, rateBps))
                    |> Update.set("active", if (active) 1 else 0)
                    |> Update.whereEq("id", id)
                    |> Update.execute;
                id
            case None =>
                Insert.table("tax_rules")
                    |> Insert.set("country", cleanC)
                    |> Insert.set("region", cleanR)
                    |> Insert.set("name", name)
                    |> Insert.set("rate_bps", Int64.max(0i64, rateBps))
                    |> Insert.set("active", if (active) 1 else 0)
                    |> Insert.insertAndGetId
        }
    }

    def dbDeleteTaxRule(id: Int64): Bool \ {Db, DbError} =
        Delete.table("tax_rules") |> Delete.whereEq("id", id) |> Delete.execute > 0

}
