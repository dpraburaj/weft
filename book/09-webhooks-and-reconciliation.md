[← Chapter 08](08-atomic-checkout-and-payments.md) · [Table of Contents](README.md) · [Next: Chapter 10 →](10-outbox-workers-and-cron.md)

*Part II · Identity, State & Money · Chapter 09*

# Asynchronous Truth: Signed Webhooks & Reconciliation

> *Treat every inbound webhook as an untrusted rumor from the public internet until constant-time cryptography proves who signed the exact bytes on the wire.*

Synchronous HTTP request/response cycles tell a comforting story: you send a request to a payment processor, wait two hundred milliseconds, and learn whether you got paid.

Real commerce rarely stays synchronous for long:
- A merchant configures **authorize-only checkout** (`tok_authorize_only`), capturing funds later from the gateway dashboard or warehouse scanner when custom hardware ships.
- A European customer completes an asynchronous bank redirect (SEPA, iDEAL, UPI, or 3D-Secure) thirty seconds after leaving your tab—or closes their laptop mid-redirect while the bank settles the charge anyway.
- A support agent issues a partial refund directly inside Stripe or Razorpay's dashboard, and your local `orders` table needs to reflect `partially_refunded` without human double-entry.

In all of these cases, truth arrives backwards: **an external server initiates an HTTP `POST` to your public URL**. Because anyone on the internet can `POST` arbitrary JSON to `/webhooks/payments`, webhook endpoints demand a strict three-part discipline:

1. **Verify HMAC-SHA256 signatures in constant time over the exact raw request bytes** before parsing JSON or touching domain state.
2. **Isolate stateless webhook routes from cookie-bound CSRF middleware** while guaranteeing JSON error responses.
3. **Normalize vendor-specific payloads inside your `PaymentGateway` adapter** so domain stores only reconcile canonical, idempotent state transitions.

---

## 1. Raw Bytes & Constant-Time Cryptography

Two subtle implementation bugs turn seemingly "verified" webhook endpoints into open doors or flaky integration nightmares:

> [!WARNING]
> **Trap 1: Verifying Re-Serialized JSON Instead of Raw Wire Bytes**
> Many web frameworks auto-parse `application/json` bodies into a `Map` or object inside global middleware, so developers call `Json.stringify(parsedBody)` before computing the expected HMAC.
>
> That almost always fails in production. Cryptographic signatures sign the **exact byte sequence** transmitted over TCP—including whitespace, key order, and Unicode escaping (`\/` vs `/`). Re-serializing a parsed `Json` tree alters key order or spacing, causing valid Stripe and Razorpay webhooks to fail verification with `401`. Always read `Req.body()` (or `Req.bodyBytes()`) directly and verify the HMAC *before* calling `Json.parse`.

> [!WARNING]
> **Trap 2: Comparing Signatures with `==`**
> Ordinary string comparison (`computedHex == headerHex`) stops on the first mismatched character. Across thousands of requests, microsecond response-time differences allow an attacker to guess a valid HMAC byte by byte. Always use constant-time comparison (`Crypto.verifyHmacHex` or `Crypto.constantTimeEq`), whose runtime depends only on digest length, never on how many prefix bytes matched.

Look at how `verifyWebhook` in [`book/app/src/Features/Checkout.flix`](app/src/Features/Checkout.flix) avoids both traps:

```flix
def verifyWebhook(rawBody, sigHex, k) = {
    let trimmedSig = String.trim(sigHex);
    if (String.isEmpty(trimmedSig) or
        not Crypto.verifyHmacHex(webhookSecret, Body.utf8Bytes(rawBody), trimmedSig))
        k(Err("Invalid X-Webhook-Signature HMAC"))
    else match Json.parse(rawBody) {
        case Err(e) => k(Err("Malformed JSON: ${e}"))
        case Ok(j) =>
            let ev  = Result.getWithDefault("", FromJson.decodeAtKey("event", j));
            let gw  = Result.getWithDefault("", FromJson.decodeAtKey("gatewayRef", j));
            let oid = Result.getWithDefault(0i64, FromJson.decodeAtKey("orderId", j));
            k(Ok({ eventType = ev, gatewayRef = gw, orderId = oid }))
    }
}
```

