[← Chapter 03](03-vertical-slices-and-domain-effects.md) · [Table of Contents](README.md) · [Next: Chapter 05 →](05-persistence-and-living-behaviors.md)

*Part I · The First Vertical Slice · Chapter 04*

# Hypermedia Without Ceremony: Views, HTMX & Unified Codecs

> *Parse at the boundary into a type that cannot lie; render back from that type without ever concatenating raw strings.*

Somewhere over the past decade, building a four-field web form acquired the logistical footprint of a distributed systems project.

To let a merchant publish a product and filter a catalog table without full-page flashes, teams routinely spin up two separate programs: a backend JSON server and a client-side single-page application with its own router, bundler, GraphQL or REST client cache, client-side validation schema, optimistic state reducer, and hydration lifecycle. Almost immediately, half of engineering velocity goes into keeping two representations of the same screen synchronized across an HTTP wire.

Browsers, meanwhile, already ship with a mature hypermedia engine—and **HTMX** extends HTML's native `<a>` and `<form>` primitives so *any* element can issue an HTTP request and swap the returned HTML fragment directly into the DOM.

When the server speaks HTML natively, three things collapse back into one:

1. **Templates become pure, typed Flix expressions (`Weft.View`)**—eliminating string-template syntax errors and reflected XSS by construction.
2. **Full pages and live partial updates share a single route (`Weft.Htmx`)**—eliminating parallel "UI-only JSON" endpoints.
3. **One bidirectional `Weft.Codec[a]` drives form decoding, inline `422` field feedback (`Weft.FormView`), JSON APIs, and OpenAPI schemas**—eliminating four drifted validation rulesets.

Let's examine how these three pieces work together in [`book/app/src/Features/Catalog.flix`](app/src/Features/Catalog.flix).

---

## 1. HTML as an Algebraic Data Type (`Weft.View`)

Traditional web frameworks treat HTML templates as external text files interpreted at runtime (`products/index.html.erb`, `catalog.jinja2`). External template languages carry two structural flaws:

- **Second-class composition:** Extracting a helper or passing a typed callback inside a `.erb` or `.hbs` file requires learning an ad-hoc mini-language whose errors only surface when that branch renders at runtime.
- **String-concatenation XSS traps:** One misplaced `raw(...)` or unescaped attribute interpolation turns user-supplied product text into executable JavaScript in every visitor's browser.

In Weft, HTML is not a string template; it is a pure Flix algebraic data type called `View`:

```flix
def renderProductGrid(products: List[Product]): View =
    div(Vector#{
        id("catalog-grid"),
        if (List.isEmpty(products))
            pText("No matching products in catalog.")
        else
            ul(Vector#{
                View.each(products, p ->
                    li(Vector#{
                        id("product-${p#id}"),
                        a(Vector#{ href("/products/${p#slug}"), strongText(p#title) }),
                        text(" — ${Domain.formatUsd(p#priceCents)} "),
                        codeText("(${p#stock} in stock)")
                    })
                )
            })
    })
```

Notice the ergonomic design choice inside `div(Vector#{ ... })` and `a(Vector#{ ... })`: **attributes and child elements are both values of type `View`**.

> [!TIP]
> **How Single-Vector Elements Stay Fast and XSS-Safe**
> Many typed HTML libraries force a two-list call on every tag—`div(cls("card") :: id("x") :: Nil, h1(Nil, text("Hi") :: Nil) :: Nil)`—which clutters markup with empty `Nil` lists whenever an element has no attributes.
>
> In `Weft.View`, an attribute constructor like `href("/products/${p#slug}")` produces an attribute variant of `View`, while `strongText(p#title)` produces an element variant. During `View.render`, a single linear pass partitions attributes into the opening tag (`<a href="...">`) and streams child nodes into a pre-sized buffer—escaping `&`, `<`, `>`, `"`, and `'` on every text and attribute value automatically. Void elements (`<input>`, `<meta>`, `<img>`, `<br>`) never emit invalid closing tags, and layout composition is just ordinary Flix function application (`Catalog.shell(title, userOpt, bodyView)`).

---

## 2. One URL for Initial Loads and Live Swaps (`Htmx.pageOrFragment`)

Consider the catalog search bar at the top of `GET /` in [`book/app/src/Features/Catalog.flix`](app/src/Features/Catalog.flix):

