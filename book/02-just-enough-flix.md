[← Chapter 01](01-one-truth-small-effects.md) · [Table of Contents](README.md) · [Next: Chapter 03 →](03-vertical-slices-and-domain-effects.md)

*Part 0 · Foundations · Chapter 02*

# Just Enough Flix for Systems & Web Engineers

> *A good notation makes valid programs read like plain intent, and makes invalid states awkward even to state.*

Learning a new framework on top of an unfamiliar language can feel like learning chess while someone explains the rules in a second language. Fortunately, Flix is deliberately conservative everywhere *except* its effect system. If you have written Rust, Kotlin, Scala, OCaml, F#, Elixir, or TypeScript, most of Flix's surface syntax will feel like an old friend within twenty minutes.

You do not need type-level gymnastics or category theory to read or write idiomatic Weft code. Everything in [`book/app/`](app/) and [`examples/ecommerce/`](../examples/ecommerce/) rests on **six everyday constructs**:

1. **Structural records** for domain data.
2. **Algebraic data types (`enum`)** and exhaustive pattern matching for states and errors.
3. **Curried pipelines (`|>`)** for declarative builders.
4. **File-mirrored modules** for namespace hygiene.
5. **Lexically scoped regions (`region rc`)** for local mutable state without global leaks.
6. **Algebraic effects (`eff`, `\`, `run ... with ...`)** for capabilities and control flow.

Let's examine each one, including what happens underneath on the JVM.

---

## 1. Structural Records & Exact Numeric Types

Domain entities in Weft are plain **structural records**. Rather than declaring nominal data classes with getters, setters, and constructors, you describe the record's fields directly and optionally give that shape a readable `type alias`:

```flix
pub type alias Product = {
    id         = Int64,
    slug       = String,
    title      = String,
    priceCents = Int64,
    stock      = Int32,
    active     = Bool
}
```

Three small details are worth committing to muscle memory right now:

- **Explicit integer widths:** Flix never silently widens or truncates integers. Standard 32-bit `Int32` literals are unadorned (`10`, `0`), while 64-bit `Int64` literals carry an `i64` suffix (`8000i64`, `1i64`). Database primary keys, Unix millisecond timestamps, and monetary amounts in cents always use `Int64` so a high-volume store never overflows $2^{31} - 1$ cents (~$21.4 million).
- **Field projection uses `#`:** You read fields with `product#title` and `product#priceCents`. Reserving `#` for record projection keeps `.` unambiguous for module calls (`String.toLowerCase`, `List.filter`).
- **Functional record update (`{ field = val | base }`):** Records are immutable values. When an order ships and you want a copy with an updated status and tracking number, you write:

```flix
let shipped = { fulfillmentStatus = "fulfilled", trackingNumber = "DHL:101" | order };
```

`order` is untouched; `shipped` shares every other field cleanly.

> [!NOTE]
> **Row Polymorphism on Records**
> Because records are structural, you can even write functions polymorphic over *any* record containing `id` and `slug`: `def toSlugKey(r: { id = Int64, slug = String | rest }): String = "${r#id}:${r#slug}"`. You rarely need to write open row variables (`| rest`) in application code, but seeing `{ slug = String | r0 }` in a compiler message simply means *"a record with at least `slug: String` and possibly other fields."*

---

## 2. Sum Types (`enum`), `Option`, `Result` & Exhaustiveness

Flix eliminates two billion-dollar sources of production `500`s at the language level: there is **no `null`** in normal Flix code, and domain functions do **not** throw unchecked exceptions.

- **Absence** is represented by `Option[a]`: either `Some(value)` or `None`.
- **Recoverable failure** is represented by `Result[e, a]`: either `Ok(value)` or `Err(error)`. Notice the error parameter `e` comes *first*—so partial application like `Result.map(p -> p#id)` transforms the `Ok` side naturally.

When a domain operation can fail for several distinct business reasons, avoid returning vague `Result[String, Order]` strings that callers have to regex-match. Declare a closed `enum`:

```flix
pub enum PlaceOrderError {
    case ProductNotFound
    case InsufficientStock(Int32)
    case PaymentDeclined(String)
}
```

At the HTTP boundary, pattern matching translates each domain outcome into its exact HTTP status:

```flix
match OrderStore.placeOrder(email, p#id, qty, promo, payTok, idemKey) {
    case Ok(ord) =>
        Response.seeOther("/orders/${ord#id}")
    case Err(PlaceOrderError.ProductNotFound) =>
        HttpError.notFound("Product not found")
    case Err(PlaceOrderError.InsufficientStock(avail)) =>
        HttpError.conflict("Insufficient stock (${avail} remaining)")
    case Err(PlaceOrderError.PaymentDeclined(reason)) =>
        HttpError.unprocessable(reason)
}
```

If six months later you add `case StoreClosedForMaintenance` to `PlaceOrderError`, the Flix compiler immediately flags every `match` across your HTTP routes, Admin Console modals, and REST APIs until each one decides how to present that new state.

---

## 3. Currying, Pipelines (`|>`) & Compile-Time Arity Tracking

Flix has no OOP method-chaining syntax (`builder.foo().bar()`), because values and functions live in modules rather than on objects. Instead, Flix uses the **pipe operator (`|>`)**, which passes the value on the left as the **last argument** of the function on the right:

```flix
// `x |> f(a, b)` is pure syntactic sugar for `f(a, b, x)`
let clean = rawCode
    |> String.trim
    |> String.toUpperCase;
```

Every builder in Weft (`Router`, `Codec`, `TableCodec`, `Endpoint`, `Admin`, `ServerConfig`) takes the builder state as its final parameter so configurations read top-to-bottom like prose.

### How `Codec.obj` Counts Your Fields at Compile Time

Look at a two-field `Codec` from [`book/app/src/Shared/Domain.flix`](app/src/Shared/Domain.flix):

```flix
pub def fulfillCodec(): Codec[FulfillInput] =
    Codec.obj("FulfillInput", car -> trk -> { carrier = car, trackingNumber = trk })
        |> Codec.reqField("carrier", r -> r#carrier, Codec.nonEmptyString())
        |> Codec.reqField("trackingNumber", r -> r#trackingNumber, Codec.nonEmptyString())
        |> Codec.finish
```

> [!TIP]
> **How `ObjCodec[whole, ctor]` Prevents Forgotten Fields Without Macros**
> Many languages rely on runtime reflection or fragile codegen macros to derive serializers. Weft uses a tiny two-parameter phantom type `ObjCodec[whole, ctor]` instead:
> 1. `Codec.obj("FulfillInput", car -> trk -> ...)` starts with type `ObjCodec[FulfillInput, String -> (String -> FulfillInput)]`. Notice `ctor` still awaits two `String` arguments.
> 2. The first `Codec.reqField("carrier", ...)` supplies a `Codec[String]` for decoding (consuming the first `String ->` parameter) and a getter `r -> r#carrier` for encoding, returning `ObjCodec[FulfillInput, String -> FulfillInput]`.
> 3. The second `Codec.reqField("trackingNumber", ...)` consumes the remaining `String ->`, returning `ObjCodec[FulfillInput, FulfillInput]`.
> 4. `Codec.finish` has signature `ObjCodec[whole, whole] -> Codec[whole]`—it **only compiles when both type parameters unify (`whole == ctor`)**.
>
> Add a third field to `FulfillInput`'s constructor and forget a `reqField` or `optField`, or swap an `Int32` codec with an `Int64` field, and `Codec.finish` refuses to type-check at compile time—zero reflection, zero macros.

---

## 4. Scoped Mutability with Regions (`region rc`)

Functional purity at function boundaries does not mean building everything out of slow linked-list copies internally. Sometimes the clearest way to write an in-memory store fake, a `StringBuilder`, or a stateful browser test session (`TestSession`) is a mutable reference cell `Ref`.

Unrestricted mutable references break purity because a reference could be stashed in a global variable or returned out of a function, creating invisible shared state across threads. Flix solves this with **regions** (inspired by Rust lifetimes, without borrow-checker ceremony on immutable data):

```flix
def sumSquares(xs: List[Int32]): Int32 = region rc {
    let acc = Ref.fresh(rc, 0);
    List.forEach(x -> Ref.put(Ref.get(acc) + (x * x), acc), xs);
    Ref.get(acc)
}
```

Look at the outer signature of `sumSquares`: **`List[Int32] -> Int32`** (empty effect set `\ {}`).
- Inside `region rc { ... }`, reading and writing `acc` carries the regional effects `{Read[rc], Write[rc]}`.
- Every `Ref[Int32, rc]` is tagged with the region capability `rc` in its type, so the compiler statically prevents `acc` from escaping the closing brace `}`.
- Because no mutation can ever be observed outside `region rc`, Flix safely discharges `{Read[rc], Write[rc]}` at the region boundary. The function is externally pure, thread-safe, and deterministic.

---

## 5. Algebraic Effects & Resumptions: Demystifying `eff` and `k`

Now we reach the heart of Flix and Weft. If you understand the next forty lines, nothing in the rest of this book will ever feel magical.

An **effect declaration (`eff`)** defines a set of typed operations without saying *how* they are implemented:

```flix
pub eff CatalogStore {
    def findBySlug(slug: String): Option[Product]
    def deductStock(productId: Int64, qty: Int32): Bool
}
```

When a route or business function calls `CatalogStore.findBySlug("cnc-macropad")`, it is performing an **effect operation**. You can think of it like throwing a typed, resumable signal up the call stack asking: *"Whoever is currently handling `CatalogStore`, please look up `'cnc-macropad'` and resume me with an `Option[Product]`."*

### Effect Set Arithmetic

Look at the type signature of an **effect handler**—a function that intercepts every `CatalogStore` operation inside a thunk `f`:

```flix
pub def runWithDb(f: Unit -> a \ ef): a \ (ef - CatalogStore) + {Db, DbError}
```

Read the effect expression `(ef - CatalogStore) + {Db, DbError}` literally as set algebra:
- `f` may perform any arbitrary set of effects `ef` (perhaps `{Req, HttpError, Session, CatalogStore}`).
- `runWithDb` intercepts every `CatalogStore` call inside `f`, so **`CatalogStore` is subtracted (`- CatalogStore`)** from the outward effect set.
- Because `runWithDb` executes SQL queries to satisfy those calls, **`{Db, DbError}` is added (`+ {Db, DbError}`)** in its place.

Compare that with our pure test handler:

```flix
pub def runPure(seed: List[Product], f: Unit -> a \ ef): a \ (ef - CatalogStore)
```

`runPure` subtracts `CatalogStore` and adds **nothing** (`{}`).

### What `k` (the Resumption) Actually Does

Inside a `run { ... } with handler ...` block, every handler operation receives one extra argument `k` at the end:

```flix
run {
    f()
} with handler CatalogStore {
    def findBySlug(sl, k) = {
        let found = TableCodec.read(Schema.productsTable())
            |> Query.whereEq("slug", SqlValue.text(sl))
            |> TableCodec.fetchOne(Schema.productsTable());
        k(found)
    }
    def deductStock(pid, qty, k) = ...
}
```

> [!TIP]
> **Two Ways a Handler Can Use `k` (Resume vs. Short-Circuit)**
> `k` is the **delimited continuation** representing the paused caller waiting for `findBySlug`'s return value (`Option[Product] -> a`). What a handler does with `k` gives algebraic effects strictly more expressive power than OOP interfaces or dependency injection:
>
> 1. **Call `k(result)` once (Service / Capability style):** Just like returning from an interface method, `Catalog.runWithDb` queries SQL and resumes the caller with `k(found)`.
> 2. **Never call `k` (Structured Early Exit / Transaction Rollback):** Consider `HttpError.notFound("Product missing")`. Its handler (`Middleware.errorJson` or `HttpError.runAsHtml`) *does not call `k`*. Instead, it immediately returns a `404 Response` from the `run` boundary, cleanly unwinding the route handler—and if `Db.transactionHttp` is on the stack between them, `Db.transactionHttp` catches `HttpError`, executes `ROLLBACK TO SAVEPOINT`, and re-raises `HttpError` outward.
>
> One language mechanism unifies **dependency injection** (`CatalogStore`, `PaymentGateway`, `Clock`), **ambient context** (`Req`, `Session`, `Auth`), and **typed early-exit control flow** (`HttpError`, `ValidationError`, `DbError`).

---

## 6. Three Flix Idioms That Save Hours

Before we start coding Chapter 03, keep three small rules on an index card beside your editor:

1. **Module names mirror file paths.** A public module `pub mod Features.Catalog` must live at `src/Features/Catalog.flix`, with an empty parent declaration `pub mod Features {}` in `src/Features.flix`. Composition roots like `src/App.flix` or `src/Main.flix` can declare package-private `mod DeskApp` (omitting `pub`) freely.
2. **Avoid shadowing imported module names.** If you import `use weft::Weft.Auth`, name your own account feature `Features.Accounts` rather than `Features.Auth` so `Auth.guardRole` and `Accounts.loadPrincipal` never collide.
3. **Annotate module boundaries; let local pipelines infer.** Flix's effect solver checks explicit effect sets for *exact* equality. Annotating public boundary functions (`pub def adminRoutes(): Router[...]`) documents and locks your slice's capabilities, while letting short local `let` bindings inside a function infer their intermediate effect rows avoids tedious edits when a middleware adds `Clock` or `Random`.

> [!WARNING]
> **Don't Ignore Non-Unit Return Values**
> Flix enforces that every statement before `;` has type `Unit` (`()`). If you call a side-effecting function that also returns metadata—such as `JobQueue.dispatchUnique(...)` (returns `Job`) or `Validate.minLength(...)` (returns `String`)—discard the value explicitly with `let _ = JobQueue.dispatchUnique(...);`. This prevents the classic bug of accidentally dropping a modified immutable value or an uninspected `Result` on the floor.

Now let's put Flix to work and carve out the architecture of **Weft Desk**.

---

[← Chapter 01](01-one-truth-small-effects.md) · [Table of Contents](README.md) · [Next: Chapter 03 →](03-vertical-slices-and-domain-effects.md)