And the HTTP handler itself stays eleven lines long:

```flix
def paymentWebhookHandler(): Json \ {Req, HttpError, PaymentGateway, OrderStore} = {
    let raw = Req.body();
    let sig = Option.getWithDefault("", Req.header("X-Webhook-Signature"));
    match PaymentGateway.verifyWebhook(raw, sig) {
        case Err(msg) => HttpError.unauthorized(msg)
        case Ok(ev) =>
            let updated = if (ev#eventType == "payment.succeeded")
                OrderStore.markPaidByWebhook(ev#orderId, ev#gatewayRef)
            else false;
            JObject(Map#{
                "event"   => JString(ev#eventType),
                "applied" => JBool(updated)
            })
    }
}
```

If a signature is missing or tampered by even a single bit, `PaymentGateway.verifyWebhook` returns `Err(...)` and `HttpError.unauthorized` aborts with `401 Unauthorized` before `Json.parse` or `OrderStore` ever executes.

### Timestamped Signatures & Replay Windows (`t=...,v1=...`)

In [`examples/ecommerce/src/Features/Payments/PaymentGateway.flix`](../examples/ecommerce/src/Features/Payments/PaymentGateway.flix), `verifyTimestampedHmac` extends raw HMAC verification to Stripe's timestamped header scheme (`Stripe-Signature: t=1735689600,v1=<hex>`):

1. It splits the header into `t=<epochSeconds>` and one or more `v1=<hex>` digests (supporting zero-downtime secret rotation when two active `v1` signatures are attached).
2. It signs `"${ts}.${rawPayload}"`—binding the timestamp cryptographically to the JSON body so an eavesdropper cannot alter `t` without invalidating `v1`.
3. Checking `Int64.abs(nowSec - ts) <= 300i64` rejects captured payloads replayed more than five minutes later.

---

## 2. Why Webhooks Belong Outside Cookie CSRF Middleware

Beginners often enable a global `Csrf.protect` wrapper across their entire `App`, deploy to staging, and watch every Stripe webhook bounce with `403 Forbidden: Invalid CSRF token`. Worse, some respond by turning CSRF off globally.

Understanding *why* CSRF exists makes the right architecture obvious:
- **Cross-Site Request Forgery** exploits **ambient browser credentials**: when a logged-in admin visits `evil.example`, their browser automatically attaches `Cookie: weft_desk_session=...` to cross-origin form posts aimed at your domain. CSRF tokens prove the form originated from your own rendered HTML.
- **Stateless webhooks and Bearer APIs do not use cookies for authentication.** Even if `evil.example` tricks an admin's browser into `POST`ing to `/webhooks/payments`, the browser has no `X-Webhook-Signature` HMAC computed with `webhookSecret`, so `verifyWebhook` rejects it with `401`.

That is why [`src/App.flix`](app/src/App.flix) separates `browserMuts` (wrapped in `Csrf.routeMiddleware`) from `statelessRoutes` (exempt from CSRF, wrapped in `Middleware.routeErrorJson`):

```flix
// Group 2: Browser form mutations -> cookie-bound CSRF required
let browserMuts =
    Router.empty()
        |> Router.merge(authMuts)
        |> Router.merge(Checkout.csrfMutationRoutes() |> Router.withMiddleware(Csrf.routeMiddleware(csrfCfg)))
        |> Router.merge(AdminAndApi.adminRoutes()     |> Router.withMiddleware(Csrf.routeMiddleware(csrfCfg)));

// Group 3: Stateless probes, HMAC webhooks & Bearer REST API -> no cookie auth, JSON errors
let statelessRoutes =
    Router.empty()
        |> Router.merge(Health.livenessRoute("/healthz"))
        |> Router.merge(Metrics.routes("/metrics"))
        |> Router.merge(Checkout.webhookRoutes() |> Router.withMiddleware(Middleware.routeErrorJson))
        |> Router.merge(AdminAndApi.apiRoutes(sessionSecret));
```

