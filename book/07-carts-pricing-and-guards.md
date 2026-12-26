[← Chapter 06](06-setup-sessions-and-auth.md) · [Table of Contents](README.md) · [Next: Chapter 08 →](08-atomic-checkout-and-payments.md)

*Part II · Identity, State & Money · Chapter 07*

# Functional Core, Effectful Shell: Pricing & HTTP Guards

> *Keep the rules of money where neither clocks, sockets, nor databases can reach them; police the perimeter with exact HTTP status codes.*

Ask an engineer why their pricing and promotion tests take forty seconds to run, and the answer is almost always the same: *"To calculate a cart total, we have to insert a user row, two product rows, a coupon row, a session row, and send an HTTP request to `/cart`."*

Because setting up five database tables for every test case is tedious, teams write three happy-path tests and stop. Then Black Friday arrives, and a shopper discovers that stacking a 15% volume tier with a `$20` fixed promo on a `$22` accessory rounds differently on `/cart` than on `/checkout`, or produces a negative total that crashes the payment gateway.

Gary Bernhardt famously named the antidote **Functional Core, Imperative Shell**. In most languages, keeping the "functional core" genuinely free of hidden database reads or clock checks relies on team discipline during code review. In Flix, **an empty effect row (`\ {}`) turns Functional Core, Effectful Shell into a compiler-verified boundary**.

In this chapter we examine how **Weft Desk** separates pure integer-cent financial math from stateful HTTP cart plumbing—and how to choose cleanly among `400`, `403`, `404`, `409`, and `422` when requests violate boundary guards.

---

## 1. Arithmetic Without Surprises: Integer Cents & Pure Functions

Floating-point IEEE 754 numbers (`Float64` / `double`) cannot represent `0.10` or `0.01` exactly in binary: `0.1 + 0.2` evaluates to `0.30000000000000004`. Using `Float64` for money guarantees penny-rounding discrepancies between line items, tax brackets, and gateway captures.

Every monetary value in [`book/app/src/Shared/Domain.flix`](app/src/Shared/Domain.flix) (and across all 58 tables of [`examples/ecommerce`](../examples/ecommerce/)) follows three representation invariants:

1. **Money is stored and computed in `Int64` minor units (cents):** `$80.00` is `8000i64`.
2. **Percentages and FX/tax rates use integer percentages or basis points (`1 bps = 1/10,000`):** `8.25%` sales tax is `825` basis points (`(taxableCents * 825i64 + 5000i64) / 10000i64` for half-up rounding), never `0.0825f64`.
3. **Formatting happens strictly at display edges (`Domain.formatUsd(cents)`):** Integer division and modulo (`abs / 100i64` and ``abs `Int64.modulo` 100i64``) format `$194.40` for `Weft.View` templates without ever converting through floating point.

Now inspect `Domain.computeTotals`:

```flix
pub type alias PricingSummary = {
    subtotalCents = Int64,
    discountCents = Int64,
    totalCents    = Int64
}

/// Pure pricing engine: 10% volume discount for 3+ units, plus optional WELCOME10 (-10%).
pub def computeTotals(unitPriceCents: Int64, quantity: Int32, promoCode: String): PricingSummary = {
    let qty64 = Int32.toInt64(Int32.max(0, quantity));
    let rawSubtotal = unitPriceCents * qty64;
    let volumeDiscount = if (quantity >= 3) (rawSubtotal * 10i64) / 100i64 else 0i64;
    let afterVolume = rawSubtotal - volumeDiscount;
    let normPromo = String.toUpperCase(String.trim(promoCode));
    let promoDiscount = if (normPromo == "WELCOME10") (afterVolume * 10i64) / 100i64 else 0i64;
    let totalDiscount = volumeDiscount + promoDiscount;
    {
        subtotalCents = rawSubtotal,
        discountCents = totalDiscount,
        totalCents    = Int64.max(0i64, rawSubtotal - totalDiscount)
    }
}
```

Look at what that signature guarantees:

