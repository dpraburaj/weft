pub mod Features.Catalog.ModifierStore {
    use Features.Catalog.ModifierStore
    use Shared.ModifierEngine
    use Shared.ModifierEngine.{CartPriceRule, ModifierGroup, ModifierOption}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue

    ///
    /// Focused domain effect for Product Modifier Groups / Customizable Options
    /// (single/multi-select, required, min/max, price deltas) and BOGO / Buy-X-Get-Y
    /// / Scoped Cart Price Rules.
    ///
    pub eff ModifierStore {
        def listModifierGroupsForProduct(productId: Int64): List[(ModifierGroup, List[ModifierOption])]
        def createModifierGroup(productId: Int64, name: String, selectionType: String, required: Bool, minSelect: Int32, maxSelect: Int32): Int64
        def deleteModifierGroup(groupId: Int64): Bool
        def addModifierOption(groupId: Int64, name: String, skuSuffix: String, priceDeltaCents: Int64, isDefault: Bool): Int64
        def deleteModifierOption(optionId: Int64): Bool

        def listCartPriceRules(activeOnly: Bool): List[CartPriceRule]
        def createCartPriceRule(
            name: String, ruleKind: String, targetCategory: Option[String], targetSku: Option[String],
            buyQty: Int32, getQty: Int32, discountPct: Int32, discountCents: Int64
        ): Int64
        def toggleCartPriceRule(id: Int64): Bool
        def deleteCartPriceRule(id: Int64): Bool
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - ModifierStore) =
        region rc {
            let (initGroups, initOpts) = ModifierEngine.defaultModifierSeed();
            let groupsRef = Ref.fresh(rc, initGroups);
            let optsRef   = Ref.fresh(rc, initOpts);
            let rulesRef  = Ref.fresh(rc, ModifierEngine.defaultCartPriceRules());
            let nextGroupId = Ref.fresh(rc, 5i64);
            let nextOptId   = Ref.fresh(rc, 11i64);
            let nextRuleId  = Ref.fresh(rc, 2i64);
            def freshGroupId(): Int64 \ {Read[rc], Write[rc]} = { let i = Ref.get(nextGroupId); Ref.put(i + 1i64, nextGroupId); i };
            def freshOptId(): Int64 \ {Read[rc], Write[rc]}   = { let i = Ref.get(nextOptId); Ref.put(i + 1i64, nextOptId); i };
            def freshRuleId(): Int64 \ {Read[rc], Write[rc]}  = { let i = Ref.get(nextRuleId); Ref.put(i + 1i64, nextRuleId); i };
            run {
                f()
            } with handler ModifierStore {
                def listModifierGroupsForProduct(pid, k) = {
                    let grps = Ref.get(groupsRef) |> List.filter(g -> g#productId == pid)
                        |> List.sortWith((a, b) -> a#position <=> b#position);
                    let allOpts = Ref.get(optsRef);
                    let pairs = List.map(g ->
                        (g, allOpts |> List.filter(o -> o#groupId == g#id) |> List.sortWith((a, b) -> a#position <=> b#position))
                    , grps);
                    k(pairs)
                }
                def createModifierGroup(pid, name, selType, req, minS, maxS, k) = {
                    let id = freshGroupId();
                    let st = if (selType == "multi") "multi" else "single";
                    let g: ModifierGroup = {
                        id = id, productId = pid, name = name, selectionType = st, required = req,
                        minSelect = Int32.max(0, minS), maxSelect = Int32.max(1, maxS), position = 10
                    };
                    Ref.transform(xs -> List.append(xs, g :: Nil), groupsRef);
                    k(id)
                }
                def deleteModifierGroup(gid, k) = {
                    let before = List.length(Ref.get(groupsRef));
                    Ref.transform(xs -> List.filter(g -> g#id != gid, xs), groupsRef);
                    Ref.transform(xs -> List.filter(o -> o#groupId != gid, xs), optsRef);
                    k(List.length(Ref.get(groupsRef)) < before)
                }
                def addModifierOption(gid, name, skuSuf, deltaC, isDef, k) = {
                    let id = freshOptId();
                    let o: ModifierOption = {
                        id = id, groupId = gid, name = name, skuSuffix = skuSuf,
                        priceDeltaCents = Int64.max(0i64, deltaC), isDefault = isDef, position = 10
                    };
                    Ref.transform(xs -> List.append(xs, o :: Nil), optsRef);
                    k(id)
                }
                def deleteModifierOption(oid, k) = {
                    let before = List.length(Ref.get(optsRef));
                    Ref.transform(xs -> List.filter(o -> o#id != oid, xs), optsRef);
                    k(List.length(Ref.get(optsRef)) < before)
                }

                def listCartPriceRules(ao, k) = {
                    let all = Ref.get(rulesRef);
                    k(if (ao) List.filter(r -> r#active, all) else all)
                }
                def createCartPriceRule(name, kind, catOpt, skuOpt, buyQ, getQ, discPct, discC, k) = {
                    let id = freshRuleId();
                    let r: CartPriceRule = {
                        id = id, name = name, ruleKind = kind, targetCategory = catOpt, targetSku = skuOpt,
                        buyQty = Int32.max(1, buyQ), getQty = Int32.max(1, getQ),
                        discountPct = Int32.min(100, Int32.max(0, discPct)),
                        discountCents = Int64.max(0i64, discC), active = true, priority = 10
                    };
                    Ref.transform(xs -> List.append(xs, r :: Nil), rulesRef);
                    k(id)
                }
                def toggleCartPriceRule(id, k) = {
                    let exists = List.exists(r -> r#id == id, Ref.get(rulesRef));
                    Ref.transform(xs -> List.map(r -> if (r#id == id) { active = not r#active | r } else r, xs), rulesRef);
                    k(exists)
                }
                def deleteCartPriceRule(id, k) = {
                    let before = List.length(Ref.get(rulesRef));
                    Ref.transform(xs -> List.filter(r -> r#id != id, xs), rulesRef);
                    k(List.length(Ref.get(rulesRef)) < before)
                }
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - ModifierStore) + {Db, DbError} =
        run {
            f()
        } with handler ModifierStore {
            def listModifierGroupsForProduct(pid, k) = k(dbListGroupsForProduct(pid))
            def createModifierGroup(pid, name, st, req, mn, mx, k) = k(dbCreateGroup(pid, name, st, req, mn, mx))
            def deleteModifierGroup(gid, k) = k(dbDeleteGroup(gid))
            def addModifierOption(gid, name, suf, delta, defF, k) = k(dbAddOption(gid, name, suf, delta, defF))
            def deleteModifierOption(oid, k) = k(dbDeleteOption(oid))

            def listCartPriceRules(ao, k) = k(dbListCartPriceRules(ao))
            def createCartPriceRule(name, kind, catOpt, skuOpt, buyQ, getQ, pct, cents, k) =
                k(dbCreateCartPriceRule(name, kind, catOpt, skuOpt, buyQ, getQ, pct, cents))
            def toggleCartPriceRule(id, k) = k(dbToggleCartPriceRule(id))
            def deleteCartPriceRule(id, k) = k(dbDeleteCartPriceRule(id))
        }

    def decodeGroup(r: Row): ModifierGroup \ DbError = {
        id            = Row.requireInt64("id", r),
        productId     = Row.requireInt64("product_id", r),
        name          = Row.requireString("name", r),
        selectionType = Row.requireString("selection_type", r),
        required      = Row.requireInt("required", r) != 0,
        minSelect     = Row.requireInt("min_select", r),
        maxSelect     = Row.requireInt("max_select", r),
        position      = Row.requireInt("position", r)
    }

    def decodeOption(r: Row): ModifierOption \ DbError = {
        id              = Row.requireInt64("id", r),
        groupId         = Row.requireInt64("group_id", r),
        name            = Row.requireString("name", r),
        skuSuffix       = Row.requireString("sku_suffix", r),
        priceDeltaCents = Row.requireInt64("price_delta_cents", r),
        isDefault       = Row.requireInt("is_default", r) != 0,
        position        = Row.requireInt("position", r)
    }

    def decodeCartRule(r: Row): CartPriceRule \ DbError = {
        id             = Row.requireInt64("id", r),
        name           = Row.requireString("name", r),
        ruleKind       = Row.requireString("rule_kind", r),
        targetCategory = Row.optionalString("target_category", r),
        targetSku      = Row.optionalString("target_sku", r),
        buyQty         = Row.requireInt("buy_qty", r),
        getQty         = Row.requireInt("get_qty", r),
        discountPct    = Row.requireInt("discount_pct", r),
        discountCents  = Row.requireInt64("discount_cents", r),
        active         = Row.requireInt("active", r) != 0,
        priority       = Row.requireInt("priority", r)
    }

    def dbListGroupsForProduct(pid: Int64): List[(ModifierGroup, List[ModifierOption])] \ {Db, DbError} = {
        let grps = Query.table("modifier_groups")
            |> Query.whereEq("product_id", pid)
            |> Query.orderByAsc("position")
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(decodeGroup);
        List.map(g -> {
            let opts = Query.table("modifier_options")
                |> Query.whereEq("group_id", g#id)
                |> Query.orderByAsc("position")
                |> Query.orderByAsc("id")
                |> Query.fetchAllWith(decodeOption);
            (g, opts)
        }, grps)
    }

    def dbCreateGroup(pid: Int64, name: String, selType: String, req: Bool, minS: Int32, maxS: Int32): Int64 \ {Db, DbError} =
        Insert.table("modifier_groups")
            |> Insert.set("product_id", pid)
            |> Insert.set("name", name)
            |> Insert.set("selection_type", if (selType == "multi") "multi" else "single")
            |> Insert.set("required", if (req) 1 else 0)
            |> Insert.set("min_select", Int32.max(0, minS))
            |> Insert.set("max_select", Int32.max(1, maxS))
            |> Insert.set("position", 10)
            |> Insert.insertAndGetId

    def dbDeleteGroup(gid: Int64): Bool \ {Db, DbError} =
        Delete.table("modifier_groups") |> Delete.whereEq("id", gid) |> Delete.execute > 0

    def dbAddOption(gid: Int64, name: String, suf: String, deltaC: Int64, isDef: Bool): Int64 \ {Db, DbError} =
        Insert.table("modifier_options")
            |> Insert.set("group_id", gid)
            |> Insert.set("name", name)
            |> Insert.set("sku_suffix", suf)
            |> Insert.set("price_delta_cents", Int64.max(0i64, deltaC))
            |> Insert.set("is_default", if (isDef) 1 else 0)
            |> Insert.set("position", 10)
            |> Insert.insertAndGetId

    def dbDeleteOption(oid: Int64): Bool \ {Db, DbError} =
        Delete.table("modifier_options") |> Delete.whereEq("id", oid) |> Delete.execute > 0

    def dbListCartPriceRules(ao: Bool): List[CartPriceRule] \ {Db, DbError} = {
        let q = Query.table("cart_price_rules");
        let q2 = if (ao) q |> Query.whereEq("active", 1) else q;
        q2 |> Query.orderByAsc("priority") |> Query.orderByAsc("id") |> Query.fetchAllWith(decodeCartRule)
    }

    def dbCreateCartPriceRule(
        name: String, kind: String, catOpt: Option[String], skuOpt: Option[String],
        buyQ: Int32, getQ: Int32, pct: Int32, cents: Int64
    ): Int64 \ {Db, DbError} = {
        let catVal = match catOpt { case Some(c) => SqlValue.text(c) case None => SqlValue.nullVal() };
        let skuVal = match skuOpt { case Some(s) => SqlValue.text(s) case None => SqlValue.nullVal() };
        Insert.table("cart_price_rules")
            |> Insert.set("name", name)
            |> Insert.set("rule_kind", kind)
            |> Insert.set("target_category", catVal)
            |> Insert.set("target_sku", skuVal)
            |> Insert.set("buy_qty", Int32.max(1, buyQ))
            |> Insert.set("get_qty", Int32.max(1, getQ))
            |> Insert.set("discount_pct", Int32.min(100, Int32.max(0, pct)))
            |> Insert.set("discount_cents", Int64.max(0i64, cents))
            |> Insert.set("active", 1)
            |> Insert.set("priority", 10)
            |> Insert.insertAndGetId
    }

    def dbToggleCartPriceRule(id: Int64): Bool \ {Db, DbError} =
        match Query.table("cart_price_rules") |> Query.columns("active" :: Nil) |> Query.whereEq("id", id) |> Query.fetchOneWith(Row.requireInt("active")) {
            case None => false
            case Some(cur) =>
                Update.table("cart_price_rules") |> Update.set("active", if (cur == 0) 1 else 0) |> Update.whereEq("id", id) |> Update.execute > 0
        }

    def dbDeleteCartPriceRule(id: Int64): Bool \ {Db, DbError} =
        Delete.table("cart_price_rules") |> Delete.whereEq("id", id) |> Delete.execute > 0
}
