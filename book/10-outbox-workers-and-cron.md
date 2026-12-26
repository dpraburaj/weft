[← Chapter 09](09-webhooks-and-reconciliation.md) · [Table of Contents](README.md) · [Next: Chapter 11 →](11-admin-console.md)

*Part III · Async Work, Backoffice & Contracts · Chapter 10*

# The Dual-Write Fallacy & the Transactional Outbox

> *Whenever a business event must update your database and notify the outside world, you do not have a messaging problem—you have a transaction boundary problem.*

An order just succeeded in SQL. Two things need to happen next: your customer expects a confirmation email, and the merchant's warehouse ERP expects an HMAC-signed `order.confirmed` webhook.

The most common way engineers implement those two side effects is also one of the most reliable sources of silent production data loss. Either they perform the network calls **synchronously inside the HTTP request** (so a slow SMTP relay or hung ERP server stalls `/checkout` for thirty seconds and turns a completed payment into a `504 Gateway Timeout`), or they reach for an external Redis / RabbitMQ queue and write a **dual write**:

```text
// Dual-Write Attempt A: Commit SQL first, then enqueue in Redis
db.commit(order)
// <--- What if the process is OOM-killed, deployed, or loses Redis TCP right here?
redis.lpush("jobs", orderConfirmedPayload)
```

If the process dies or the network blips on that single line between `db.commit` and `redis.lpush`, the order row is committed, the customer's card was charged, and the confirmation email and warehouse shipment webhook **vanish forever**. Reversing the two lines (`redis.lpush` before `db.commit`) is worse: a fast Redis worker picks up the job in two milliseconds, queries SQL before `db.commit` finishes (or after `db.commit` fails), and either crashes on a missing order or emails a receipt for a rolled-back purchase.

Distributed-systems literature has a clean, battle-tested answer to the dual-write fallacy: the **Transactional Outbox**. Instead of coordinating two independent storage engines without two-phase commit, you write the outgoing job **into a table inside the exact same relational database and transaction** as your domain mutation.

Weft builds the Transactional Outbox directly into `Weft.JobQueue`, `Weft.JobStore`, `Weft.JobWorker`, and `Weft.Scheduler`—giving you durable background jobs, exponential-backoff retries, multi-node concurrency, cron schedules, and deterministic `<50ms` test draining without deploying a second infrastructure daemon.

---

## 1. Atomic Enqueueing Inside `Db.transactionHttp`

Look back at Step 4 of `OrderStore.placeOrder` in [`book/app/src/Features/Checkout.flix`](app/src/Features/Checkout.flix):

```flix
let oid = TableCodec.insertRow(tc, draft) |> Insert.insertAndGetId;
let ordNum = "WD-${1000i64 + oid}";
let _ = Table.update(TableCodec.toTable(tc))
    |> Col.setUpdate(Col.text("order_number"), ordNum)
    |> Update.whereEq("id", SqlValue.int64(oid))
    |> Update.execute;
let saved = { id = oid, orderNumber = ordNum | draft };

// Transactional Outbox: commits or rolls back WITH the orders row
let _ = JobQueue.dispatchUnique(
    "order-confirm-${oid}",
    "order.confirmed",
    JObject(Map#{
        "orderId"       => ToJson.toJson(oid),
        "orderNumber"   => JString(ordNum),
        "customerEmail" => JString(email),
        "totalCents"    => ToJson.toJson(saved#totalCents)
    })
);
Ok(saved)
```

Trace why the dual-write gap is now physically impossible:

```mermaid
flowchart LR
    TX["Db.transactionHttp"] --> O["INSERT INTO orders"]
    TX --> J["INSERT INTO _weft_jobs"]
    O --> C["Single Atomic SQL COMMIT"]
    J --> C
    C --> W["JobWorker Claims & Delivers"]
```

When `JobQueue.runWithDb` handles `JobQueue`:
1. `JobQueue.dispatchTypedUnique("order-confirm-${oid}", orderConfirmedJob(), payload)` encodes `payload` with the contract's `Codec` and executes a parameterized `INSERT INTO _weft_jobs` **sharing the active JDBC connection** of `Db.transactionHttp`.
2. Until the outer transaction commits, no background worker can see the uncommitted `_weft_jobs` row—so a worker can **never** race ahead and query an order before `orders` is visible.
3. If the transaction rolls back for any reason, the `_weft_jobs` row vanishes alongside the `orders` row. If the transaction commits, **both** rows hit stable WAL storage atomically.
4. `dispatchTypedUnique` attaches a deduplication key (`"order-confirm-${oid}"`), guaranteeing at most one active job per order even if upstream enqueue logic runs twice.

