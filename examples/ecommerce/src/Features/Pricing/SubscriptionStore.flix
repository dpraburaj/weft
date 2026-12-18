pub mod Features.Pricing.SubscriptionStore {
    use Features.Pricing.SubscriptionStore
    use Shared.Domain
    use Shared.Domain.{SellingPlan, SubscriptionContract}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue

    ///
    /// Focused domain effect for Selling Plans ("Subscribe & Save") and Customer Subscription Contracts.
    ///
    pub eff SubscriptionStore {
        def listSellingPlans(onlyActive: Bool): List[SellingPlan]
        def findSellingPlan(id: Int64): Option[SellingPlan]
        def createSellingPlan(name: String, intervalUnit: String, intervalCount: Int32, discountPct: Int32): Int64
        def toggleSellingPlan(id: Int64): Option[SellingPlan]
        def createSubscription(userIdOpt: Option[Int64], email: String, productId: Int64, variantId: Int64, sellingPlanId: Int64, qty: Int32, unitCents: Int64): SubscriptionContract
        def listSubscriptionsForUser(userId: Int64): List[SubscriptionContract]
        def listAllSubscriptions(): List[SubscriptionContract]
        def updateSubscriptionStatus(id: Int64, status: String): Option[SubscriptionContract]
        def skipNextSubscriptionCycle(id: Int64): Option[SubscriptionContract]
    }

    ///
    /// Computes the discounted unit price for a `SellingPlan` (`discountPct` percent off).
    ///
    pub def applySellingPlanDiscount(unitCents: Int64, plan: SellingPlan): Int64 = {
        let pct = Int32.max(0, Int32.min(90, plan#discountPct));
        let disc = (unitCents * Int32.toInt64(pct)) / 100i64;
        Int64.max(1i64, unitCents - disc)
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - SubscriptionStore) =
        region rc {
            let plansRef = Ref.fresh(rc, Domain.defaultSellingPlans());
            let subsRef  = Ref.fresh(rc, (Nil: List[SubscriptionContract]));
            let nextPid  = Ref.fresh(rc, 3i64);
            let nextSid  = Ref.fresh(rc, 1i64);

            run {
                f()
            } with handler SubscriptionStore {
                def listSellingPlans(onlyActive, k) =
                    k(Ref.get(plansRef) |> List.filter(p -> not onlyActive or p#active))
                def findSellingPlan(id, k) = k(List.find(p -> p#id == id, Ref.get(plansRef)))
                def createSellingPlan(name, unit, cnt, disc, k) = {
                    let id = Ref.get(nextPid);
                    Ref.put(id + 1i64, nextPid);
                    let sp: SellingPlan = {
                        id = id, name = name, intervalUnit = unit,
                        intervalCount = Int32.max(1, cnt), discountPct = Int32.max(0, Int32.min(90, disc)),
                        active = true, createdAt = "2026-01-01"
                    };
                    Ref.transform(xs -> List.append(xs, sp :: Nil), plansRef);
                    k(id)
                }
                def toggleSellingPlan(id, k) =
                    match List.find(p -> p#id == id, Ref.get(plansRef)) {
                        case None => k(None)
                        case Some(p) =>
                            let upd = { active = not p#active | p };
                            Ref.transform(xs -> List.map(x -> if (x#id == id) upd else x, xs), plansRef);
                            k(Some(upd))
                    }
                def createSubscription(uidOpt, email, pid, vid, spid, qty, uc, k) = {
                    let id = Ref.get(nextSid);
                    Ref.put(id + 1i64, nextSid);
                    let sub: SubscriptionContract = {
                        id = id, userId = uidOpt, customerEmail = email, productId = pid, variantId = vid,
                        sellingPlanId = spid, quantity = Int32.max(1, qty), unitCents = uc,
                        status = "active", skippedCycles = 0, nextBillingAt = "2026-02-01", createdAt = "2026-01-01"
                    };
                    Ref.transform(xs -> sub :: xs, subsRef);
                    k(sub)
                }
                def listSubscriptionsForUser(uid, k) = k(List.filter(s -> s#userId == Some(uid), Ref.get(subsRef)))
                def listAllSubscriptions(k) = k(Ref.get(subsRef))
                def updateSubscriptionStatus(id, st, k) =
                    match List.find(s -> s#id == id, Ref.get(subsRef)) {
                        case None => k(None)
                        case Some(s) =>
                            let upd = { status = st | s };
                            Ref.transform(xs -> List.map(x -> if (x#id == id) upd else x, xs), subsRef);
                            k(Some(upd))
                    }
                def skipNextSubscriptionCycle(id, k) =
                    match List.find(s -> s#id == id, Ref.get(subsRef)) {
                        case None => k(None)
                        case Some(s) =>
                            let nextSkip = s#skippedCycles + 1;
                            let upd = { skippedCycles = nextSkip, nextBillingAt = "2026-0${Int32.min(9, 2 + nextSkip)}-01" | s };
                            Ref.transform(xs -> List.map(x -> if (x#id == id) upd else x, xs), subsRef);
                            k(Some(upd))
                    }
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - SubscriptionStore) + {Db, DbError} =
        run {
            f()
        } with handler SubscriptionStore {
            def listSellingPlans(a, k)                        = k(dbListPlans(a))
            def findSellingPlan(id, k)                        = k(dbFindPlan(id))
            def createSellingPlan(nm, u, c, d, k)             = k(dbCreatePlan(nm, u, c, d))
            def toggleSellingPlan(id, k)                      = k(dbTogglePlan(id))
            def createSubscription(u, em, p, v, sp, q, uc, k) = k(dbCreateSub(u, em, p, v, sp, q, uc))
            def listSubscriptionsForUser(uid, k)              = k(dbListSubsForUser(uid))
            def listAllSubscriptions(k)                       = k(dbListAllSubs())
            def updateSubscriptionStatus(id, st, k)           = k(dbUpdateSubStatus(id, st))
            def skipNextSubscriptionCycle(id, k)              = k(dbSkipSubCycle(id))
        }

    def planFromRow(r: Row): SellingPlan \ DbError = {
        id = Row.requireInt64("id", r),
        name = Row.requireString("name", r),
        intervalUnit = Row.requireString("interval_unit", r),
        intervalCount = Row.requireInt("interval_count", r),
        discountPct = Row.requireInt("discount_pct", r),
        active = Row.requireInt("active", r) != 0,
        createdAt = Row.requireString("created_at", r)
    }

    def subFromRow(r: Row): SubscriptionContract \ DbError = {
        id = Row.requireInt64("id", r),
        userId = Row.optionalInt64("user_id", r),
        customerEmail = Row.requireString("customer_email", r),
        productId = Row.requireInt64("product_id", r),
        variantId = Row.requireInt64("variant_id", r),
        sellingPlanId = Row.requireInt64("selling_plan_id", r),
        quantity = Row.requireInt("quantity", r),
        unitCents = Row.requireInt64("unit_cents", r),
        status = Row.requireString("status", r),
        skippedCycles = Row.requireInt("skipped_cycles", r),
        nextBillingAt = Row.requireString("next_billing_at", r),
        createdAt = Row.requireString("created_at", r)
    }

    def dbListPlans(onlyActive: Bool): List[SellingPlan] \ {Db, DbError} = {
        let q0 = Query.table("selling_plans");
        let q1 = if (onlyActive) Query.whereEq("active", 1, q0) else q0;
        q1 |> Query.orderByAsc("id") |> Query.fetchAllWith(planFromRow)
    }

    def dbFindPlan(id: Int64): Option[SellingPlan] \ {Db, DbError} =
        Query.table("selling_plans") |> Query.whereEq("id", id) |> Query.fetchOneWith(planFromRow)

    def dbCreatePlan(nm: String, u: String, cnt: Int32, disc: Int32): Int64 \ {Db, DbError} =
        Insert.table("selling_plans")
            |> Insert.set("name", nm)
            |> Insert.set("interval_unit", u)
            |> Insert.set("interval_count", Int32.max(1, cnt))
            |> Insert.set("discount_pct", Int32.max(0, Int32.min(90, disc)))
            |> Insert.set("active", 1)
            |> Insert.insertAndGetId

    def dbTogglePlan(id: Int64): Option[SellingPlan] \ {Db, DbError} =
        match dbFindPlan(id) {
            case None => None
            case Some(p) =>
                let _ = Update.table("selling_plans")
                    |> Update.set("active", if (p#active) 0 else 1)
                    |> Update.whereEq("id", id)
                    |> Update.execute;
                dbFindPlan(id)
        }

    def dbCreateSub(uidOpt: Option[Int64], em: String, pid: Int64, vid: Int64, spid: Int64, qty: Int32, uc: Int64): SubscriptionContract \ {Db, DbError} = {
        let uidVal = match uidOpt { case Some(u) => SqlValue.int64(u) case None => SqlValue.nullVal() };
        let id = Insert.table("subscription_contracts")
            |> Insert.set("user_id", uidVal)
            |> Insert.set("customer_email", em)
            |> Insert.set("product_id", pid)
            |> Insert.set("variant_id", vid)
            |> Insert.set("selling_plan_id", spid)
            |> Insert.set("quantity", Int32.max(1, qty))
            |> Insert.set("unit_cents", uc)
            |> Insert.set("status", "active")
            |> Insert.set("skipped_cycles", 0)
            |> Insert.set("next_billing_at", "2026-02-01")
            |> Insert.insertAndGetId;
        {
            id = id, userId = uidOpt, customerEmail = em, productId = pid, variantId = vid,
            sellingPlanId = spid, quantity = Int32.max(1, qty), unitCents = uc,
            status = "active", skippedCycles = 0, nextBillingAt = "2026-02-01", createdAt = "now"
        }
    }

    def dbListSubsForUser(uid: Int64): List[SubscriptionContract] \ {Db, DbError} =
        Query.table("subscription_contracts") |> Query.whereEq("user_id", uid) |> Query.orderByDesc("id") |> Query.fetchAllWith(subFromRow)

    def dbListAllSubs(): List[SubscriptionContract] \ {Db, DbError} =
        Query.table("subscription_contracts") |> Query.orderByDesc("id") |> Query.fetchAllWith(subFromRow)

    def dbUpdateSubStatus(id: Int64, st: String): Option[SubscriptionContract] \ {Db, DbError} = {
        let _ = Update.table("subscription_contracts") |> Update.set("status", st) |> Update.whereEq("id", id) |> Update.execute;
        Query.table("subscription_contracts") |> Query.whereEq("id", id) |> Query.fetchOneWith(subFromRow)
    }

    def dbSkipSubCycle(id: Int64): Option[SubscriptionContract] \ {Db, DbError} =
        match Query.table("subscription_contracts") |> Query.whereEq("id", id) |> Query.fetchOneWith(subFromRow) {
            case None => None
            case Some(s) =>
                let nextSkip = s#skippedCycles + 1;
                let nextBill = "2026-0${Int32.min(9, 2 + nextSkip)}-01";
                let _ = Update.table("subscription_contracts")
                    |> Update.set("skipped_cycles", nextSkip)
                    |> Update.set("next_billing_at", nextBill)
                    |> Update.whereEq("id", id)
                    |> Update.execute;
                Query.table("subscription_contracts") |> Query.whereEq("id", id) |> Query.fetchOneWith(subFromRow)
        }
}
