pub mod Features.Checkout.ReturnStore {
    use Features.Checkout.OrderStore
    use Features.Checkout.ReturnStore
    use Features.Payments.PaymentGateway
    use Shared.Domain.{RefundError, ReturnRequest}
    use Shared.Money
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.JobQueue
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use weft::Weft.Metrics
    use weft::Weft.PubSub
    use weft::Weft.Row
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update

    ///
    /// Focused domain effect for customer self-service Returns / RMA requests & merchant resolution.
    ///
    pub eff ReturnStore {
        def requestReturn(orderId: Int64, customerEmail: String, reason: String): Result[String, ReturnRequest]
        def listReturns(): List[ReturnRequest]
        def listReturnsForOrder(orderId: Int64): List[ReturnRequest]
        def resolveReturn(returnId: Int64, decision: String, refundCents: Int64, restock: Bool, resolutionNote: String, actor: String): Result[String, ReturnRequest]
    }

    pub def runWithDb(
        f: Unit -> a \ ef
    ): a \ (ef - ReturnStore) + {Db, DbError, PaymentGateway, JobQueue, PubSub, Metrics} =
        run {
            f()
        } with handler ReturnStore {
            def requestReturn(oid, em, rsn, k) = k(dbRequestReturn(oid, em, rsn))
            def listReturns(k)                 = k(dbListReturns())
            def listReturnsForOrder(oid, k)    = k(dbListReturnsForOrder(oid))
            def resolveReturn(rid, dec, amt, rst, note, act, k) =
                k(dbResolveReturn(rid, dec, amt, rst, note, act))
        }

    def decodeReturn(r: Row): ReturnRequest \ DbError = {
        id             = Row.requireInt64("id", r),
        orderId        = Row.requireInt64("order_id", r),
        orderNumber    = Row.requireString("order_number", r),
        customerEmail  = Row.requireString("customer_email", r),
        reason         = Row.requireString("reason", r),
        status         = Row.requireString("status", r),
        refundCents    = Row.requireInt64("refund_cents", r),
        restock        = Row.requireInt("restock", r) != 0,
        resolutionNote = Row.requireString("resolution_note", r),
        createdAt      = Row.requireString("created_at", r)
    }

    def dbFindReturnById(rid: Int64): Option[ReturnRequest] \ {Db, DbError} =
        Query.tableAs("return_requests", "rr")
            |> Query.columns("rr.id" :: "rr.order_id" :: "o.order_number" :: "rr.customer_email" :: "rr.reason" :: "rr.status" :: "rr.refund_cents" :: "rr.restock" :: "rr.resolution_note" :: "rr.created_at" :: Nil)
            |> Query.innerJoin("orders o", "o.id = rr.order_id")
            |> Query.whereEq("rr.id", rid)
            |> Query.fetchOneWith(decodeReturn)

    def dbRequestReturn(orderId: Int64, customerEmail: String, reason: String): Result[String, ReturnRequest] \ {Db, DbError, JobQueue} =
        Db.transactionResult(() -> {
            match OrderStore.dbFindOrderById(orderId) {
                case None => Err("Order #${orderId} not found")
                case Some(ord) =>
                    let rid = Insert.table("return_requests")
                        |> Insert.set("order_id", orderId)
                        |> Insert.set("customer_email", customerEmail)
                        |> Insert.set("reason", String.trim(reason))
                        |> Insert.set("status", "requested")
                        |> Insert.set("refund_cents", 0i64)
                        |> Insert.set("restock", 1)
                        |> Insert.set("resolution_note", "")
                        |> Insert.insertAndGetId;
                    OrderStore.dbLogEvent(orderId, "return_requested", "Customer requested return #${rid}: ${reason}", customerEmail);
                    OrderStore.dbEnqueueWebhooksForTopic("returns/requested", JObject(Map#{
                        "returnId"    => ToJson.toJson(rid),
                        "orderNumber" => JString(ord#orderNumber),
                        "email"       => JString(customerEmail),
                        "reason"      => JString(reason)
                    }));
                    match dbFindReturnById(rid) {
                        case Some(rr) => Ok(rr)
                        case None     => Err("Failed to load return request")
                    }
            }
        })

