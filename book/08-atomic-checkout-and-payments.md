[← Chapter 07](07-carts-pricing-and-guards.md) · [Table of Contents](README.md) · [Next: Chapter 09 →](09-webhooks-and-reconciliation.md)

*Part II · Identity, State & Money · Chapter 08*

# Atomic Checkout, Idempotency & Pluggable Payment Effects

> *At the boundary where money changes hands and inventory leaves the shelf, "almost atomic" is another word for corrupted books.*

Checkout is the crucible of a web architecture. Every shortcut that seemed harmless in a read-heavy blog or catalog page fails under pressure the moment a customer taps **Pay Now**:

- **The Double-Tap Duplicate:** A commuter on high-latency train Wi-Fi taps **Pay Now**, waits three seconds with no response, and taps it again. Without idempotency, your server charges their Visa card twice and creates two orders.
- **The Ghosted-Inventory Bug:** Your handler decrements `products.stock` from `10` to `0` in SQL, calls the payment gateway, and receives `"Card declined — insufficient funds"`. Your error branch returns `422` to the user—and forgets to compensate the SQL update. All ten units vanish from your store without a single dollar collected.
- **The Last-Unit Race:** Two shoppers both added the final DAC to their carts five minutes ago. Both submit `/checkout` within ten milliseconds of each other. If your code does `SELECT stock` in application memory followed by an unconditional `INSERT INTO orders`, both checkouts succeed and your warehouse owes two boxes from one unit of physical stock.
- **The Hardwired SDK:** Your `OrderService` imports Stripe's HTTP client directly, scattering `sk_test_...` mocks and network stubs across forty unrelated order, fulfillment, and analytics tests.

In [`Features.Checkout`](app/src/Features/Checkout.flix), we solve all four problems in ~80 lines of direct-style Flix by combining **a provider-agnostic `PaymentGateway` effect**, **idempotency keys**, and **savepoint-aware `Db.transactionHttp`**.

---

## 1. Ports & Adapters Without Ceremony: `eff PaymentGateway`

Alistair Cockburn's **Hexagonal Architecture (Ports and Adapters)** has one timeless goal: *keep business rules ignorant of external vendors so the core can be driven equally by users, automated tests, or alternative adapters.*

In class-based languages, hexagonal architecture earned an unfortunate reputation for ceremony—interfaces, adapter classes, DTO translators, and DI module wiring files. In Flix, a port is a ten-line `eff` declaration:

```flix
pub type alias ChargeReceipt = {
    gatewayRef      = String,
    financialStatus = String   // "paid" | "authorized"
}

pub type alias WebhookEvent = {
    eventType  = String,
    gatewayRef = String,
    orderId    = Int64
}

pub eff PaymentGateway {
    def charge(amountCents: Int64, token: String, idempotencyKey: String): Result[String, ChargeReceipt]
    def verifyWebhook(rawBody: String, signatureHeader: String): Result[String, WebhookEvent]
}
```

Look at what `OrderStore` depends on: **only `PaymentGateway`, `ChargeReceipt`, and `WebhookEvent`**. Nowhere in `OrderStore` do the words `Stripe`, `Razorpay`, `HttpClient`, or `IO` appear.

For local development and dual-mode tests, `runSandboxGateway` provides deterministic magic payment tokens (`tok_visa_ok` → `"paid"`, `tok_authorize_only` → `"authorized"`, `tok_declined` → `Err("Card was declined by issuer")`) with zero network calls:

```flix
pub def runSandboxGateway(webhookSecret: String, f: Unit -> a \ ef): a \ (ef - PaymentGateway) =
    region rc {
        let seqRef = Ref.fresh(rc, 1000i64);
        run {
            f()
        } with handler PaymentGateway {
            def charge(_amountCents, token, _idemKey, k) = {
                let n = Ref.get(seqRef);
                Ref.put(n + 1i64, seqRef);
                if (token == "tok_declined")
                    k(Err("Card was declined by issuer"))
                else if (token == "tok_authorize_only")
                    k(Ok({ gatewayRef = "pay_auth_${n}", financialStatus = "authorized" }))
                else
                    k(Ok({ gatewayRef = "pay_ok_${n}", financialStatus = "paid" }))
            }
            def verifyWebhook(rawBody, sigHex, k) = ...
        }
    }
```