---

## 2. Typed Job Contracts & Effect-Polymorphic Workers (`JobContract` + `JobWorker.Registry`)

Once `_weft_jobs` holds our committed work, how should background workers execute it without relying on untyped string names and manual JSON decoding?

In Weft, **`JobContract[p]`** pairs a job kind, queue, retry policy, and `Codec[p]` into one value—mirroring `Endpoint[inp, out]` for async work—and **`JobWorker.Registry[ef]` is polymorphic in the effects its handlers require**. Look at `Checkout.registerJobs` in `Features/Checkout.flix`:

```flix
pub def orderConfirmedJob(): JobContract[OrderConfirmedPayload] =
    JobContract.make("order.confirmed", orderConfirmedCodec())
        |> JobContract.withSummary("Send confirmation email and signed ERP webhook")

pub def registerJobs(
    outgoingWebhookUrl: String,
    outgoingSecret: String,
    reg: Registry[ef]
): Registry[ef + {Mailer, HttpClient, Clock, JobError}] =
    reg |> JobWorker.implement(orderConfirmedJob(), payload -> {
        let mail = Email.make("orders@weftdesk.dev", payload#customerEmail, "Order ${payload#orderNumber} confirmed")
            |> Email.withText("Thank you for your Weft Desk order ${payload#orderNumber}.");
        MailError.runToJobError(() -> {
            let _ = Mailer.send(mail);
            ()
        });

        let payloadJson = JobContract.encodePayload(orderConfirmedJob(), payload);
        let rawJson = Json.toCompactString(payloadJson);
        let sig = Crypto.hmacSha256Hex(outgoingSecret, rawJson);
        let req = HttpClient.postJsonReq(outgoingWebhookUrl, payloadJson)
            |> HttpClient.withHeader("X-Weft-Signature", sig)
            |> HttpClient.withHeader("X-Weft-Timestamp", "${Clock.now()}");
        let _ = HttpClient.send(req);
        ()
    })
```

Read that type signature carefully: `Registry[ef + {Mailer, HttpClient, Clock, JobError}]`.
- **Single contract, five jobs:** `orderConfirmedJob()` drives `JobQueue.dispatchTypedUnique`, `JobWorker.implement`, startup handler coverage checks (`JobWorker.assertCoverage`), generative payload fuzzing (`ContractFuzz.assertJobRegistryContracts`), and validated operator enqueue/replay forms in `Weft.Admin.Ops`.
- In **production (`Main.flix`)**, we satisfy `Mailer` with `Mailer.runWithResend(apiKey)` (or `Mailer.runLogging`), `HttpClient` with `HttpClient.runWithJdkClient(jdkHttp)`, and `JobStore` with `JobStore.runWithDb`—plus `JobWorker.runNextTraced` to restore the originating HTTP request's W3C `traceparent` automatically.
- In **automated tests (`Tests.flix`)**, `DbTest.drainJobsRecording` satisfies `Mailer` and `HttpClient` with pure recording handlers that capture every dispatched `Email` and outbound `ClientRequest` into two lists—zero network sockets opened.

