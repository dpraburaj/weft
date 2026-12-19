pub mod Features.Auth.StoreCreditAndSegmentStore {
    use Features.Auth.StoreCreditAndSegmentStore
    use Shared.Domain
    use Shared.Domain.{CustomerInsight, CustomerSegment, StoreCreditEntry}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query

    ///
    /// Focused domain effect for Customer Store Credit ledgers and Dynamic Customer Segments.
    ///
    pub eff StoreCreditAndSegmentStore {
        def getStoreCreditBalance(userId: Int64): Int64
        def listStoreCreditLedger(userId: Int64): List[StoreCreditEntry]
        def adjustStoreCredit(userId: Int64, deltaCents: Int64, kind: String, note: String, actor: String): Result[String, StoreCreditEntry]
        def listSegments(): List[CustomerSegment]
        def createSegment(name: String, code: String, ruleKind: String, ruleValue: String, description: String): Int64
        def deleteSegment(id: Int64): Bool
    }

    ///
    /// Pure rule evaluator: filters `CustomerInsight` rows matching a `CustomerSegment`.
    ///
    pub def evaluateSegment(seg: CustomerSegment, insights: List[CustomerInsight]): List[CustomerInsight] =
        match seg#ruleKind {
            case "min_spent" =>
                let thresh = Int64.fromString(seg#ruleValue) |> Option.getWithDefault(0i64);
                List.filter(c -> c#lifetimeSpendCents >= thresh, insights)
            case "min_orders" =>
                let thresh = Int64.fromString(seg#ruleValue) |> Option.getWithDefault(1i64);
                List.filter(c -> c#orderCount >= thresh, insights)
            case "tag" =>
                let needle = String.toLowerCase(String.trim(seg#ruleValue));
                List.filter(c -> String.contains({substr = needle}, String.toLowerCase(c#tags)), insights)
            case "marketing_opt_in" =>
                List.filter(c -> c#marketingOptIn, insights)
            case "zero_orders" =>
                List.filter(c -> c#orderCount == 0i64, insights)
            case _ => insights
        }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - StoreCreditAndSegmentStore) =
        region rc {
            let ledgerRef = Ref.fresh(rc, (Nil: List[StoreCreditEntry]));
            let segsRef   = Ref.fresh(rc, Domain.defaultCustomerSegments());
            let nextLid   = Ref.fresh(rc, 1i64);
            let nextSid   = Ref.fresh(rc, 4i64);

            def balFor(uid: Int64): Int64 \ Read[rc] =
                match List.find(e -> e#userId == uid, Ref.get(ledgerRef)) {
                    case Some(e) => e#balanceAfterCents
                    case None    => 0i64
                };

            run {
                f()
            } with handler StoreCreditAndSegmentStore {
                def getStoreCreditBalance(uid, k) = k(balFor(uid))
                def listStoreCreditLedger(uid, k) = k(List.filter(e -> e#userId == uid, Ref.get(ledgerRef)))
                def adjustStoreCredit(uid, delta, kind, note, actor, k) = {
                    let cur = balFor(uid);
                    let nextBal = cur + delta;
                    if (nextBal < 0i64)
                        k(Err("Insufficient store credit balance"))
                    else {
                        let id = Ref.get(nextLid);
                        Ref.put(id + 1i64, nextLid);
                        let entry: StoreCreditEntry = {
                            id = id, userId = uid, deltaCents = delta, balanceAfterCents = nextBal,
                            kind = kind, note = note, actor = actor, createdAt = "2026-01-01"
                        };
                        Ref.transform(xs -> entry :: xs, ledgerRef);
                        k(Ok(entry))
                    }
                }
                def listSegments(k) = k(Ref.get(segsRef))
                def createSegment(name, code, ruleKind, ruleValue, desc, k) = {
                    let id = Ref.get(nextSid);
                    Ref.put(id + 1i64, nextSid);
                    let seg: CustomerSegment = {
                        id = id, name = name, code = code, ruleKind = ruleKind,
                        ruleValue = ruleValue, description = desc, createdAt = "2026-01-01"
                    };
                    Ref.transform(xs -> List.append(xs, seg :: Nil), segsRef);
                    k(id)
                }
                def deleteSegment(id, k) = {
                    let before = List.length(Ref.get(segsRef));
                    Ref.transform(xs -> List.filter(s -> s#id != id, xs), segsRef);
                    k(List.length(Ref.get(segsRef)) < before)
                }
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - StoreCreditAndSegmentStore) + {Db, DbError} =
        run {
            f()
        } with handler StoreCreditAndSegmentStore {
            def getStoreCreditBalance(uid, k)               = k(dbGetBalance(uid))
            def listStoreCreditLedger(uid, k)               = k(dbListLedger(uid))
            def adjustStoreCredit(uid, d, kn, nt, act, k)   = k(dbAdjustCredit(uid, d, kn, nt, act))
            def listSegments(k)                             = k(dbListSegments())
            def createSegment(nm, cd, rk, rv, ds, k)        = k(dbCreateSegment(nm, cd, rk, rv, ds))
            def deleteSegment(id, k)                        = k(dbDeleteSegment(id))
        }

    def entryFromRow(r: Row): StoreCreditEntry \ DbError = {
        id = Row.requireInt64("id", r),
        userId = Row.requireInt64("user_id", r),
        deltaCents = Row.requireInt64("delta_cents", r),
        balanceAfterCents = Row.requireInt64("balance_after_cents", r),
        kind = Row.requireString("kind", r),
        note = Row.requireString("note", r),
        actor = Row.requireString("actor", r),
        createdAt = Row.requireString("created_at", r)
    }

    def dbGetBalance(uid: Int64): Int64 \ {Db, DbError} =
        Query.table("store_credit_ledger")
            |> Query.columns("balance_after_cents" :: Nil)
            |> Query.whereEq("user_id", uid)
            |> Query.orderByDesc("id")
            |> Query.limit(1)
            |> Query.fetchOneWith(Row.requireInt64("balance_after_cents"))
            |> Option.getWithDefault(0i64)

    def dbListLedger(uid: Int64): List[StoreCreditEntry] \ {Db, DbError} =
        Query.table("store_credit_ledger")
            |> Query.whereEq("user_id", uid)
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(entryFromRow)

    def dbAdjustCredit(uid: Int64, delta: Int64, kind: String, note: String, actor: String): Result[String, StoreCreditEntry] \ {Db, DbError} = {
        let cur = dbGetBalance(uid);
        let nextBal = cur + delta;
        if (nextBal < 0i64)
            Err("Insufficient store credit balance")
        else {
            let id = Insert.table("store_credit_ledger")
                |> Insert.set("user_id", uid)
                |> Insert.set("delta_cents", delta)
                |> Insert.set("balance_after_cents", nextBal)
                |> Insert.set("kind", kind)
                |> Insert.set("note", note)
                |> Insert.set("actor", actor)
                |> Insert.insertAndGetId;
            Ok({
                id = id, userId = uid, deltaCents = delta, balanceAfterCents = nextBal,
                kind = kind, note = note, actor = actor, createdAt = "now"
            })
        }
    }

    def dbListSegments(): List[CustomerSegment] \ {Db, DbError} =
        Query.table("customer_segments")
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(r -> {
                id = Row.requireInt64("id", r),
                name = Row.requireString("name", r),
                code = Row.requireString("code", r),
                ruleKind = Row.requireString("rule_kind", r),
                ruleValue = Row.requireString("rule_value", r),
                description = Row.requireString("description", r),
                createdAt = Row.requireString("created_at", r)
            })

    def dbCreateSegment(name: String, code: String, ruleKind: String, ruleValue: String, desc: String): Int64 \ {Db, DbError} =
        Insert.table("customer_segments")
            |> Insert.set("name", name)
            |> Insert.set("code", code)
            |> Insert.set("rule_kind", ruleKind)
            |> Insert.set("rule_value", ruleValue)
            |> Insert.set("description", desc)
            |> Insert.insertAndGetId

    def dbDeleteSegment(id: Int64): Bool \ {Db, DbError} =
        Delete.table("customer_segments") |> Delete.whereEq("id", id) |> Delete.execute > 0
}