- **No backslash (`\ {}`):** `computeTotals` cannot query `CatalogStore`, cannot read `Clock.now()`, cannot read `Session`, and cannot throw exceptions. Given `(8000i64, 3, "welcome10")`, it will return `{ subtotalCents = 24000i64, discountCents = 4560i64, totalCents = 19440i64 }` today, in a leap year, in Tokyo, and ten years from now.
- **Explicit compounding order & non-negative floor:** Volume pricing applies first (`$240.00` → `$216.00`), percentage promo applies to the post-volume subtotal (`$216.00` → `$194.40`), and `Int64.max(0i64, ...)` guarantees `totalCents` can never underflow below zero even when fixed-dollar vouchers or store credits enter the picture.
- **Single pricing authority:** Both `viewCartHandler` (rendering `GET /cart`) and `OrderStore.placeOrder` (computing the amount sent to `PaymentGateway.charge` inside `Db.transactionHttp`) call `Domain.computeTotals`. A shopper can never see one total in their cart and get billed a different total at checkout.

> [!NOTE]
> **Scaling the Pure Core to Enterprise Commerce**
> You might wonder whether pure pricing still works when rules live in database tables—volume tier rows, B2B customer-group exemptions, Buy-2-Get-1-Free rules, paid product modifiers, and weight-bracket shipping matrices.
>
> Open `Shared/PricingEngine.flix` and `Shared/ModifierEngine.flix` in [`examples/ecommerce/`](../examples/ecommerce/src/Shared/PricingEngine.flix). The effectful shell loads the relevant rule records (`List[TierPrice]`, `List[CartPriceRule]`, `List[TaxRule]`) once via focused store effects, and passes plain immutable records into the `\ {}` pricing engine. The database owns **storage of rules**; the pure core owns **evaluation of rules**. As a result, `TestTierPricingAndCatalogRules.flix` tests dozens of tax, tier, gift-card, and BOGO edge cases in **under two milliseconds** with zero SQL setup.

---

## 2. Session-Backed Carts & Guest-to-Member Continuity

Where should an active shopping cart live before checkout?

- **For lightweight carts (`book/app/`):** Storing `(cart_pid, cart_qty, cart_promo)` directly inside Weft's server-side `Session` (`SessionStore` backed by SQLite/PostgreSQL and keyed by an HMAC-signed HttpOnly cookie) requires zero extra tables and automatically survives `Auth.loginSessionWithCsrfRotation` when an anonymous shopper signs in.
- **For multi-line carts with modifier JSON and abandoned-cart recovery (`examples/ecommerce/`):** A dedicated `CartStore` effect keys guest carts by session token and member carts by `user_id`, running a deterministic line-item merge (`CartStore.mergeGuestCartIntoUser`) during `POST /login`.

In [`book/app/src/Features/Checkout.flix`](app/src/Features/Checkout.flix), reading the live cart combines `Session` state with an authoritative `CatalogStore.findById` lookup:

```flix
def sessionCartState(): (Option[Product], Int32, String) \ {Session, CatalogStore} = {
    let pid = Int64.fromString(Session.getOrDefault("cart_pid", "0")) |> Option.getWithDefault(0i64);
    let qty = Int32.fromString(Session.getOrDefault("cart_qty", "0")) |> Option.getWithDefault(0);
    let promo = Session.getOrDefault("cart_promo", "");
    let prodOpt = if (pid > 0i64 and qty > 0) CatalogStore.findById(pid) else None;
    (prodOpt, qty, promo)
}
```

> [!WARNING]
> **Never Trust Prices Stored in Cookies or Hidden Form Inputs**
> Notice what we store in `Session` (and accept from `POST /cart/add`): **only `product_id`, `quantity`, and `promoCode`—never `priceCents`.** Every cart render and every checkout transaction fetches `p#priceCents` fresh from `CatalogStore.findById(pid)`. Storing or submitting unit prices through client forms or cookies is a classic parameter-tampering vulnerability that lets anyone buy an `$80` macropad for `$0.01`.

---

## 3. A Taxonomy of HTTP Boundary Guards (`400` / `403` / `404` / `409` / `422`)