    def dbListReturns(): List[ReturnRequest] \ {Db, DbError} =
        Query.tableAs("return_requests", "rr")
            |> Query.columns("rr.id" :: "rr.order_id" :: "o.order_number" :: "rr.customer_email" :: "rr.reason" :: "rr.status" :: "rr.refund_cents" :: "rr.restock" :: "rr.resolution_note" :: "rr.created_at" :: Nil)
            |> Query.innerJoin("orders o", "o.id = rr.order_id")
            |> Query.orderByDesc("rr.id")
            |> Query.fetchAllWith(decodeReturn)

    def dbListReturnsForOrder(orderId: Int64): List[ReturnRequest] \ {Db, DbError} =
        Query.tableAs("return_requests", "rr")
            |> Query.columns("rr.id" :: "rr.order_id" :: "o.order_number" :: "rr.customer_email" :: "rr.reason" :: "rr.status" :: "rr.refund_cents" :: "rr.restock" :: "rr.resolution_note" :: "rr.created_at" :: Nil)
            |> Query.innerJoin("orders o", "o.id = rr.order_id")
            |> Query.whereEq("rr.order_id", orderId)
            |> Query.orderByDesc("rr.id")
            |> Query.fetchAllWith(decodeReturn)

    def dbResolveReturn(
        returnId: Int64,
        decision: String,
        refundCents: Int64,
        restock: Bool,
        resolutionNote: String,
        actor: String
    ): Result[String, ReturnRequest] \ {Db, DbError, PaymentGateway, JobQueue, PubSub, Metrics} =
        match dbFindReturnById(returnId) {
            case None => Err("Return request #${returnId} not found")
            case Some(rr) =>
                if (decision == "approve" and refundCents > 0i64) {
                    let rstType = if (restock) "return" else "no_restock";
                    match OrderStore.dbCreateRefund(rr#orderId, refundCents, rstType, "RMA #${returnId}: ${resolutionNote}", actor) {
                        case Err(e) => Err("Return refund failed: ${refundErrMsg(e)}")
                        case Ok(_) =>
                            let _ = Update.table("return_requests")
                                |> Update.set("status", "refunded")
                                |> Update.set("refund_cents", refundCents)
                                |> Update.set("restock", if (restock) 1 else 0)
                                |> Update.set("resolution_note", resolutionNote)
                                |> Update.whereEq("id", returnId)
                                |> Update.execute;
                            dispatchReturnStatusEmail(rr, "refunded", resolutionNote);
                            match dbFindReturnById(returnId) {
                                case Some(u) => Ok(u)
                                case None    => Err("Failed to reload return request")
                            }
                    }
                } else {
                    let nextSt = if (decision == "approve") "approved" else "rejected";
                    let _ = Update.table("return_requests")
                        |> Update.set("status", nextSt)
                        |> Update.set("restock", if (restock) 1 else 0)
                        |> Update.set("resolution_note", resolutionNote)
                        |> Update.whereEq("id", returnId)
                        |> Update.execute;
                    OrderStore.dbLogEvent(rr#orderId, "return_${nextSt}", "Return #${returnId} ${nextSt}: ${resolutionNote}", actor);
                    dispatchReturnStatusEmail(rr, nextSt, resolutionNote);
                    match dbFindReturnById(returnId) {
                        case Some(u) => Ok(u)
                        case None    => Err("Failed to reload return request")
                    }
                }
        }

    def refundErrMsg(e: RefundError): String = match e {
        case RefundError.OrderNotFound(id)           => "Order #${id} not found"
        case RefundError.InvalidAmount(m)            => m
        case RefundError.ExceedsRefundableBalance(r) => "Exceeds remaining balance (${Money.formatCents(r)})"
        case RefundError.AlreadyRefunded             => "Order already fully refunded"
    }

    def dispatchReturnStatusEmail(rr: ReturnRequest, status: String, note: String): Unit \ JobQueue = {
        let _ = JobQueue.dispatch("return.status_email", JObject(Map#{
            "email"       => JString(rr#customerEmail),
            "orderNumber" => JString(rr#orderNumber),
            "status"      => JString(status),
            "note"        => JString(note)
        }));
        ()
    }

}
