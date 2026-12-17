pub mod Features.Checkout.WebhookStore {
    use Features.Checkout.WebhookStore
    use Shared.Domain.{WebhookDelivery, WebhookSubscription}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update

    ///
    /// Focused domain effect for outgoing HMAC-SHA256 webhook subscriptions & delivery audit logs.
    ///
    pub eff WebhookStore {
        def listWebhooks(): List[WebhookSubscription]
        def createWebhook(topic: String, targetUrl: String, secret: String): Int64
        def toggleWebhook(id: Int64): Bool
        def deleteWebhook(id: Int64): Bool
        def listWebhookDeliveries(limit: Int32): List[WebhookDelivery]
        def recordWebhookDelivery(subId: Int64, topic: String, targetUrl: String, statusCode: Int32, success: Bool, durationMs: Int64, preview: String): Unit
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - WebhookStore) =
        region rc {
            let webhooksRef = Ref.fresh(rc, Nil);
            let deliveriesRef = Ref.fresh(rc, Nil);
            let nextWhId = Ref.fresh(rc, 1i64);
            let nextDelId = Ref.fresh(rc, 1i64);
            run {
                f()
            } with handler WebhookStore {
                def listWebhooks(k) = k(Ref.get(webhooksRef))
                def createWebhook(topic, url, secret, k) = {
                    let id = Ref.get(nextWhId);
                    Ref.put(id + 1i64, nextWhId);
                    let w: WebhookSubscription = { id = id, topic = topic, targetUrl = url, secret = secret, active = true, createdAt = "2026-01-01" };
                    Ref.transform(xs -> w :: xs, webhooksRef);
                    k(id)
                }
                def toggleWebhook(id, k) = {
                    let exists = List.exists(w -> w#id == id, Ref.get(webhooksRef));
                    Ref.transform(xs -> List.map(w -> if (w#id == id) { active = not w#active | w } else w, xs), webhooksRef);
                    k(exists)
                }
                def deleteWebhook(id, k) = {
                    let before = List.length(Ref.get(webhooksRef));
                    Ref.transform(xs -> List.filter(w -> w#id != id, xs), webhooksRef);
                    k(List.length(Ref.get(webhooksRef)) < before)
                }
                def listWebhookDeliveries(lim, k) = k(List.take(lim, Ref.get(deliveriesRef)))
                def recordWebhookDelivery(sid, topic, url, code, ok, dur, prev, k) = {
                    let id = Ref.get(nextDelId);
                    Ref.put(id + 1i64, nextDelId);
                    let d: WebhookDelivery = {
                        id = id, subscriptionId = sid, topic = topic, targetUrl = url,
                        statusCode = code, success = ok, durationMs = dur,
                        payloadPreview = prev, createdAt = "2026-01-01"
                    };
                    Ref.transform(xs -> d :: xs, deliveriesRef);
                    k()
                }
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - WebhookStore) + {Db, DbError} =
        run {
            f()
        } with handler WebhookStore {
            def listWebhooks(k)                      = k(dbListWebhooks())
            def createWebhook(t, u, s, k)            = k(dbCreateWebhook(t, u, s))
            def toggleWebhook(id, k)                 = k(dbToggleWebhook(id))
            def deleteWebhook(id, k)                 = k(dbDeleteWebhook(id))
            def listWebhookDeliveries(lim, k)        = k(dbListWebhookDeliveries(lim))
            def recordWebhookDelivery(sid, t, u, sc, ok, d, p, k) = {
                dbRecordWebhookDelivery(sid, t, u, sc, ok, d, p);
                k()
            }
        }

    def dbListWebhooks(): List[WebhookSubscription] \ {Db, DbError} =
        Query.table("webhooks")
            |> Query.columns("id" :: "topic" :: "target_url" :: "secret" :: "active" :: "created_at" :: Nil)
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(r -> {
                id = Row.requireInt64("id", r), topic = Row.requireString("topic", r),
                targetUrl = Row.requireString("target_url", r), secret = Row.requireString("secret", r),
                active = Row.requireInt("active", r) != 0, createdAt = Row.requireString("created_at", r)
            })

    def dbCreateWebhook(topic: String, targetUrl: String, secret: String): Int64 \ {Db, DbError} =
        Insert.table("webhooks")
            |> Insert.set("topic", topic)
            |> Insert.set("target_url", targetUrl)
            |> Insert.set("secret", secret)
            |> Insert.set("active", 1)
            |> Insert.insertAndGetId

    def dbToggleWebhook(id: Int64): Bool \ {Db, DbError} = {
        let curOpt = Query.table("webhooks") |> Query.columns("active" :: Nil) |> Query.whereEq("id", id) |> Query.fetchOneWith(Row.requireInt("active"));
        match curOpt {
            case None => false
            case Some(cur) => Update.table("webhooks") |> Update.set("active", if (cur != 0) 0 else 1) |> Update.whereEq("id", id) |> Update.execute > 0
        }
    }

    def dbDeleteWebhook(id: Int64): Bool \ {Db, DbError} =
        Delete.table("webhooks") |> Delete.whereEq("id", id) |> Delete.execute > 0

    def dbListWebhookDeliveries(limit: Int32): List[WebhookDelivery] \ {Db, DbError} =
        Query.table("webhook_deliveries")
            |> Query.columns("id" :: "subscription_id" :: "topic" :: "target_url" :: "status_code" :: "success" :: "duration_ms" :: "payload_preview" :: "created_at" :: Nil)
            |> Query.orderByDesc("id")
            |> Query.limit(Int32.max(1, limit))
            |> Query.fetchAllWith(r -> {
                id = Row.requireInt64("id", r), subscriptionId = Row.requireInt64("subscription_id", r),
                topic = Row.requireString("topic", r), targetUrl = Row.requireString("target_url", r),
                statusCode = Row.requireInt("status_code", r), success = Row.requireInt("success", r) != 0,
                durationMs = Row.requireInt64("duration_ms", r), payloadPreview = Row.requireString("payload_preview", r),
                createdAt = Row.requireString("created_at", r)
            })

    def dbRecordWebhookDelivery(subId: Int64, topic: String, targetUrl: String, statusCode: Int32, success: Bool, durationMs: Int64, preview: String): Unit \ {Db, DbError} = {
        let _ = Insert.table("webhook_deliveries")
            |> Insert.set("subscription_id", subId)
            |> Insert.set("topic", topic)
            |> Insert.set("target_url", targetUrl)
            |> Insert.set("status_code", statusCode)
            |> Insert.set("success", if (success) 1 else 0)
            |> Insert.set("duration_ms", durationMs)
            |> Insert.set("payload_preview", preview)
            |> Insert.execute;
        ()
    }

}