Many APIs treat non-200 status codes carelessly, returning `400 Bad Request` (or worse, `500`) for everything from missing CSRF tokens to out-of-stock items. Sloppy status codes hurt callers, monitoring alerts, and living specifications alike: a `400` cannot tell an operator or client whether the payload syntax was broken, the user typed an out-of-range quantity, or another shopper bought the last unit two seconds earlier.

Look at `addToCartHandler` in `Features/Checkout.flix`:

```flix
def addToCartHandler(): Response \ {Req, HttpError, Session, CatalogStore} = {
    let fm = Req.formParams();
    let pid = Int64.fromString(Map.getWithDefault("product_id", "0", fm)) |> Option.getWithDefault(0i64);
    let qty = Int32.fromString(Map.getWithDefault("quantity", "0", fm)) |> Option.getWithDefault(0);
    HttpError.ensure(qty >= 1 and qty <= 20, Status.unprocessableEntity(), "Quantity must be between 1 and 20");
    match CatalogStore.findById(pid) {
        case None => HttpError.notFound("Product not found")
        case Some(p) =>
            HttpError.ensure(p#stock >= qty, Status.conflict(), "Only ${p#stock} units available in stock");
            Session.put("cart_pid", "${pid}");
            Session.put("cart_qty", "${qty}");
            Response.seeOther("/cart")
    }
}
```

Use this five-way decision table consistently across every route in your application:

| Status Code | Weft Helper | Exact Meaning & Client Action |
|---|---|---|
| **`400 Bad Request`** | `HttpError.badRequest(msg)` | **Wire syntax / protocol error:** Malformed JSON, truncated multipart body, or submitting `/checkout` with an empty cart. Fix client serialization. |
| **`401` / `403`** | `HttpError.unauthorized` / `forbidden` | **Identity or authorization failure:** Missing/invalid Bearer JWT or webhook HMAC (`401`), or missing CSRF token / insufficient role (`403`). Authenticate or refresh credentials. |
| **`404 Not Found`** | `HttpError.notFound(msg)` | **Target resource does not exist** (or is an unpublished draft hidden from public callers). |
| **`422 Unprocessable Entity`** | `HttpError.unprocessable(msg)` / `ValidationError` | **Well-formed payload violating domain value rules:** `quantity = 0`, blank product title, or a declined payment card token. Prompt the user to correct input. |
| **`409 Conflict`** | `HttpError.conflict(msg)` | **Valid request conflicting with current server state:** Requesting 15 units when 10 are in stock, duplicate product `slug`, or fulfilling an already-fulfilled order. Refresh resource state. |

Because `DeskApp.build` wraps `Router.toApp` with **`Middleware.errorNegotiated`**, raising any of those `HttpError` operations formats an HTML error view when `Accept: text/html` is negotiated and a structured JSON envelope (`{"error": "...", "reason": "Conflict", "status": 409}`) for JSON clients—while keeping Prometheus `4xx` vs. `5xx` error-rate alerts clean.

---

## 4. Proving Both Sides in Living Behaviors (`03.01` & `03.02`)

In [`Tests.flix`](app/test/Tests.flix), notice how we split Phase `03 Cart & Checkout` into two focused behavior cards rather than cramming happy paths and failure guards into one giant test:

1. **`03.01` (Primary Happy Path):** Adds 3 units of `cnc-macropad` (`$80.00` each), applies `WELCOME10`, verifies the compounded `$194.40` cart total, and completes checkout. A product manager reading `/_behaviors` sees the clean buying flow immediately.
2. **`03.02` (Guard & Failure Companion — `protects 03.01`):** Systematically proves that a forged `POST /cart/add` without a CSRF token fails with `403`, requesting 15 units against 10 in stock fails with `409 Conflict`, and a declined card at checkout fails with `422` without losing stock.

Checking `p#stock >= qty` when adding to `/cart` gives shoppers fast feedback—yet ten minutes can pass between **Add to Cart** and **Pay Now**. What guarantees we never oversell or strand inventory during `/checkout` itself? That is the job of atomic transactions and payment effects in Chapter 08.

---

[← Chapter 06](06-setup-sessions-and-auth.md) · [Table of Contents](README.md) · [Next: Chapter 08 →](08-atomic-checkout-and-payments.md)