> [!TIP]
> **How Workers Coordinate Across Nodes (`SKIP LOCKED`, Backoff & Stale Leases)**
> Under the hood, `JobWorker.runNext` and `JobStore.runWithDb` solve three operational problems that trip up homemade SQL polling loops:
>
> 1. **Lock-free multi-worker claiming:** On PostgreSQL, claiming the next runnable job uses `SELECT ... FROM _weft_jobs WHERE status = 'queued' AND run_at <= ? ORDER BY run_at ASC LIMIT 1 FOR UPDATE SKIP LOCKED`, transitioning it atomically to `running` with a worker lease timestamp. Four application containers running `JobWorker.withConcurrency(2)` process eight jobs in parallel without ever claiming the same row or blocking each other on row locks. (On SQLite WAL, Weft uses an atomic immediate-mode compare-and-claim update.)
> 2. **Exponential backoff & dead-letter isolation:** When a handler raises `JobError.fail(...)` (for instance, `MailError.runToJobError` on a transient `503` from Resend, or an ERP webhook returning HTTP `502` in `examples/ecommerce`'s `CheckoutJobs.flix`), `JobWorker` records the error message, increments `attempts`, schedules `run_at` further in the future with exponential backoff, and transitions exhausted jobs (`attempts >= maxAttempts`) to `dead` so one poison message never starves healthy traffic.
> 3. **Crash recovery (`JobWorker.reclaimStale`):** If a container is hard-killed (`SIGKILL`) while a job is `running`, its lease expires and `reclaimStale(300000i64)` returns the job to `queued` automatically.

> [!IMPORTANT]
> **Split Independent External Side Effects into Separate Job Kinds in Production**
> In our compact `book/app/` example, one `"order.confirmed"` handler sends both the customer email and the outbound ERP webhook so you can see both `Mailer` and `HttpClient` in twenty lines.
>
> Notice how [`examples/ecommerce/src/Features/Checkout/CheckoutJobs.flix`](../examples/ecommerce/src/Features/Checkout/CheckoutJobs.flix) refines this for real production scale: it enqueues `"order.confirmation_email"` and `"webhook.deliver"` as **two independent outbox jobs** inside the checkout transaction. Why? Because if the customer's email succeeds in 80 ms while the merchant's ERP server is down for ten minutes, retrying `"webhook.deliver"` three times will never send the customer three duplicate confirmation emails. Always give each external side effect its own retry unit.

---

## 3. Draining the Outbox Deterministically in Tests

Sleep-based async tests (`Thread.sleep(1000)` waiting for a background thread to poll SQL) are slow when they pass and flaky on busy CI runners when they fail.

Because `JobWorker.startBackground` is only started in `main()`—never inside `wireSqliteApp` or `DeskApp.build`—your tests control time and worker execution explicitly via `DbTest.drainJobsRecording`:

```flix
@Test
pub def testStrictSqliteSchemaDriftAndTransactionalOutboxDrain(): Unit \ {IO, Assert} =
    DbTest.withTempWalDb("weft-desk-outbox", 2, db -> region rc {
        ...
        let chk = TestSession.postForm("/checkout",
            ("email", "buyer@example.com") :: ("payment_token", "tok_visa_ok") :: Nil,
            ioApp, s);
        TestAssert.redirectsTo("/orders/1", chk);

        let reg = JobWorker.emptyRegistry()
            |> Checkout.registerJobs("https://erp.example.com/hooks/orders", "whsec_outbox_123");
        let (emails, webhookReqs) = DbTest.drainJobsRecording(db, reg);

        TestAssert.eq("Confirmation email sent from outbox", 1, List.length(emails));
        TestAssert.eq("Signed outgoing webhook sent from outbox", 1, List.length(webhookReqs))
    })
```

`drainJobsRecording` steps through `_weft_jobs` synchronously on the test thread until the queue is empty, returning every recorded `Email` and `ClientRequest` for exact header, body, and HMAC assertions in **~34 milliseconds**.

---

## 4. Persistent Periodic Tasks (`Weft.Scheduler`)

Cron jobs configured in external OS crontabs or Kubernetes `CronJob` YAML drift away from application code and cannot reuse your domain effects directly. `Weft.Scheduler` lets you declare interval and UTC cron tasks as typed Flix values inside `App.flix`:

```flix
pub def maintenanceScheduler(): Scheduler[{SessionStore, RateLimiter, JobStore, Clock}] =
    Scheduler.empty()
        |> Scheduler.task("prune_expired_sessions", Schedule.everyMinutes(15), () -> {
            let _ = SessionStore.pruneExpired(Clock.now());
            ()
        })
        |> Scheduler.task("prune_expired_rate_limits", Schedule.everyMinutes(15), () -> {
            let _ = RateLimiter.pruneExpired(Clock.now());
            ()
        })
```

When driven by `ScheduleStore.runWithDb` in `Main.flix`, `_weft_schedules` persists each named task's `last_run_at` and `next_run_at` in SQL. Even if you run four replicas of your server behind a load balancer, only the replica that atomically advances `next_run_at` executes the 15-minute prune tick—and in pure unit tests, advancing `TestEffects.runManualClock` lets you verify a nightly or weekly cron schedule without waiting a single millisecond of real time.

### What We Subtracted
- **External message-broker infrastructure (Redis/RabbitMQ) for transactional app jobs**, replaced by SQL-backed `JobQueue` + `JobStore`.
- **Dual-write message-loss windows**, closed by enqueueing inside `Db.transactionHttp`.
- **Flaky `Thread.sleep` worker tests**, replaced by synchronous `DbTest.drainJobsRecording`.

Now that orders, payments, and background jobs are running reliably, operators need a rich backoffice to inspect products, search orders, ship packages, and monitor `_weft_jobs`—without opening a backdoor around our domain invariants. That is Chapter 11.

---

[← Chapter 09](09-webhooks-and-reconciliation.md) · [Table of Contents](README.md) · [Next: Chapter 11 →](11-admin-console.md)