When you scale to real payment processors—as in [`examples/ecommerce/src/Features/Payments/`](../examples/ecommerce/src/Features/Payments/PaymentGateway.flix)—each provider (`StripeDriver`, `RazorpayDriver`, `GenericHttpDriver`, `PaymentGateway.runManual`) is simply an alternative handler function `(ef - PaymentGateway) + HttpClient` plugged into `Main.flix` via a five-line `match` on `PAYMENT_PROVIDER`. Your checkout transaction, refund rules, admin modals, and 139 E2E tests do not change by a single character.

---

## 2. Anatomy of an Atomic, Idempotent Checkout Transaction

Now study `OrderStore.placeOrder` inside `Checkout.runWithDb` ([`book/app/src/Features/Checkout.flix`](app/src/Features/Checkout.flix)):

```flix
def placeOrder(email, pid, qty, promo, payTok, idemKey, k) = {
    let tc = Schema.ordersTable();
    let res = Db.transactionHttp(() -> {
        // Step 1: Idempotency short-circuit
        let existing = if (String.isEmpty(idemKey)) None
            else TableCodec.read(tc)
                |> Query.whereEq("idempotency_key", SqlValue.text(idemKey))
                |> TableCodec.fetchOne(tc);
        match existing {
            case Some(prev) => Ok(prev)
            case None =>
                match CatalogStore.findById(pid) {
                    case None => Err(PlaceOrderError.ProductNotFound)
                    case Some(prod) =>
                        // Step 2: Reserve stock BEFORE calling the external gateway
                        if (not CatalogStore.deductStock(pid, qty))
                            Err(PlaceOrderError.InsufficientStock(prod#stock))
                        else {
                            let totals = Domain.computeTotals(prod#priceCents, qty, promo);
                            // Step 3: Authorize / capture payment
                            match PaymentGateway.charge(totals#totalCents, payTok, idemKey) {
                                case Err(msg) =>
                                    // Abort transaction so Step 2 rolls back atomically
                                    HttpError.unprocessable(msg)
                                case Ok(receipt) =>
                                    // Step 4: Persist Order + Transactional Outbox job together
                                    let oid = TableCodec.insertRow(tc, draft) |> Insert.insertAndGetId;
                                    let ordNum = "WD-${1000i64 + oid}";
                                    let _ = Table.update(TableCodec.toTable(tc))
                                        |> Col.setUpdate(Col.text("order_number"), ordNum)
                                        |> Update.whereEq("id", SqlValue.int64(oid))
                                        |> Update.execute;
                                    let saved = { id = oid, orderNumber = ordNum | draft };
                                    let _ = JobQueue.dispatchUnique("order-confirm-${oid}", "order.confirmed", ...);
                                    Ok(saved)
                            }
                        }
                }
        }
    });
    k(res)
}
```

Every ordering choice in those four steps exists to close a specific race or failure window:

```mermaid
sequenceDiagram
    participant C as Shopper
    participant TX as Db.transactionHttp
    participant S as CatalogStore (SQL)
    participant PG as PaymentGateway
    participant Q as JobQueue (Outbox)

    C->>TX: POST /checkout (idempotency_key, payment_token)
    TX->>S: Lookup idempotency_key (return existing Order if replay)
    TX->>S: deductStock(productId, qty)
    alt Stock < qty
        S-->>TX: false
        TX-->>C: 409 Conflict (Card never charged; cart intact)
    else Stock reserved
        TX->>PG: charge(totalCents, token, idempotencyKey)
        alt Card declined
            PG-->>TX: Err("Card was declined")
            Note over TX,S: HttpError.unprocessable aborts TX -> ROLLBACK stock
            TX-->>C: 422 Unprocessable Entity (Stock restored; cart intact)
        else Payment succeeded or authorized
            PG-->>TX: Ok(receipt)
            TX->>S: INSERT INTO orders
            TX->>Q: INSERT INTO _weft_jobs (order.confirmed)
            Note over TX,Q: Atomic COMMIT of stock, order, and outbox job
            TX-->>C: 303 See Other -> /orders/:id
        end
    end
```

### Why Step 2 (Stock Reservation) Must Precede Step 3 (Charging the Card)

Imagine reversing Steps 2 and 3—charging the customer's credit card *first*, and only then checking whether inventory is still available. When two shoppers race for the last unit, both credit cards get charged real money, one SQL stock update fails, and now your error handler has to issue an immediate emergency refund over the network (which can itself time out).