```flix
def homeHandler(hasOwnerFn: Unit -> Bool \ ef): Response \ {Req, OptionalAuth, CatalogStore} + ef =
    if (not hasOwnerFn())
        Response.seeOther("/setup")
    else {
        let q = Req.queryParam("q") |> Option.getWithDefault("");
        let items = CatalogStore.listActive(q);
        let who = OptionalAuth.userName();
        Htmx.pageOrFragment(
            () -> shell("Weft Desk — Catalog", who, section(Vector#{
                h1Text("Precision Desk Hardware"),
                form(Vector#{
                    method("get"),
                    action("/"),
                    hxGet("/"),
                    hxTarget("#catalog-grid"),
                    input(Vector#{ type_("search"), name("q"), value(q), placeholder("Filter hardware...") }),
                    button(Vector#{ type_("submit"), text("Filter") })
                }),
                renderProductGrid(items)
            })),
            () -> renderProductGrid(items)
        )
    }
```

Trace what happens across three different clients hitting `GET /?q=Macropad`:

1. **A first-time visitor pasting `https://shop.example/?q=Macropad` into their address bar (or a crawler, or a browser with JS blocked):** The request carries no `HX-Request: true` header. `Htmx.pageOrFragment` evaluates the *first* thunk and returns the complete `<!DOCTYPE html>` document including `<head>`, navigation bar, search input pre-filled with `"Macropad"`, and `#catalog-grid`.
2. **An interactive user typing into the search form with HTMX loaded:** Submitting the form sends `GET /?q=Macropad` with `HX-Request: true`. `Htmx.pageOrFragment` evaluates *only* the second thunk (`() -> renderProductGrid(items)`), skipping the outer layout and returning the 300-byte `<div id="catalog-grid">...</div>` fragment for instant DOM replacement.
3. **Browser Back / Forward history restoration (`HX-History-Restore-Request: true`):** `Htmx.wantsFragment()` recognizes history-restore requests and automatically falls back to the full page thunk so browser navigation never renders a naked fragment without its layout shell.

> [!IMPORTANT]
> **When Hypermedia Fits—and When to Add a Client Island**
> Server-rendered `Weft.View` + HTMX excels whenever the **server owns the authoritative state**: catalogs, faceted search, carts, checkout tax/shipping recalculation, multi-step wizards, and dense admin consoles (`examples/ecommerce` runs zero custom JavaScript across all 58 tables).
>
> Where does HTMX *not* fit? High-frequency local pointer interactions where network round-trips break physical feel: freehand canvas drawing, waveform audio editors, collaborative CRDT text cursors, or offline-first field apps. Even in those systems, 85% of surrounding screens (auth, billing, settings, admin, dashboards) remain simpler as server-rendered hypermedia wrapping a focused JS island on the one canvas page that needs it.

---

## 3. Parse, Don't Validate: One `Codec` Across Four Boundaries

In Alexis King's classic essay *"Parse, don't validate"*, the core insight is simple: validation checks a bag of untyped strings and returns `Bool` (forcing downstream code to trust that someone checked earlier), whereas **parsing** consumes untyped input and either returns a structured domain value (`Ok(ProductInput)`) or a structured proof of every failure (`Err(ValidationErrors)`).

In [`book/app/src/Shared/Domain.flix`](app/src/Shared/Domain.flix), `productInputCodec()` defines that boundary parser once:

```flix
pub def productInputCodec(): Codec[ProductInput] =
    Codec.obj("ProductInput", slug -> title -> price -> stock -> {
        slug = slug, title = title, priceCents = price, stock = stock
    })
        |> Codec.reqField("slug", r -> r#slug, Codec.nonEmptyString() |> Codec.maxLength(64))
        |> Codec.reqField("title", r -> r#title, Codec.nonEmptyString() |> Codec.maxLength(120))
        |> Codec.reqField("priceCents", r -> r#priceCents, Codec.int64() |> Codec.minInt64(100i64))
        |> Codec.reqField("stock", r -> r#stock, Codec.int32() |> Codec.minInt(0))
        |> Codec.finish
```

Because `Codec[ProductInput]` pairs a **decoder**, an **encoder**, **field constraint metadata**, and a **deterministic sample generator**, Weft derives four traditionally separate subsystems from those nine lines:

```mermaid
flowchart LR
    C["Domain.productInputCodec()"] --> F["HTML Form Decoder & FormView (422)"]
    C --> A["Weft.Admin Create / Edit Panel"]
    C --> J["REST Endpoint JSON Parser & Serializer"]
    C --> O["OpenAPI 3.1 Schema & ContractFuzz Generator"]
```

