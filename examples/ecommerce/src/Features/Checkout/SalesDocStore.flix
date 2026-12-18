pub mod Features.Checkout.SalesDocStore {
    use Features.Checkout.SalesDocStore
    use Shared.Domain.{CreditMemo, OrderEvent, OrderExtras, SalesInvoice}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update

    ///
    /// Focused domain effect for Enterprise Commerce formal Sales Documents:
    /// numbered Sales Invoices (`INV-*`) and Credit Memos (`CM-*`).
    ///
    pub eff SalesDocStore {
        def listInvoices(): List[SalesInvoice]
        def listInvoicesForOrder(orderId: Int64): List[SalesInvoice]
        def createInvoiceForOrder(orderId: Int64, subtotalCents: Int64, taxCents: Int64, shippingCents: Int64, totalCents: Int64): SalesInvoice
        def voidInvoice(invoiceId: Int64): Bool

        def listCreditMemos(): List[CreditMemo]
        def listCreditMemosForOrder(orderId: Int64): List[CreditMemo]
        def createCreditMemoForOrder(orderId: Int64, subtotalCents: Int64, adjPos: Int64, adjNeg: Int64, restock: Bool, reason: String): CreditMemo

        def setOrderBillingAndCurrency(
            orderId: Int64, currencyCode: String, exchangeRateBps: Int64,
            billingName: String, billingAddress: String, billingCity: String,
            billingRegion: String, billingPostalCode: String, billingCountry: String
        ): Unit
        def getOrderExtras(orderId: Int64): OrderExtras
        def addCustomerOrderComment(orderId: Int64, actor: String, message: String, visibleToCustomer: Bool): Unit
        def listCustomerVisibleEvents(orderId: Int64): List[OrderEvent]
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - SalesDocStore) =
        region rc {
            let initInvs: List[SalesInvoice] = Nil;
            let initMemos: List[CreditMemo] = Nil;
            let invoicesRef = Ref.fresh(rc, initInvs);
            let memosRef    = Ref.fresh(rc, initMemos);
            let extrasRef   = Ref.fresh(rc, Map.empty());
            let custEvRef   = Ref.fresh(rc, Nil);
            let nextInvId   = Ref.fresh(rc, 1i64);
            let nextMemoId  = Ref.fresh(rc, 1i64);
            let nextEvId    = Ref.fresh(rc, 1i64);
            run {
                f()
            } with handler SalesDocStore {
                def listInvoices(k) = k(Ref.get(invoicesRef))
                def listInvoicesForOrder(oid, k) =
                    k(List.filter(inv -> inv#orderId == oid, Ref.get(invoicesRef)))
                def createInvoiceForOrder(oid, subC, taxC, shipC, totC, k) = {
                    let id = Ref.get(nextInvId);
                    Ref.put(id + 1i64, nextInvId);
                    let inv: SalesInvoice = {
                        id            = id,
                        invoiceNumber = "INV-${10000i64 + id}",
                        orderId       = oid,
                        status        = "paid",
                        subtotalCents = subC,
                        taxCents      = taxC,
                        shippingCents = shipC,
                        totalCents    = totC,
                        createdAt     = "2026-01-01 00:00:00"
                    };
                    Ref.transform(xs -> inv :: xs, invoicesRef);
                    k(inv)
                }
                def voidInvoice(invId, k) = {
                    let exists = List.exists(inv -> inv#id == invId and inv#status != "voided", Ref.get(invoicesRef));
                    if (exists) {
                        Ref.transform(xs -> List.map(inv -> if (inv#id == invId) { status = "voided" | inv } else inv, xs), invoicesRef);
                        k(true)
                    } else k(false)
                }

                def listCreditMemos(k) = k(Ref.get(memosRef))
                def listCreditMemosForOrder(oid, k) =
                    k(List.filter(cm -> cm#orderId == oid, Ref.get(memosRef)))
                def createCreditMemoForOrder(oid, subC, adjPos, adjNeg, restock, reason, k) = {
                    let id = Ref.get(nextMemoId);
                    Ref.put(id + 1i64, nextMemoId);
                    let totalC = Int64.max(0i64, subC + adjPos - adjNeg);
                    let cm: CreditMemo = {
                        id                 = id,
                        memoNumber         = "CM-${10000i64 + id}",
                        orderId            = oid,
                        subtotalCents      = subC,
                        adjustmentPositive = adjPos,
                        adjustmentNegative = adjNeg,
                        totalCents         = totalC,
                        restock            = restock,
                        reason             = reason,
                        createdAt          = "2026-01-01 00:00:00"
                    };
                    Ref.transform(xs -> cm :: xs, memosRef);
                    k(cm)
                }
                def setOrderBillingAndCurrency(oid, cur, rate, bn, ba, bc, br, bp, bco, k) = {
                    let ex: OrderExtras = {
                        orderId = oid, currencyCode = cur, exchangeRateBps = rate,
                        billingName = bn, billingAddress = ba, billingCity = bc,
                        billingRegion = br, billingPostalCode = bp, billingCountry = bco
                    };
                    Ref.transform(m -> Map.insert(oid, ex, m), extrasRef);
                    k()
                }
                def getOrderExtras(oid, k) =
                    k(Map.get(oid, Ref.get(extrasRef)) |> Option.getWithDefault({
                        orderId = oid, currencyCode = "USD", exchangeRateBps = 10000i64,
                        billingName = "", billingAddress = "", billingCity = "",
                        billingRegion = "", billingPostalCode = "", billingCountry = ""
                    }))
                def addCustomerOrderComment(oid, actor, msg, vis, k) = {
                    if (vis) {
                        let eid = Ref.get(nextEvId);
                        Ref.put(eid + 1i64, nextEvId);
                        let ev: OrderEvent = {
                            id = eid, orderId = oid, eventType = "customer_comment",
                            message = msg, actor = actor, createdAt = "2026-01-01"
                        };
                        Ref.transform(xs -> ev :: xs, custEvRef)
                    } else ();
                    k()
                }
                def listCustomerVisibleEvents(oid, k) =
                    k(List.filter(e -> e#orderId == oid, Ref.get(custEvRef)))
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - SalesDocStore) + {Db, DbError} =
        run {
            f()
        } with handler SalesDocStore {
            def listInvoices(k) = k(dbListInvoices())
            def listInvoicesForOrder(oid, k) = k(dbListInvoicesForOrder(oid))
            def createInvoiceForOrder(oid, subC, taxC, shipC, totC, k) =
                k(dbCreateInvoiceForOrder(oid, subC, taxC, shipC, totC))
            def voidInvoice(invId, k) = k(dbVoidInvoice(invId))

            def listCreditMemos(k) = k(dbListCreditMemos())
            def listCreditMemosForOrder(oid, k) = k(dbListCreditMemosForOrder(oid))
            def createCreditMemoForOrder(oid, subC, adjPos, adjNeg, restock, reason, k) =
                k(dbCreateCreditMemoForOrder(oid, subC, adjPos, adjNeg, restock, reason))
            def setOrderBillingAndCurrency(oid, cur, rate, bn, ba, bc, br, bp, bco, k) = {
                dbSetOrderBillingAndCurrency(oid, cur, rate, bn, ba, bc, br, bp, bco);
                k()
            }
            def getOrderExtras(oid, k) = k(dbGetOrderExtras(oid))
            def addCustomerOrderComment(oid, act, msg, vis, k) = {
                dbAddCustomerOrderComment(oid, act, msg, vis);
                k()
            }
            def listCustomerVisibleEvents(oid, k) = k(dbListCustomerVisibleEvents(oid))
        }

    def rowToInvoice(r: Row): SalesInvoice \ DbError = {
        id            = Row.requireInt64("id", r),
        invoiceNumber = Row.requireString("invoice_number", r),
        orderId       = Row.requireInt64("order_id", r),
        status        = Row.requireString("status", r),
        subtotalCents = Row.requireInt64("subtotal_cents", r),
        taxCents      = Row.requireInt64("tax_cents", r),
        shippingCents = Row.requireInt64("shipping_cents", r),
        totalCents    = Row.requireInt64("total_cents", r),
        createdAt     = Row.requireString("created_at", r)
    }

    def rowToCreditMemo(r: Row): CreditMemo \ DbError = {
        id                 = Row.requireInt64("id", r),
        memoNumber         = Row.requireString("memo_number", r),
        orderId            = Row.requireInt64("order_id", r),
        subtotalCents      = Row.requireInt64("subtotal_cents", r),
        adjustmentPositive = Row.requireInt64("adjustment_positive", r),
        adjustmentNegative = Row.requireInt64("adjustment_negative", r),
        totalCents         = Row.requireInt64("total_cents", r),
        restock            = Row.requireInt("restock", r) != 0,
        reason             = Row.requireString("reason", r),
        createdAt          = Row.requireString("created_at", r)
    }

    def dbListInvoices(): List[SalesInvoice] \ {Db, DbError} =
        Query.table("sales_invoices")
            |> Query.orderByDesc("id")
            |> Query.limit(200)
            |> Query.fetchAllWith(rowToInvoice)

    def dbListInvoicesForOrder(oid: Int64): List[SalesInvoice] \ {Db, DbError} =
        Query.table("sales_invoices")
            |> Query.whereEq("order_id", oid)
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(rowToInvoice)

    def dbCreateInvoiceForOrder(oid: Int64, subC: Int64, taxC: Int64, shipC: Int64, totC: Int64): SalesInvoice \ {Db, DbError} = {
        let maxId = Db.queryOne("SELECT COALESCE(MAX(id), 0) AS m FROM sales_invoices", Nil)
            |> Option.flatMap(r -> Row.optionalInt64("m", r))
            |> Option.getWithDefault(0i64);
        let num = "INV-${10001i64 + maxId}";
        let id = Insert.table("sales_invoices")
            |> Insert.set("invoice_number", num)
            |> Insert.set("order_id", oid)
            |> Insert.set("status", "paid")
            |> Insert.set("subtotal_cents", subC)
            |> Insert.set("tax_cents", taxC)
            |> Insert.set("shipping_cents", shipC)
            |> Insert.set("total_cents", totC)
            |> Insert.insertAndGetId;
        Query.table("sales_invoices")
            |> Query.whereEq("id", id)
            |> Query.fetchOneWith(rowToInvoice)
            |> Option.getWithDefault({
                id = id, invoiceNumber = num, orderId = oid, status = "paid",
                subtotalCents = subC, taxCents = taxC, shippingCents = shipC, totalCents = totC,
                createdAt = ""
            })
    }

    def dbVoidInvoice(invId: Int64): Bool \ {Db, DbError} = {
        let n = Update.table("sales_invoices")
            |> Update.set("status", "voided")
            |> Update.whereEq("id", invId)
            |> Update.whereNeq("status", "voided")
            |> Update.execute;
        n > 0
    }

    def dbListCreditMemos(): List[CreditMemo] \ {Db, DbError} =
        Query.table("credit_memos")
            |> Query.orderByDesc("id")
            |> Query.limit(200)
            |> Query.fetchAllWith(rowToCreditMemo)

    def dbListCreditMemosForOrder(oid: Int64): List[CreditMemo] \ {Db, DbError} =
        Query.table("credit_memos")
            |> Query.whereEq("order_id", oid)
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(rowToCreditMemo)

    def dbCreateCreditMemoForOrder(oid: Int64, subC: Int64, adjPos: Int64, adjNeg: Int64, restock: Bool, reason: String): CreditMemo \ {Db, DbError} = {
        let maxId = Db.queryOne("SELECT COALESCE(MAX(id), 0) AS m FROM credit_memos", Nil)
            |> Option.flatMap(r -> Row.optionalInt64("m", r))
            |> Option.getWithDefault(0i64);
        let num = "CM-${10001i64 + maxId}";
        let totalC = Int64.max(0i64, subC + adjPos - adjNeg);
        let id = Insert.table("credit_memos")
            |> Insert.set("memo_number", num)
            |> Insert.set("order_id", oid)
            |> Insert.set("subtotal_cents", subC)
            |> Insert.set("adjustment_positive", adjPos)
            |> Insert.set("adjustment_negative", adjNeg)
            |> Insert.set("total_cents", totalC)
            |> Insert.set("restock", if (restock) 1 else 0)
            |> Insert.set("reason", reason)
            |> Insert.insertAndGetId;
        Query.table("credit_memos")
            |> Query.whereEq("id", id)
            |> Query.fetchOneWith(rowToCreditMemo)
            |> Option.getWithDefault({
                id = id, memoNumber = num, orderId = oid, subtotalCents = subC,
                adjustmentPositive = adjPos, adjustmentNegative = adjNeg, totalCents = totalC,
                restock = restock, reason = reason, createdAt = ""
            })
    }

    def dbSetOrderBillingAndCurrency(
        orderId: Int64, currencyCode: String, exchangeRateBps: Int64,
        bName: String, bAddr: String, bCity: String, bReg: String, bPost: String, bCountry: String
    ): Unit \ {Db, DbError} = {
        let _ = Update.table("orders")
            |> Update.set("currency_code", currencyCode)
            |> Update.set("exchange_rate_bps", exchangeRateBps)
            |> Update.set("billing_name", bName)
            |> Update.set("billing_address", bAddr)
            |> Update.set("billing_city", bCity)
            |> Update.set("billing_region", bReg)
            |> Update.set("billing_postal_code", bPost)
            |> Update.set("billing_country", bCountry)
            |> Update.whereEq("id", orderId)
            |> Update.execute;
        ()
    }

    def dbGetOrderExtras(orderId: Int64): OrderExtras \ {Db, DbError} =
        Query.table("orders")
            |> Query.columns("id" :: "currency_code" :: "exchange_rate_bps" :: "billing_name" :: "billing_address" :: "billing_city" :: "billing_region" :: "billing_postal_code" :: "billing_country" :: Nil)
            |> Query.whereEq("id", orderId)
            |> Query.fetchOneWith(r -> {
                orderId           = Row.requireInt64("id", r),
                currencyCode      = Row.requireString("currency_code", r),
                exchangeRateBps   = Row.requireInt64("exchange_rate_bps", r),
                billingName       = Row.requireString("billing_name", r),
                billingAddress    = Row.requireString("billing_address", r),
                billingCity       = Row.requireString("billing_city", r),
                billingRegion     = Row.requireString("billing_region", r),
                billingPostalCode = Row.requireString("billing_postal_code", r),
                billingCountry    = Row.requireString("billing_country", r)
            })
            |> Option.getWithDefault({
                orderId = orderId, currencyCode = "USD", exchangeRateBps = 10000i64,
                billingName = "", billingAddress = "", billingCity = "",
                billingRegion = "", billingPostalCode = "", billingCountry = ""
            })

    def dbAddCustomerOrderComment(orderId: Int64, actor: String, msg: String, visible: Bool): Unit \ {Db, DbError} = {
        let _ = Insert.table("order_events")
            |> Insert.set("order_id", orderId)
            |> Insert.set("event_type", if (visible) "customer_comment" else "note")
            |> Insert.set("message", msg)
            |> Insert.set("actor", actor)
            |> Insert.set("visible_to_customer", if (visible) 1 else 0)
            |> Insert.execute;
        ()
    }

    def dbListCustomerVisibleEvents(orderId: Int64): List[OrderEvent] \ {Db, DbError} =
        Query.table("order_events")
            |> Query.columns("id" :: "order_id" :: "event_type" :: "message" :: "actor" :: "created_at" :: Nil)
            |> Query.whereEq("order_id", orderId)
            |> Query.whereEq("visible_to_customer", 1)
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(r -> {
                id = Row.requireInt64("id", r), orderId = Row.requireInt64("order_id", r),
                eventType = Row.requireString("event_type", r), message = Row.requireString("message", r),
                actor = Row.requireString("actor", r), createdAt = Row.requireString("created_at", r)
            })
}