Reserving stock inside the database transaction *before* calling `PaymentGateway.charge` means:
- If stock was depleted milliseconds earlier, `deductStock` returns `false`, `PaymentGateway.charge` is **never called**, and the shopper receives a clean `409 Conflict` with zero money touched.
- If stock *is* available, the database holds that reservation while `PaymentGateway.charge` runs (forwarding `idempotencyKey` upstream to Stripe/Razorpay as well so network retries to the PSP never double-charge).
- If `PaymentGateway.charge` declines, raising `HttpError.unprocessable(msg)` inside `Db.transactionHttp` **rolls back the entire SQL transaction automatically**, releasing the reserved stock back to `10`.

> [!TIP]
> **How `Db.transactionHttp` Works Even Inside Rollback Test Sessions**
> Standard JDBC `conn.setAutoCommit(false)` / `conn.rollback()` breaks if you nest one transaction inside another—or if your entire E2E test runs inside an outer PostgreSQL rollback session (`DbTest.withPostgresRollbackSession`).
>
> `Weft.Db` tracks transaction depth per connection automatically:
> - At depth `0`, `Db.transactionHttp` begins a top-level SQL transaction (`BEGIN` / `COMMIT` / `ROLLBACK`).
> - At depth `> 0`, `Db.transactionHttp` issues a named SQL savepoint (`SAVEPOINT _weft_sp_1`), releasing it on normal completion and executing `ROLLBACK TO SAVEPOINT _weft_sp_1` whenever `DbError` *or* `HttpError` is raised inside the block—before re-raising `HttpError` to `Middleware.errorNegotiated`.
>
> That is why `test0302DeclinedCardRollsBackStock` works identically whether running against pure in-memory `Ref`s, a file-backed SQLite WAL database, or a PostgreSQL rollback test session.

> [!IMPORTANT]
> **Connection Pool Sizing When Calling External Gateways Inside Transactions**
> Calling `PaymentGateway.charge` inside `Db.transactionHttp` keeps stock reservation and order creation simple and atomic, at one operational cost: the JDBC connection remains checked out for the ~150–400 ms duration of the PSP HTTP call.
>
> Always set a bounded timeout on your payment `HttpClient` (e.g., `HttpClient.withTimeoutMs(8000i64)`) so a hung upstream gateway can never hold database connections indefinitely. At flash-sale volumes (thousands of concurrent checkouts per second), split reservation into an explicit two-phase `inventory_reservations` row with a 5-minute TTL expired by `Weft.Scheduler`, keeping each SQL transaction under 2 ms.

---

## 3. Preserving User Recovery on Checkout Failure

Look at the HTTP route handler `placeCheckoutHandler` in `Features/Checkout.flix`:

```flix
match OrderStore.placeOrder(email, p#id, qty, promo, payTok, idemKey) {
    case Ok(ord) =>
        Session.remove("cart_pid");
        Session.remove("cart_qty");
        Session.remove("cart_promo");
        Response.seeOther("/orders/${ord#id}")
    case Err(PlaceOrderError.ProductNotFound) =>
        HttpError.notFound("Product not found")
    case Err(PlaceOrderError.InsufficientStock(avail)) =>
        HttpError.conflict("Insufficient stock (${avail} remaining)")
    case Err(PlaceOrderError.PaymentDeclined(reason)) =>
        HttpError.unprocessable(reason)
}
```

Notice *when* the session cart keys (`cart_pid`, `cart_qty`, `cart_promo`) are cleared: **only inside `case Ok(ord)`**. When a card declines (`422`) or concurrent stock depletes (`409`), the shopper's cart and promo code remain untouched in their session so they can swap cards or adjust quantity without rebuilding their cart from scratch.

### What We Proved (`Behaviors 03.01` & `03.02`)
- Submitting `/checkout` twice with `idempotency_key = "idem-order-1"` returns `/orders/1` both times without duplicate charges or double stock deduction.
- Attempting checkout for all `10` units of `cnc-macropad` with `tok_declined` returns `422 Unprocessable Entity` and leaves `Stock: 10` verified on `/products/cnc-macropad`.

What if the payment gateway returns `"authorized"` (for example, manual fraud review, 3D-Secure, or delayed capture) and notifies us minutes later over HTTP that funds have settled? Chapter 09 shows how to verify and reconcile asynchronous payment webhooks safely.

---

[← Chapter 07](07-carts-pricing-and-guards.md) · [Table of Contents](README.md) · [Next: Chapter 09 →](09-webhooks-and-reconciliation.md)