Notice an important UX property of `Codec.decode` and `Codec.decodeFormMap`: **error accumulation**. Unlike monadic short-circuit parsers that fail on field #1 (`"slug is required"`) and force the user to play whack-a-mole across four form submissions, `ObjCodec` is applicative—it evaluates *every* field independently and collects all violations into a single `ValidationErrors` map (`slug`, `title`, and `priceCents` together).

---

## 4. Humane Form Error Recovery with `Weft.FormView`

Let's trace what happens when an administrator submits the "Publish Catalog Product" form in `src/Features/Catalog.flix`:

```flix
def renderNewProductForm(fv: FormView[ProductInput]): View =
    form(Vector#{
        id("new-product-form"),
        method("post"),
        action("/admin/products"),
        hxPost("/admin/products"),
        hxTarget("#new-product-form"),
        hxSwap("outerHTML"),
        FormView.csrfInput(fv),
        FormView.errorSummary(fv),
        FormView.textField("slug", "URL Slug", fv),
        FormView.textField("title", "Product Title", fv),
        FormView.numberField("priceCents", "Price (cents)", fv),
        FormView.numberField("stock", "Initial Stock", fv),
        button(Vector#{ type_("submit"), text("Publish Product") })
    })

pub def createProductSubmit(): Response \ {Req, HttpError, Session, Random, CatalogStore} = {
    let baseFv = FormView.fromMap(Domain.productInputCodec(), Req.formParams(), ValidationError.empty())
        |> FormView.withSessionCsrf;
    match FormView.decode(baseFv) {
        case Err(valErrs) =>
            let errView = renderNewProductForm(FormView.withErrors(valErrs, baseFv));
            if (Htmx.wantsFragment())
                Htmx.fragmentWithStatus(Status.unprocessableEntity(), errView)
            else
                View.toResponse(shell("New Product", Some("admin"), errView))
                    |> Response.withStatus(Status.unprocessableEntity())
        case Ok(inp) =>
            match CatalogStore.create(inp) {
                case Ok(created) => Htmx.redirectOrSeeOther("/products/${created#slug}")
                case Err(dupMsg) =>
                    Response.text(dupMsg) |> Response.withStatus(Status.conflict())
            }
    }
}
```

Every detail of a well-behaved HTML form is handled cleanly in those twenty lines:

1. **Preserved user input:** If the merchant typed a 90-word title and `stock = 8`, but accidentally typed `priceCents = 10` (below the `100i64` minimum), `baseFv` retains the raw `Map[String, String]` from `Req.formParams()`. The re-rendered `<input>` boxes still hold their title and stock; nothing is wiped out.
2. **Accessible inline diagnostics (`422 Unprocessable Entity`):** `FormView.withErrors(valErrs, baseFv)` attaches `aria-invalid="true"` and per-field error messages directly beneath the offending inputs, plus a screen-reader-friendly `FormView.errorSummary(fv)` at the top.
3. **CSRF continuity across re-renders:** `|> FormView.withSessionCsrf` embeds the current session's hidden `_csrf` token into the re-rendered `422` fragment, so fixing the price and clicking **Publish Product** a second time succeeds without a `403` token error.
4. **Clean HTMX vs. standard POST redirect:** When validation and `CatalogStore.create(inp)` succeed, `Htmx.redirectOrSeeOther("/products/${created#slug}")` responds with `HX-Redirect` for HTMX requests (navigating the browser cleanly to the new product page) and `303 See Other` (Post/Redirect/Get, preventing browser-refresh double submissions) for standard form posts.

### What We Subtracted
- **External string templates and reflected-XSS surface**, replaced by `Weft.View`.
- **Duplicate JSON endpoints for UI widgets**, replaced by `Htmx.pageOrFragment`.
- **Separate form parsers and lost user input on validation errors**, replaced by `Codec` + `FormView`.

Our catalog slice now renders, validates, and updates cleanly in memory. In Chapter 05, we connect it to real relational storage without sacrificing our five-millisecond feedback loop—and turn our tests into a living product specification.

---

[← Chapter 03](03-vertical-slices-and-domain-effects.md) · [Table of Contents](README.md) · [Next: Chapter 05 →](05-persistence-and-living-behaviors.md)
