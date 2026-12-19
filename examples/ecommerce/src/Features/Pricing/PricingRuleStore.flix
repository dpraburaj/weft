pub mod Features.Pricing.PricingRuleStore {
    use Features.Pricing.PricingRuleStore
    use Shared.PricingEngine
    use Shared.PricingEngine.{CatalogPriceRule, CustomerGroup, TableRateRule, TierPrice}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue

    ///
    /// Focused domain effect for Enterprise Commerce Customer Groups, Volume Tier Pricing,
    /// Catalog Price Rules, and Table-Rate Shipping Matrices.
    ///
    pub eff PricingRuleStore {
        def listCustomerGroups(): List[CustomerGroup]
        def saveCustomerGroup(code: String, name: String, taxExempt: Bool, defaultDiscPct: Int32): Int64
        def getUserCustomerGroupId(userId: Int64): Int64
        def setUserCustomerGroup(userId: Int64, groupId: Int64): Bool

        def listTierPrices(productId: Int64): List[TierPrice]
        def listAllTierPrices(): List[TierPrice]
        def addTierPrice(productId: Int64, groupIdOpt: Option[Int64], minQty: Int32, unitPriceCents: Int64): Int64
        def deleteTierPrice(id: Int64): Bool

        def listCatalogPriceRules(activeOnly: Bool): List[CatalogPriceRule]
        def createCatalogPriceRule(name: String, categoryOpt: Option[String], groupIdOpt: Option[Int64], kind: String, value: Int64, priority: Int32): Int64
        def toggleCatalogPriceRule(id: Int64): Bool
        def deleteCatalogPriceRule(id: Int64): Bool

        def listTableRates(activeOnly: Bool): List[TableRateRule]
        def createTableRate(country: String, stateRegion: String, condType: String, minCond: Int64, maxCondOpt: Option[Int64], priceCents: Int64): Int64
        def deleteTableRate(id: Int64): Bool
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - PricingRuleStore) =
        region rc {
            let groupsRef = Ref.fresh(rc, PricingEngine.defaultCustomerGroups());
            let userGroupsRef = Ref.fresh(rc, Map.empty());
            let tiersRef = Ref.fresh(rc,
                { id = 1i64, productId = 2i64, customerGroupId = None, minQty = 3, unitPriceCents = 2100i64 } ::
                { id = 2i64, productId = 2i64, customerGroupId = None, minQty = 6, unitPriceCents = 1900i64 } ::
                Nil
            );
            let rulesRef = Ref.fresh(rc, Nil);
            let tableRatesRef = Ref.fresh(rc,
                { id = 1i64, country = "United States", stateRegion = "*", conditionType = "weight", minCondition = 0i64, maxCondition = Some(1000i64), priceCents = 650i64, active = true } ::
                { id = 2i64, country = "United States", stateRegion = "*", conditionType = "weight", minCondition = 1001i64, maxCondition = None, priceCents = 1200i64, active = true } ::
                { id = 3i64, country = "*", stateRegion = "*", conditionType = "weight", minCondition = 0i64, maxCondition = None, priceCents = 1900i64, active = true } ::
                Nil
            );
            let nextId = Ref.fresh(rc, 50i64);
            def freshId(): Int64 \ {Read[rc], Write[rc]} = { let i = Ref.get(nextId); Ref.put(i + 1i64, nextId); i };
            run {
                f()
            } with handler PricingRuleStore {
                def listCustomerGroups(k) = k(Ref.get(groupsRef))
                def saveCustomerGroup(code, name, taxEx, discPct, k) = {
                    let norm = Shared.Money.slugify(code);
                    match List.find(g -> g#code == norm, Ref.get(groupsRef)) {
                        case Some(old) =>
                            Ref.transform(xs -> List.map(g -> if (g#id == old#id) { name = name, taxExempt = taxEx, defaultDiscPct = discPct | g } else g, xs), groupsRef);
                            k(old#id)
                        case None =>
                            let id = freshId();
                            let g: CustomerGroup = { id = id, code = norm, name = name, taxExempt = taxEx, defaultDiscPct = discPct };
                            Ref.transform(xs -> List.append(xs, g :: Nil), groupsRef);
                            k(id)
                    }
                }
                def getUserCustomerGroupId(uid, k) = k(Map.get(uid, Ref.get(userGroupsRef)) |> Option.getWithDefault(1i64))
                def setUserCustomerGroup(uid, gid, k) = { Ref.transform(m -> Map.insert(uid, gid, m), userGroupsRef); k(true) }

                def listTierPrices(pid, k) = k(List.filter(t -> t#productId == pid, Ref.get(tiersRef)))
                def listAllTierPrices(k) = k(Ref.get(tiersRef))
                def addTierPrice(pid, gidOpt, minQ, unitC, k) = {
                    let id = freshId();
                    let tp: TierPrice = { id = id, productId = pid, customerGroupId = gidOpt, minQty = Int32.max(2, minQ), unitPriceCents = Int64.max(1i64, unitC) };
                    Ref.transform(xs -> List.append(xs, tp :: Nil), tiersRef);
                    k(id)
                }
                def deleteTierPrice(id, k) = {
                    let before = List.length(Ref.get(tiersRef));
                    Ref.transform(xs -> List.filter(t -> t#id != id, xs), tiersRef);
                    k(List.length(Ref.get(tiersRef)) < before)
                }

                def listCatalogPriceRules(ao, k) = {
                    let all = Ref.get(rulesRef);
                    k(if (ao) List.filter(r -> r#active, all) else all)
                }
                def createCatalogPriceRule(name, catOpt, gidOpt, kind, valC, prio, k) = {
                    let id = freshId();
                    let r: CatalogPriceRule = {
                        id = id, name = name, category = catOpt, customerGroupId = gidOpt,
                        discountKind = kind, discountValue = valC, priority = prio, active = true
                    };
                    Ref.transform(xs -> List.append(xs, r :: Nil), rulesRef);
                    k(id)
                }
                def toggleCatalogPriceRule(id, k) = {
                    let ex = List.exists(r -> r#id == id, Ref.get(rulesRef));
                    Ref.transform(xs -> List.map(r -> if (r#id == id) { active = not r#active | r } else r, xs), rulesRef);
                    k(ex)
                }
                def deleteCatalogPriceRule(id, k) = {
                    let before = List.length(Ref.get(rulesRef));
                    Ref.transform(xs -> List.filter(r -> r#id != id, xs), rulesRef);
                    k(List.length(Ref.get(rulesRef)) < before)
                }

                def listTableRates(ao, k) = {
                    let all = Ref.get(tableRatesRef);
                    k(if (ao) List.filter(r -> r#active, all) else all)
                }
                def createTableRate(c, r, ct, mn, mxOpt, price, k) = {
                    let id = freshId();
                    let tr: TableRateRule = {
                        id = id, country = c, stateRegion = r, conditionType = ct,
                        minCondition = mn, maxCondition = mxOpt, priceCents = price, active = true
                    };
                    Ref.transform(xs -> List.append(xs, tr :: Nil), tableRatesRef);
                    k(id)
                }
                def deleteTableRate(id, k) = {
                    let before = List.length(Ref.get(tableRatesRef));
                    Ref.transform(xs -> List.filter(r -> r#id != id, xs), tableRatesRef);
                    k(List.length(Ref.get(tableRatesRef)) < before)
                }
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - PricingRuleStore) + {Db, DbError} =
        run {
            f()
        } with handler PricingRuleStore {
            def listCustomerGroups(k)             = k(dbListCustomerGroups())
            def saveCustomerGroup(c, n, t, d, k)  = k(dbSaveCustomerGroup(c, n, t, d))
            def getUserCustomerGroupId(uid, k)    = k(dbGetUserCustomerGroupId(uid))
            def setUserCustomerGroup(uid, gid, k) = k(dbSetUserCustomerGroup(uid, gid))

            def listTierPrices(pid, k)            = k(dbListTierPrices(pid))
            def listAllTierPrices(k)              = k(dbListAllTierPrices())
            def addTierPrice(p, g, q, u, k)       = k(dbAddTierPrice(p, g, q, u))
            def deleteTierPrice(id, k)            = k(dbDeleteTierPrice(id))

            def listCatalogPriceRules(ao, k)      = k(dbListCatalogPriceRules(ao))
            def createCatalogPriceRule(n, c, g, dk, dv, pr, k) = k(dbCreateCatalogPriceRule(n, c, g, dk, dv, pr))
            def toggleCatalogPriceRule(id, k)     = k(dbToggleCatalogPriceRule(id))
            def deleteCatalogPriceRule(id, k)     = k(dbDeleteCatalogPriceRule(id))

            def listTableRates(ao, k)             = k(dbListTableRates(ao))
            def createTableRate(c, r, ct, mn, mx, p, k) = k(dbCreateTableRate(c, r, ct, mn, mx, p))
            def deleteTableRate(id, k)            = k(dbDeleteTableRate(id))
        }

    def dbListCustomerGroups(): List[CustomerGroup] \ {Db, DbError} =
        Query.table("customer_groups")
            |> Query.columns("id" :: "code" :: "name" :: "tax_exempt" :: "default_disc_pct" :: Nil)
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(r -> {
                id             = Row.requireInt64("id", r),
                code           = Row.requireString("code", r),
                name           = Row.requireString("name", r),
                taxExempt      = Row.requireInt("tax_exempt", r) != 0,
                defaultDiscPct = Row.requireInt("default_disc_pct", r)
            })

    def dbSaveCustomerGroup(code: String, name: String, taxEx: Bool, discPct: Int32): Int64 \ {Db, DbError} = {
        let norm = Shared.Money.slugify(code);
        let existing = Query.table("customer_groups") |> Query.columns("id" :: Nil) |> Query.whereEq("code", norm) |> Query.fetchOneWith(Row.requireInt64("id"));
        match existing {
            case Some(id) =>
                let _ = Update.table("customer_groups")
                    |> Update.set("name", name)
                    |> Update.set("tax_exempt", if (taxEx) 1 else 0)
                    |> Update.set("default_disc_pct", Int32.max(0, Int32.min(90, discPct)))
                    |> Update.whereEq("id", id)
                    |> Update.execute;
                id
            case None =>
                Insert.table("customer_groups")
                    |> Insert.set("code", norm)
                    |> Insert.set("name", name)
                    |> Insert.set("tax_exempt", if (taxEx) 1 else 0)
                    |> Insert.set("default_disc_pct", Int32.max(0, Int32.min(90, discPct)))
                    |> Insert.insertAndGetId
        }
    }

    def dbGetUserCustomerGroupId(uid: Int64): Int64 \ {Db, DbError} =
        Query.table("users") |> Query.columns("customer_group_id" :: Nil) |> Query.whereEq("id", uid)
            |> Query.fetchOneWith(Row.requireInt64("customer_group_id"))
            |> Option.getWithDefault(1i64)

    def dbSetUserCustomerGroup(uid: Int64, gid: Int64): Bool \ {Db, DbError} =
        Update.table("users") |> Update.set("customer_group_id", gid) |> Update.whereEq("id", uid) |> Update.execute > 0

    def decodeTierPrice(r: Row): TierPrice \ DbError = {
        id              = Row.requireInt64("id", r),
        productId       = Row.requireInt64("product_id", r),
        customerGroupId = Row.optionalInt64("customer_group_id", r),
        minQty          = Row.requireInt("min_qty", r),
        unitPriceCents  = Row.requireInt64("unit_price_cents", r)
    }

    def dbListTierPrices(pid: Int64): List[TierPrice] \ {Db, DbError} =
        Query.table("tier_prices")
            |> Query.columns("id" :: "product_id" :: "customer_group_id" :: "min_qty" :: "unit_price_cents" :: Nil)
            |> Query.whereEq("product_id", pid)
            |> Query.orderByAsc("min_qty")
            |> Query.fetchAllWith(decodeTierPrice)

    def dbListAllTierPrices(): List[TierPrice] \ {Db, DbError} =
        Query.table("tier_prices")
            |> Query.columns("id" :: "product_id" :: "customer_group_id" :: "min_qty" :: "unit_price_cents" :: Nil)
            |> Query.orderByAsc("product_id")
            |> Query.orderByAsc("min_qty")
            |> Query.fetchAllWith(decodeTierPrice)

    def dbAddTierPrice(pid: Int64, gidOpt: Option[Int64], minQ: Int32, unitC: Int64): Int64 \ {Db, DbError} = {
        let gVal = match gidOpt { case Some(g) => SqlValue.int64(g) case None => SqlValue.nullVal() };
        Insert.table("tier_prices")
            |> Insert.set("product_id", pid)
            |> Insert.set("customer_group_id", gVal)
            |> Insert.set("min_qty", Int32.max(2, minQ))
            |> Insert.set("unit_price_cents", Int64.max(1i64, unitC))
            |> Insert.insertAndGetId
    }

    def dbDeleteTierPrice(id: Int64): Bool \ {Db, DbError} =
        Delete.table("tier_prices") |> Delete.whereEq("id", id) |> Delete.execute > 0

    def dbListCatalogPriceRules(ao: Bool): List[CatalogPriceRule] \ {Db, DbError} = {
        let q = Query.table("catalog_price_rules")
            |> Query.columns("id" :: "name" :: "category" :: "customer_group_id" :: "discount_kind" :: "discount_value" :: "priority" :: "active" :: Nil);
        let q2 = if (ao) q |> Query.whereEq("active", 1) else q;
        q2 |> Query.orderByAsc("priority") |> Query.orderByAsc("id")
            |> Query.fetchAllWith(r -> {
                id              = Row.requireInt64("id", r),
                name            = Row.requireString("name", r),
                category        = Row.optionalString("category", r),
                customerGroupId = Row.optionalInt64("customer_group_id", r),
                discountKind    = Row.requireString("discount_kind", r),
                discountValue   = Row.requireInt64("discount_value", r),
                priority        = Row.requireInt("priority", r),
                active          = Row.requireInt("active", r) != 0
            })
    }

    def dbCreateCatalogPriceRule(name: String, catOpt: Option[String], gidOpt: Option[Int64], kind: String, valC: Int64, prio: Int32): Int64 \ {Db, DbError} = {
        let cVal = match catOpt {
            case Some(c) if not String.isEmpty(String.trim(c)) => SqlValue.text(String.trim(c))
            case _ => SqlValue.nullVal()
        };
        let gVal = match gidOpt { case Some(g) => SqlValue.int64(g) case None => SqlValue.nullVal() };
        Insert.table("catalog_price_rules")
            |> Insert.set("name", String.trim(name))
            |> Insert.set("category", cVal)
            |> Insert.set("customer_group_id", gVal)
            |> Insert.set("discount_kind", kind)
            |> Insert.set("discount_value", Int64.max(0i64, valC))
            |> Insert.set("priority", prio)
            |> Insert.set("active", 1)
            |> Insert.insertAndGetId
    }

    def dbToggleCatalogPriceRule(id: Int64): Bool \ {Db, DbError} = {
        match Query.table("catalog_price_rules") |> Query.columns("active" :: Nil) |> Query.whereEq("id", id) |> Query.fetchOneWith(Row.requireInt("active")) {
            case None    => false
            case Some(a) => Update.table("catalog_price_rules") |> Update.set("active", if (a != 0) 0 else 1) |> Update.whereEq("id", id) |> Update.execute > 0
        }
    }

    def dbDeleteCatalogPriceRule(id: Int64): Bool \ {Db, DbError} =
        Delete.table("catalog_price_rules") |> Delete.whereEq("id", id) |> Delete.execute > 0

    def dbListTableRates(ao: Bool): List[TableRateRule] \ {Db, DbError} = {
        let q = Query.table("table_rate_rules")
            |> Query.columns("id" :: "country" :: "region" :: "condition_type" :: "min_condition" :: "max_condition" :: "price_cents" :: "active" :: Nil);
        let q2 = if (ao) q |> Query.whereEq("active", 1) else q;
        q2 |> Query.orderByAsc("id")
            |> Query.fetchAllWith(r -> {
                id            = Row.requireInt64("id", r),
                country       = Row.requireString("country", r),
                stateRegion   = Row.requireString("region", r),
                conditionType = Row.requireString("condition_type", r),
                minCondition  = Row.requireInt64("min_condition", r),
                maxCondition  = Row.optionalInt64("max_condition", r),
                priceCents    = Row.requireInt64("price_cents", r),
                active        = Row.requireInt("active", r) != 0
            })
    }

    def dbCreateTableRate(c: String, reg: String, ct: String, mn: Int64, mxOpt: Option[Int64], price: Int64): Int64 \ {Db, DbError} = {
        let mxVal = match mxOpt { case Some(m) => SqlValue.int64(m) case None => SqlValue.nullVal() };
        Insert.table("table_rate_rules")
            |> Insert.set("country", if (String.isEmpty(String.trim(c))) "*" else String.trim(c))
            |> Insert.set("region", if (String.isEmpty(String.trim(reg))) "*" else String.trim(reg))
            |> Insert.set("condition_type", ct)
            |> Insert.set("min_condition", Int64.max(0i64, mn))
            |> Insert.set("max_condition", mxVal)
            |> Insert.set("price_cents", Int64.max(0i64, price))
            |> Insert.set("active", 1)
            |> Insert.insertAndGetId
    }

    def dbDeleteTableRate(id: Int64): Bool \ {Db, DbError} =
        Delete.table("table_rate_rules") |> Delete.whereEq("id", id) |> Delete.execute > 0

}