Each security boundary matches its exact authentication mechanism—zero global workarounds, zero weakened browser routes.

---

## 3. Normalizing Multi-Provider Dialects & Designing for At-Least-Once Delivery

Payment providers never deliver webhooks *"exactly once."* If your server takes 4.1 seconds to respond or a middlebox drops the `200 OK` TCP packet, Stripe and Razorpay retry the exact same event payload with exponential backoff for up to 72 hours. Events can also arrive out of order (`payment.captured` arriving half a second before `payment.authorized`).

Follow two rules when reconciling webhook events inside `OrderStore`:

1. **Translate vendor event names into a canonical domain enum at the adapter edge.** In `examples/ecommerce`, Stripe's `"payment_intent.succeeded"`, Razorpay's `"payment.captured"`, and Generic HTTP's `"payment.succeeded"` all map inside their respective `PaymentGateway` drivers to a single `PaymentWebhookEventKind.PaymentSucceeded` variant:

```flix
pub enum PaymentWebhookEventKind with Eq, ToString {
    case PaymentSucceeded
    case PaymentAuthorized
    case PaymentFailed
    case PaymentRefunded
    case UnknownEvent(String)
}
```

Notice `case UnknownEvent(String)`. Gateways add new informational webhook event types regularly. Returning `200 OK` with `{"applied": false}` on `UnknownEvent` tells the provider you received the notification cleanly, rather than returning `400` and triggering three days of useless retry storms.

2. **Make state transitions idempotent (or deduplicated by `gatewayRef` / `event_id`).** Setting `financial_status = "paid"` on an already-`paid` order is naturally idempotent. For additive transitions—such as syncing a `$7.00` partial refund via Razorpay followed by a `$15.00` refund via Stripe (proven in behavior `09.11` of `examples/ecommerce`)—record each external `gateway_ref` in `payment_transactions` with a uniqueness check so replaying the same refund webhook twice never double-credits `refunded_cents`.

---

## 4. Proving Both Sides of Webhook Trust (`Behavior 04.01`)

In [`Tests.flix`](app/test/Tests.flix), `test0401SignedWebhookReconcilesAuthorizedOrderAndRejectsTampering` tests the full asynchronous cycle against both Pure and Real SQLite WAL handlers:

1. A shopper checks out with `tok_authorize_only`, producing `/orders/1` with `Payment: authorized`.
2. An unsigned/tampered `POST /webhooks/payments` (`X-Webhook-Signature: deadbeef`) is rejected with `401 Unauthorized`, leaving the order untouched.
3. Signing the exact JSON payload with `Checkout.signWebhookPayload(testWebhookSecret(), payload)` returns `200 OK` and transitions `/orders/1` to `Payment: paid`.

### Summary of Part II
Across Chapters 06 through 09, we built the security and financial spine of **Weft Desk**:
- A self-locking `/setup` state machine, adaptive PBKDF2 hashing, dual session + CSRF rotation on login, and compiler-enforced `OptionalAuth` vs. `Auth`.
- A `\ {}` integer-cent pricing core shared between cart previews and checkout charges.
- Atomic, savepoint-backed `Db.transactionHttp` checkout with idempotency keys, `PaymentGateway` effect isolation, and automatic stock rollbacks on declined cards.
- Constant-time raw-byte HMAC webhook verification isolated cleanly from cookie CSRF.

In **Part III**, we move from *inbound* requests to *outbound* reliability (the Transactional Outbox, background workers, and cron schedules), operator tooling (`Weft.Admin`), and typed REST APIs with generative contract fuzzing.

---

[← Chapter 08](08-atomic-checkout-and-payments.md) · [Table of Contents](README.md) · [Next: Chapter 10 →](10-outbox-workers-and-cron.md)
