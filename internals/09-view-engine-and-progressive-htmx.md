[← Previous: Chapter 08](08-endpoints-form-pivot-formview-and-openapi.md) · [Table of Contents](README.md) · [Next: Chapter 10 →](10-cookies-sessions-and-csrf.md)

*Part II · Request Flow, Unified Wire Contracts & Hypermedia · Chapter 09*

# XSS-Safe Hypermedia (`Weft.View`) & Progressive `Htmx` Architecture

> *External template engines invent a second, weaker programming language just to concatenate angle brackets—and then spend the next decade patching context-blind XSS holes and broken partial-page caches.*

Open [`src/Weft/View.flix`](../src/Weft/View.flix) (`724` lines) and [`src/Weft/Htmx.flix`](../src/Weft/Htmx.flix) (`281` lines).

When engineers build server-rendered web applications in Python (Jinja2), Ruby (ERB), Java (Thymeleaf / Freemarker), or Rust (Askama / Tera), they almost always reach for external `.html` template files with custom `{% if %}` and `{% for %}` control syntax. Why did Weft skip external template files altogether and represent HTML directly as a pure Flix algebraic data type `Weft.View`?

Three concrete engineering reasons:
1. **One compiler, one type checker, zero stringly-typed templates.** Rename a record field `product#price` to `product#priceCents`, and `flix check` pinpoints every view across your entire application in two seconds—instead of failing with a template lookup error at runtime or requiring fragile procedural macros.
2. **True function composition instead of `{% include %}` gymnastics.** A reusable card, badge, pagination bar, or HTMX modal is just an ordinary Flix function `Product -> View`. Passing higher-order callbacks, sum types, or `FormView[a]` requires zero template-globals magic.
3. **Structural, context-aware XSS neutralization.** A raw text template engine doesn't know whether `{{ user_input }}` sits inside `<p>{{ user_input }}</p>`, inside `<a href="{{ user_input }}">`, or inside `<script>const cfg = {{ json }};</script>`. Because `Weft.View` holds the **actual HTML element and attribute AST** at render time, it enforces four distinct layers of context-sensitive escaping automatically!

Let's read all 1,005 lines across `View.flix` and `Htmx.flix` so every serializer pass, character scan, and HTTP cache header is crystal clear.

---

## 1. The `View` AST & Zero-Allocation Three-Pass Serializer (`View.flix`)

Anyone who has used Elm's `Html`, Haskell's `Lucid`, or Clojure's `Hiccup` knows the ergonomic friction of two-argument element constructors (`div(attrs, children)`): half the tags in an HTML document have *no* attributes (`p([], [text("Hello")])`), or *only* a CSS class, littering views with nested empty brackets.

In `Weft.View`, every HTML element takes **a single `Vector[View]`** mixing attributes, CSS classes, conditional fragments, and child elements freely:

```flix
pub def productCard(isFeatured: Bool, p: Product): View =
    View.article(Vector#{
        View.cls("product-card"),
        View.clsIf(isFeatured, "is-featured"),
        View.hxGet("/products/${p#slug}"),
        View.hxTarget("#detail-drawer"),
        View.h3Text(p#title),
        View.span(Vector#{ View.cls("price"), View.text(formatCents(p#priceCents)) })
    })
```

Inspect the nine-case `View` sum type, its typeclass instances, and the document entry points (`View.flix:27-97`):

```flix
pub enum View with Eq {
    case Empty
    case Text(String)
    case Raw(String)                      // Explicit opt-in trusted markup ONLY
    case Attr(String, Option[String])     // Some(v) = k="v"; None = boolean attr (required, checked...)
    case Class(String)
    case Elem(String, Vector[View])
    case VoidElem(String, Vector[View])   // <input>, <img>, <link>, <meta> (no closing tag!)
    case Frag(Vector[View])
    case ListFrag(List[View])
}
```

- **Zero effects & zero intermediate strings (`View.render`, `lines 55-59`):** `View.render(v)` opens a pure local `region rc`, allocates **one** `StringBuilder.empty(rc)` for the entire HTML page, streams the tree through `renderNode(v, sb)`, and calls `StringBuilder.toString(sb)`. And because `View` implements `IntoResponse[View]` (`lines 44-47`), any route handler can return a `View` directly!
- **Document & control-flow combinators (`lines 76-140`):**
  - `View.document(v)` prepends `<!DOCTYPE html>`; `View.page(title, body)` and `View.pageWithHead(title, extraHead, body)` (`lines 82-97`) emit a complete HTML5 shell (`<meta charset="utf-8">`, responsive `<meta name="viewport" ...>`, escaped `<title>`) without allocating intermediate DOM nodes for the static boilerplate strings.
  - `View.each(xs: List[a], f: a -> View \ ef)` (`lines 119-120`) wraps `List.map(f, xs)` directly in `View.ListFrag`—rendering dynamic database query lists in *O*(n) without converting `List` to `Vector`!
  - `View.when`, `View.whenLazy` (which avoids evaluating `f()` at all when `cond == false`!), and `View.whenSome` (`lines 125-140`) emit `View.Empty` cleanly when inactive.

### Verbatim Walkthrough: `renderNode` & The Three-Pass Element Serializer (`View.flix:376-555`)

Read `renderNode`, `writeAttrs`, `writeNodeClasses`, and `writeNodeNonClassAttrs` (`View.flix:376-405, 478-482, 502-520, 540-555`) verbatim:

```flix
def renderNode(v: View, sb: StringBuilder[r]): Unit \ {Read[r], Write[r]} = match v {
    case View.Empty           => ()
    case View.Text(s)         => appendEscaped(s, sb)
    case View.Raw(s)          => StringBuilder.appendString(s, sb)
    case View.Attr(_, _)      => ()
    case View.Class(_)        => ()
    case View.Frag(items)     => renderVectorChildren(items, sb)
    case View.ListFrag(items) => renderListChildren(items, sb)
    case View.VoidElem(tag, items) =>
        let safeTag = sanitizeTagName(tag);
        StringBuilder.append('<', sb);
        StringBuilder.appendString(safeTag, sb);
        writeAttrs(items, sb);
        StringBuilder.append('>', sb)
    case View.Elem(tag, items) =>
        let safeTag = sanitizeTagName(tag);
        StringBuilder.append('<', sb);
        StringBuilder.appendString(safeTag, sb);
        writeAttrs(items, sb);
        StringBuilder.append('>', sb);
        if (safeTag == "script")
            renderRawTextChildren(escapeInlineScript, items, sb)
        else if (safeTag == "style")
            renderRawTextChildren(escapeInlineStyle, items, sb)
        else
            renderVectorChildren(items, sb);
        StringBuilder.appendString("</", sb);
        StringBuilder.appendString(safeTag, sb);
        StringBuilder.append('>', sb)
}

def writeAttrs(items: Vector[View], sb: StringBuilder[r]): Unit \ {Read[r], Write[r]} = {
    let openedClass = writeVectorClasses(items, false, sb);
    if (openedClass) StringBuilder.append('"', sb) else ();
    writeVectorNonClassAttrs(items, sb)
}

def writeNodeClasses(v: View, opened: Bool, sb: StringBuilder[r]): Bool \ {Read[r], Write[r]} = match v {
    case View.Class(c) =>
        if (opened) StringBuilder.append(' ', sb)
        else StringBuilder.appendString(" class=\"", sb);
        appendEscaped(c, sb);
        true
    case View.Attr("class", Some(c)) =>
        let trimmed = String.trim(c);
        if (String.isEmpty(trimmed)) opened
        else {
            if (opened) StringBuilder.append(' ', sb)
            else StringBuilder.appendString(" class=\"", sb);
            appendEscaped(trimmed, sb);
            true
        }
    case View.Frag(sub)     => writeVectorClasses(sub, opened, sb)
    case View.ListFrag(sub) => writeListClasses(sub, opened, sb)
    case _                  => opened
}

def writeNodeNonClassAttrs(v: View, sb: StringBuilder[r]): Unit \ {Read[r], Write[r]} = match v {
    case View.Attr(k, vOpt) if k != "class" and isValidAttrName(k) =>
        StringBuilder.append(' ', sb);
        StringBuilder.appendString(k, sb);
        match vOpt {
            case None => ()
            case Some(valStr) =>
                let safeVal = if (isUrlAttrName(k)) sanitizeUrl(valStr) else valStr;
                StringBuilder.appendString("=\"", sb);
                appendEscaped(safeVal, sb);
                StringBuilder.append('"', sb)
        }
    case View.Frag(sub)     => writeVectorNonClassAttrs(sub, sb)
    case View.ListFrag(sub) => writeListNonClassAttrs(sub, sb)
    case _                  => ()
}
```

Trace the five subtle invariants packed into those three passes over `items`:

1. **Zero-Allocation Streaming Class Coalescing (Pass 1):**
   In HTML5, if an element carries two `class="..."` attributes (`<div class="card" class="is-active">`), **browsers silently discard the second `class` attribute!** Notice how `writeNodeClasses` merges every `View.Class(c)` and `View.Attr("class", Some(c))` without allocating an intermediate `List[String]`: it threads a single `opened: Bool` accumulator! On the first non-empty class (`opened == false`), it writes `" class=\""`, appends the escaped class name, and returns `true`. On every subsequent class (`opened == true`), it writes `' '` and the escaped class name. If at least one class was written, `writeAttrs` appends the closing `'"'`; if zero classes were present (`openedClass == false`), nothing at all is written!
2. **Composable Attribute Bundles via Shallow `Frag` / `ListFrag` Lifting (Passes 1 & 2):**
   Notice that both `writeNodeClasses` and `writeNodeNonClassAttrs` recurse into `View.Frag(sub)` and `View.ListFrag(sub)`—while returning immediately on `View.Elem`, `View.VoidElem`, `View.Text`, and `View.Raw` (`case _ =>`)!
   That is why `FormView`'s `a11yErrorAttrs` (`FormView.flix:445-453`) can return `View.frag(Vector#{ View.cls("is-invalid"), View.aria("invalid", "true"), View.aria("describedby", ...) })` as a single `View` value: dropping that `Frag` inside `View.input(Vector#{ ... })` merges `"is-invalid"` into `<input>`'s `class="..."` attribute in Pass 1 and emits `aria-invalid` + `aria-describedby` onto `<input>` in Pass 2, without ever leaking child elements' attributes upward!
3. **Child Rendering & Stray Attribute Suppression (Pass 3):**
   After emitting `'>'`, `renderNode` calls `renderVectorChildren(items, sb)`. When `renderNode` encounters `View.Attr(_, _)` or `View.Class(_)` during Pass 3 (`lines 380-381`), they evaluate to `()` because Passes 1 and 2 already serialized them into the opening tag!
4. **HTML5 Void Elements (`VoidElem` vs. `Elem`):**
   `View.input`, `View.imgEl`, `View.linkTag`, and `View.metaTag` construct `View.VoidElem` (`lines 306-309`, alongside `View.voidEl` at `line 109`), running Passes 1 and 2 and stopping right after `'>'` so invalid `</input>` or `</img>` closing tags can never confuse browsers or HTML parsers.
5. **Pre-Escaped Leaf Fast Paths (`View.elText`, `View.link`, `View.img`, `View.flix:111-114, 315-358`):**
   Look at `View.elText` (`lines 111-114`) and `View.link` (`lines 329-330`):

```flix
pub def elText(tag: String, content: String): View = {
    let safeTag = sanitizeTagName(tag);
    View.Raw("<" + safeTag + ">" + escapeHtml(content) + "</" + safeTag + ">")
}

pub def link(url: String, labelText: String): View =
    View.Raw("<a href=\"" + escapeHtml(sanitizeUrl(url)) + "\">" + escapeHtml(labelText) + "</a>")
```

   Why do shorthands like `tdText`, `thText`, `liText`, `pText`, `codeText`, `link`, `img`, `stylesheet`, and `scriptSrc` build `View.Raw` strings directly instead of allocating `View.Elem("td", Vector#{ View.Text(s) })`? When an admin index renders a 200-row × 8-column table (`1,600` `<td>` cells with zero attributes), `View.tdText(cell)` skips allocating 1,600 `Vector` wrappers and skips Passes 1 and 2 altogether—while enforcing the **exact same `sanitizeTagName`, `sanitizeUrl`, and `escapeHtml` guarantees**!

---

## 2. Verbatim Dissection of All Four Context-Sensitive XSS Shields (`View.flix`)

Many server-side HTML libraries simply escape `&`, `<`, `>`, `"`, and `'` and declare victory over Cross-Site Scripting (XSS). **Entity escaping alone leaves three severe XSS vectors wide open.** Let's inspect all four shields in `View.flix`:

```mermaid
flowchart TD
    In["View AST Node"] --> L1["Layer 1: Tag & Attribute Identifier Whitelists (sanitizeTagName / isValidAttrName)"]
    L1 --> L2["Layer 2: Zero-Alloc Fast-Scan Entity Escaping (needsEscape + appendEscapedSlow)"]
    L2 --> L3["Layer 3: Control-Stripping URI Scheme Guard (isUrlAttrName + sanitizeUrl)"]
    L3 --> L4["Layer 4: Raw-Text <script> & <style> Breakout Guard (escapeInlineScript / escapeInlineStyle)"]
```

### Layer 1: Tag & Attribute Identifier Validation (`View.flix:559-598`)

If dynamic code ever calls `View.el(userTag, ...)` or `View.attr(userAttrKey, "1")`, an unvalidated attribute name like `x="1" onload="alert(1)` breaks out of attribute position without using a single unescaped character in the attribute *value*! Read `sanitizeTagName` and `isValidAttrName` (`lines 580-598`, alongside `isValidTagName` at `lines 559-578`):

```flix
def sanitizeTagName(tag: String): String =
    if (isValidTagName(tag)) tag else "div"

def isValidAttrName(name: String): Bool = {
    let len = String.length(name);
    if (len <= 0) false
    else {
        def check(i: Int32): Bool =
            if (i >= len) true
            else {
                let c = String.charAt(i, name);
                let cp = Char.toBmpCodePoint(c);
                let forbidden = cp <= 32 or cp == 127 or c == '"' or c == '\'' or
                                c == '>' or c == '<' or c == '/' or c == '=' or c == '`';
                if (forbidden) false else check(i + 1)
            };
        check(0)
    }
}
```

- `isValidTagName` enforces strict ASCII `[A-Za-z][A-Za-z0-9-]*` (covering standard HTML5 tags and custom Web Components like `<my-widget>`), degrading anything else safely to `"div"`.
- `isValidAttrName` blocks ASCII whitespace/control bytes (`cp <= 32`, `127`), quotes (`"`, `'`, **and backtick `` ` ``**, which legacy parsers treated as an attribute delimiter!), `<`, `>`, `/`, and `=`. Better yet, `isValidAttrName` is checked at *both* `View.attr` / `View.boolAttr` construction (`lines 146, 154`) and `writeNodeNonClassAttrs` serialization (`line 541`) so even direct `View.Attr(...)` enum construction cannot smuggle a bad attribute name.

### Layer 2: Zero-Allocation Fast-Scan Entity Escaping (`View.flix:364-372, 688-722`)

Read `needsEscape` and `appendEscaped` (`lines 688-704`, backed by `appendEscapedSlow` at `lines 706-722`):

```flix
def needsEscape(s: String): Bool = {
    let len = String.length(s);
    def loop(i) =
        if (i >= len) false
        else {
            let c = String.charAt(i, s);
            if (c == '&' or c == '<' or c == '>' or c == '"' or c == '\'') true
            else loop(i + 1)
        };
    loop(0)
}

def appendEscaped(s: String, sb: StringBuilder[r]): Unit \ {Read[r], Write[r]} =
    if (not needsEscape(s))
        StringBuilder.appendString(s, sb)
    else
        appendEscapedSlow(s, sb)
```

In a typical dashboard table, 95% of rendered strings (`"Order #1042"`, `"Shipped"`, `"$49.00"`, `"product-card"`) contain zero HTML metacharacters. `needsEscape` scans `String.charAt` in place with zero heap allocation and blasts clean strings straight into `sb` via native `StringBuilder.appendString(s, sb)`, dropping into character-by-character `appendEscapedSlow` (`&amp;`, `&lt;`, `&gt;`, `&quot;`, `&#39;`) only when one of the five characters actually appears.

### Layer 3: Control-Stripping URI Scheme Neutralizer (`isUrlAttrName` & `sanitizeUrl`, `View.flix:600-659`)

Suppose an attacker sets their profile link to `"  jAvA\t\nScRiPt:fetch('/admin/delete',{method:'POST'})"`. Notice that string has **zero `&`, `<`, `>`, or `"` characters**—HTML entity escaping leaves it executable, and per the WHATWG URL parser spec, **browsers strip all ASCII tab/newline/CR characters (`<= 0x20`) from inside URI schemes before dispatching `javascript:`!**

Read `isUrlAttrName` and `sanitizeUrl` (`View.flix:600-605, 612-659`) verbatim:

```flix
def isUrlAttrName(name: String): Bool = {
    let low = String.toLowerCase(name);
    low == "href" or low == "src" or low == "action" or low == "formaction" or
    low == "xlink:href" or low == "hx-get" or low == "hx-post" or
    low == "hx-put" or low == "hx-patch" or low == "hx-delete"
}

pub def sanitizeUrl(raw: String): String = {
    // Strip ASCII whitespace & control characters (<= 0x20, 0x7F) when inspecting the scheme
    let normalized = region rc {
        let sb = StringBuilder.empty(rc);
        let len = String.length(raw);
        def loop(i: Int32): Unit \ {Read[rc], Write[rc]} =
            if (i >= len) ()
            else {
                let c = String.charAt(i, raw);
                let cp = Char.toBmpCodePoint(c);
                if (cp > 32 and cp != 127) StringBuilder.append(Char.toLowerCase(c), sb) else ();
                loop(i + 1)
            };
        loop(0);
        StringBuilder.toString(sb)
    };
    // Find the first ':', '/', '?', or '#'
    let nLen = String.length(normalized);
    def findSchemeEnd(i: Int32): Option[Int32] =
        if (i >= nLen) None
        else match String.charAt(i, normalized) {
            case ':' => Some(i)
            case '/' => None
            case '?' => None
            case '#' => None
            case _   => findSchemeEnd(i + 1)
        };
    match findSchemeEnd(0) {
        case None => raw
        case Some(colonIdx) =>
            let scheme = String.sliceLeft({end = colonIdx}, normalized);
            if (scheme == "http" or scheme == "https" or scheme == "mailto" or scheme == "tel")
                raw
            else if (scheme == "data") {
                let rest = String.sliceRight({start = colonIdx + 1}, normalized);
                let safeImg =
                    String.startsWith({prefix = "image/png;base64,"}, rest) or
                    String.startsWith({prefix = "image/jpeg;base64,"}, rest) or
                    String.startsWith({prefix = "image/jpg;base64,"}, rest) or
                    String.startsWith({prefix = "image/gif;base64,"}, rest) or
                    String.startsWith({prefix = "image/webp;base64,"}, rest) or
                    String.startsWith({prefix = "image/avif;base64,"}, rest);
                if (safeImg) raw else "about:blank"
            } else {
                "about:blank"
            }
    }
}
```

Admire three surgical details in `sanitizeUrl`:
1. **HTMX Attributes Protected Too:** `isUrlAttrName` covers not only `href`, `src`, `action`, `formaction`, and SVG `xlink:href`, but also **`hx-get`, `hx-post`, `hx-put`, `hx-patch`, and `hx-delete`**.
2. **Relative URLs Containing Colons Aren't Clobbered (`findSchemeEnd`):** What if a legitimate relative URL contains a colon *after* `/` or `?`, like `"/events/2026-03-15T10:30:00Z"` or `"?filter=status:open"`? Because `findSchemeEnd` returns `None` the instant it encounters `'/'`, `'?'`, or `'#'` *before* `':'`, relative paths with colons pass through 100% untouched!
3. **`data:image/svg+xml` Deliberately Blocked:** Under `scheme == "data"`, only the six inert base64 raster formats (`png`, `jpeg`, `jpg`, `gif`, `webp`, `avif`) are permitted; `data:text/html` and `data:image/svg+xml` (which executes `<script>` inside SVG!) rewrite deterministically to `"about:blank"`.

### Layer 4: Raw-Text `<script>` & `<style>` Breakout Escapers (`View.flix:396-458, 665-686`)

Why does `renderNode` (`lines 396-401`) switch to `renderRawTextChildren(escapeInlineScript, ...)` when `safeTag == "script"` and `renderRawTextChildren(escapeInlineStyle, ...)` when `safeTag == "style"` instead of calling `renderVectorChildren`?

Because per the HTML5 specification, `<script>` and `<style>` are **Raw Text Elements**:
1. Inside `<script>`, the browser HTML parser **does NOT decode HTML entities**—if you escaped `if (a < b && c)` into `if (a &lt; b &amp;&amp; c)`, the JavaScript engine fails with a syntax error!
2. Conversely, the HTML5 Script Data tokenizer exits `<script>` the instant it sees the case-insensitive 8-character sequence `</script` (even inside a JS string literal `const msg = "</script><script>evil()</script>";`!), and enters the notorious HTML5 *Script Data Double Escaped State* when it sees unescaped `<!--`!

Look at `escapeInlineScript` (`View.flix:425-458`) verbatim:

```flix
def escapeInlineScript(js: String): String = {
    let len = String.length(js);
    region rc {
        let sb = StringBuilder.empty(rc);
        def loop(i: Int32): Unit \ {Read[rc], Write[rc]} =
            if (i >= len) ()
            else {
                let c = String.charAt(i, js);
                if (c == '<') {
                    if (i + 8 <= len and String.toLowerCase(String.slice({start = i}, {end = i + 8}, js)) == "</script") {
                        StringBuilder.appendString("<\\/script", sb);
                        loop(i + 8)
                    } else if (i + 4 <= len and String.slice({start = i}, {end = i + 4}, js) == "<!--") {
                        StringBuilder.appendString("<\\!--", sb);
                        loop(i + 4)
                    } else {
                        StringBuilder.append(c, sb);
                        loop(i + 1)
                    }
                } else if (c == '\u2028') {
                    StringBuilder.appendString("\\u2028", sb);
                    loop(i + 1)
                } else if (c == '\u2029') {
                    StringBuilder.appendString("\\u2029", sb);
                    loop(i + 1)
                } else {
                    StringBuilder.append(c, sb);
                    loop(i + 1)
                }
            };
        loop(0);
        StringBuilder.toString(sb)
    }
}
```

Whether a caller builds `View.script(Vector#{ View.text(js) })`, `View.script(Vector#{ View.raw(js) })`, or `View.inlineScript(js)` (`lines 357-358`), `</script` becomes `<\/script`, `<!--` becomes `<\!--`, JS line-breaking Unicode separators `\u2028` and `\u2029` are escaped, and `escapeInlineStyle` (`lines 665-686`) neutralizes case-insensitive `</style` into `<\/` + original casing while preserving CSS operators untouched!

---

## 3. Complete Walkthrough of `Weft.Htmx` (`src/Weft/Htmx.flix:1-281`)

HTMX lets server-rendered applications deliver snappy partial-DOM updates without maintaining a duplicate client-side state store. Yet almost every team wiring HTMX headers manually hits **three production bugs** in week one. Let's walk through all four sections of [`src/Weft/Htmx.flix`](../src/Weft/Htmx.flix) (`281` lines).

### Part A: The Nine `HX-*` Request Inspectors & The `wantsFragment` Law (`Htmx.flix:20-100`)

Every request inspector in `Htmx.flix` comes in two flavors—an ambient `\ Req` reader for handlers and a pure `*On(req: Request)` function for middlewares and tests:

| Ambient `\ Req` Reader | Pure `Request` Reader | HTTP Header Inspected | Purpose & Exact Semantics |
|---|---|---|---|
| `Htmx.isRequest()` | `isRequestOn(req)` | `HX-Request` | `true` iff trimmed lowercase value equals `"true"` (`headerIsTrue`, `lines 275-279`) |
| `Htmx.isBoosted()` | `isBoostedOn(req)` | `HX-Boosted` | `true` when request came from an `hx-boost="true"` progressive link or form |
| `Htmx.isHistoryRestore()` | `isHistoryRestoreOn(req)` | `HX-History-Restore-Request` | `true` when browser Back button missed HTMX's `localStorage` snapshot cache |
| **`Htmx.wantsFragment()`** | **`wantsFragmentOn(req)`** | `HX-Request`, `HX-Boosted`, `HX-History-Restore-Request` | **`isRequestOn(req) and (not isBoostedOn(req)) and (not isHistoryRestoreOn(req))`** |
| `Htmx.currentUrl()` | `currentUrlOn(req)` | `HX-Current-URL` | Browser's current location bar URL before the HTMX request |
| `Htmx.prompt()` | `promptOn(req)` | `HX-Prompt` | User text entered into an `hx-prompt="..."` dialog |
| `Htmx.target()` | `targetOn(req)` | `HX-Target` | DOM `id` of the target swap container (enables multi-target route branching!) |
| `Htmx.triggerId()` | `triggerIdOn(req)` | `HX-Trigger` | DOM `id` of the element that initiated the request |
| `Htmx.triggerName()` | `triggerNameOn(req)` | `HX-Trigger-Name` | `name` attribute of the form control that initiated the request |

Memorize `wantsFragmentOn` (`lines 54-55`)—it defeats **HTMX Bug #1**:
- When a user clicks an `hx-boost="true"` navigation link or presses the Back button during an `HX-History-Restore-Request: true` cache miss, HTMX sends **`HX-Request: true` AND expects a full `<!DOCTYPE html>` page**! Naive `if (isRequest()) renderFragment()` checks wipe out your navbar, `<head>`, and footer! `wantsFragment()` returns `true` *only* for genuine partial-target swaps.

### Part B: Progressive-Enhancement Combinators, `Vary: HX-Request` & `286` Polling (`Htmx.flix:109-187`)

Read `pageOrFragment`, `fragmentOrRedirect`, `redirect`, `redirectOrSeeOther`, `location`, `refresh`, and `stopPolling` (`lines 125-187`, docstrings elided) verbatim:

```flix
pub def pageOrFragment(
    fullPage: Unit -> View \ ef,
    partialView: Unit -> View \ ef
): Response \ {Req} + ef = {
    let res = if (wantsFragment())
        fragment(partialView())
    else
        View.toResponse(fullPage());
    Response.appendVary("HX-Request", res)
}

pub def fragmentOrRedirect(partialView: View, fallbackUrl: String): Response \ Req = {
    let safeUrl = View.sanitizeUrl(fallbackUrl);
    let res = if (wantsFragment())
        fragment(partialView)
    else
        Response.seeOther(safeUrl);
    Response.appendVary("HX-Request", res)
}

pub def redirect(url: String): Response =
    Response.ok("") |> Response.withHeader("HX-Redirect", View.sanitizeUrl(url))

pub def redirectOrSeeOther(url: String): Response \ Req = {
    let safeUrl = View.sanitizeUrl(url);
    let res = if (isRequest()) redirect(safeUrl) else Response.seeOther(safeUrl);
    Response.appendVary("HX-Request", res)
}

pub def location(url: String): Response =
    Response.ok("") |> Response.withHeader("HX-Location", View.sanitizeUrl(url))

pub def refresh(): Response =
    Response.ok("") |> Response.withHeader("HX-Refresh", "true")

pub def stopPolling(): Response =
    Response.ok("") |> Response.withStatus(Status.custom(286, "Stop Polling"))
```

Look at all four engineering details in those seven combinators:
1. **Lazy Thunks in `pageOrFragment`:** Both `fullPage` and `partialView` are `Unit -> View \ ef` thunks—when an HTMX live-filter swap requests `partialView()`, `fullPage()` (and any sidebar/layout queries inside it!) never executes.
2. **Defeating HTMX Bug #2 (Back-Button Raw-HTML Cache Poisoning via `Vary: HX-Request`):**
   Suppose `/products?q=keyboard` uses `hx-push-url="true"` and returns a partial `<table>` fragment without `Vary: HX-Request`. The user clicks a product, then hits the browser's **Back** button (or `Cmd+R`). The browser's HTTP disk cache serves the cached `<table>` fragment as a top-level document—rendering unstyled raw HTML with no `<head>` or CSS! Calling `Response.appendVary("HX-Request", res)` on every progressive combinator partitions browser and CDN caches cleanly between full pages and partial fragments.
3. **Why `redirectOrSeeOther` Checks `isRequest()` Instead of `wantsFragment()`:**
   Look closely at line `166`! On a `POST /orders` mutation from an `hx-boost="true"` form—or from a partial modal `#checkout-modal` that needs to redirect the *entire* browser window to `/orders/1042/confirmation` after success—returning HTTP `303` to a partial `#checkout-modal` target would swap the confirmation page *inside the tiny modal box*! Checking `isRequest()` emits `200 OK` with `HX-Redirect: /orders/1042/confirmation` for *any* HTMX XHR (triggering clean top-level navigation) while emitting standard `303 See Other` when JavaScript is disabled.
4. **Defeating HTMX Bug #3 (`HX-Redirect` / `HX-Location` DOM XSS) & `286 Stop Polling`:**
   HTMX reads `HX-Redirect` and assigns `window.location.href = url` in JS, where `"javascript:..."` executes immediate DOM XSS! Passing every URL through `View.sanitizeUrl` neutralizes scheme attacks at the gate. Meanwhile, `Htmx.stopPolling()` emits HTMX's dedicated HTTP `286` status code, cleanly halting `hx-trigger="every 2s"` background job-progress pollers once a job finishes.

### Part C: Response Header Overrides, Out-of-Band Swaps & JSON-Safe CSRF (`Htmx.flix:194-271`)

Rounding out `Htmx.flix` are nine `Response -> Response` header combinators (`lines 194-227`) plus out-of-band and CSRF view helpers (`lines 238-271`):
- **Client Event Timing (`withTrigger`, `withTriggerJson`, `withTriggerAfterSwap`, `withTriggerAfterSettle`):** Fires custom browser events immediately upon XHR receipt (`HX-Trigger`, e.g. `withTriggerJson(JObject(Map#{"showToast" => JString("Saved!")}))`), right after DOM replacement (`HX-Trigger-After-Swap`), or after CSS settle transitions finish (`HX-Trigger-After-Settle`).
- **Server-Driven Swap Overrides (`withRetarget`, `withReswap`, `withReselect`, `withPushUrl`, `withReplaceUrl`):**
  Particularly valuable on `422` validation errors! Suppose `<form hx-post="/coupons" hx-target="#coupons-tbody" hx-swap="beforeend">` submits invalid data: instead of appending an error box inside `<tbody>`, the server returns `Htmx.fragmentWithStatus(Status.unprocessableEntity(), renderForm(fv)) |> Htmx.withRetarget("#coupon-form-card") |> Htmx.withReswap("outerHTML")` (and note `withPushUrl` and `withReplaceUrl` both run `View.sanitizeUrl(url)`!).
- **Multi-Region Out-of-Band Updates (`oob` & `oobWith`, `lines 238-253`):**
  `Htmx.oob("span", "nav-cart-count", View.text("${count}"))` emits `<span id="nav-cart-count" hx-swap-oob="true">3</span>` alongside your primary fragment so one `POST /cart/add` updates both the product button and the top-navbar cart badge in a single roundtrip.
- **Injection-Proof Body-Level CSRF (`csrfHeadersAttr` & `sessionCsrfHeadersAttr`, `lines 260-271`):**

```flix
pub def csrfHeadersAttr(tok: String): View = {
    let headerName = Csrf.headerName(Csrf.defaultConfig());
    let payload = JObject(Map#{headerName => JString(tok)});
    View.hxHeaders(Json.toCompactString(payload))
}
```

  Notice `csrfHeadersAttr` never builds JSON by string concatenation (`"{\"X-CSRF-Token\":\"" + tok + "\"}"`): it constructs a real `JObject`, serializes it via `Json.toCompactString` (escaping any JSON metacharacters), and passes that string to `View.hxHeaders` (which HTML-escapes quotes into `hx-headers="{&quot;X-CSRF-Token&quot;:...}"`). Drop `Htmx.sessionCsrfHeadersAttr()` onto `View.body(...)` once in your layout, and every `hx-post`, `hx-put`, `hx-patch`, and `hx-delete` on the page satisfies `Csrf.middleware` automatically!

### End-to-End Progressive Enhancement Trace Across Three Client Modes

Watch how a single pair of `Weft.View` + `Weft.Htmx` handlers serves **three different browser capabilities** without duplicating business logic or templates:

```flix
pub def appShell(cartCount: Int32, mainContent: View): View \ {Session, Random} =
    View.document(View.html(Vector#{
        View.lang("en"),
        View.head(Vector#{ View.metaCharset("utf-8"), View.titleText("Store"), View.scriptSrc("/static/htmx.min.js") }),
        View.body(Vector#{
            View.hxBoost(true),
            Htmx.sessionCsrfHeadersAttr(),
            View.nav(Vector#{
                View.a(Vector#{ View.href("/catalog"), View.text("Catalog") }),
                View.span(Vector#{ View.id("nav-cart-count"), View.text("${cartCount}") })
            }),
            View.main_(Vector#{ View.id("main"), mainContent })
        })
    }))

pub def catalogRoute(): Response \ {Req, Session, Random, Catalog, Cart} = {
    let qOpt = Req.queryParam("q");
    let items = Catalog.search(qOpt);
    Htmx.pageOrFragment(
        () -> appShell(Cart.itemCount(), renderCatalogSection(qOpt, items)),
        () -> renderCatalogGrid(items)
    )
}

pub def addToCartRoute(): Response \ {Req, HttpError, Cart} = {
    let sku = Req.requireFormField("sku");
    let newCount = Cart.addSku(sku);
    let patchView = View.frag(Vector#{
        View.span(Vector#{ View.cls("added-pill"), View.text("In Cart") }),
        Htmx.oob("span", "nav-cart-count", View.text("${newCount}"))
    });
    Htmx.fragmentOrRedirect(patchView, "/cart")
        |> Htmx.withTriggerJson(JObject(Map#{"cartUpdated" => JString(sku)}))
}
```

Trace all three browser execution paths through those three functions:
1. **JavaScript Disabled (or Slow Mobile Network Before `htmx.min.js` Loads):**
   - `GET /catalog` sends no `HX-Request` header → `wantsFragment()` is `false` → `pageOrFragment` renders the full `<!DOCTYPE html>` `appShell` with `Vary: HX-Request`.
   - Submitting the `<form method="post" action="/cart/add">` (with `FormView.csrfInput` / `Csrf.hiddenInput()`) sends no `HX-Request` header → `fragmentOrRedirect` returns `303 See Other` (`Location: /cart`, `Vary: HX-Request`), completing a textbook Post/Redirect/Get mutation!
2. **Progressive `hx-boost="true"` Navbar Click (`<a href="/catalog">`):**
   - HTMX intercepts the click and sends `GET /catalog` with **`HX-Request: true` AND `HX-Boosted: true`**.
   - `Htmx.wantsFragment()` evaluates `true and (not true)` → **`false`**! `pageOrFragment` serves the full `appShell` (`Vary: HX-Request`), keeping `<nav>` and `<head>` intact while swapping `<body>` without a browser page flash.
3. **Targeted HTMX Live Search & Add-to-Cart Swap:**
   - Typing into `<input name="q" hx-get="/catalog" hx-target="#catalog-grid" hx-push-url="true">` sends `HX-Request: true` (not boosted) → `wantsFragment()` is `true` → `pageOrFragment` skips `Cart.itemCount()` and `appShell` entirely, returning *only* `renderCatalogGrid(items)` with `Vary: HX-Request` (so hitting the browser's Back button later never displays raw grid HTML from disk cache!).
   - Clicking `<button hx-post="/cart/add" hx-vals='{"sku":"KB-01"}' hx-target="this" hx-swap="outerHTML">` automatically attaches `X-CSRF-Token` from `<body>`'s `hx-headers`, swaps `"In Cart"` onto the button, updates `<span id="nav-cart-count">` in the top navbar out-of-band via `Htmx.oob`, and fires the client `cartUpdated` event via `HX-Trigger`—all in one sub-millisecond roundtrip!

---

## 4. Mainstream UI Architecture Comparison & Maintainer Playbook

| Dimension | React SPA / Next.js RSC (TypeScript) | Phoenix LiveView (Elixir) | Go `templ` + HTMX | Jinja2 / ERB + HTMX (Python/Ruby) | **Weft (`Weft.View` + `Weft.Htmx`)** |
|---|---|---|---|---|---|
| **Build Pipeline** | Webpack / Turbopack + Node bundler + hydration bundles | `esbuild` + persistent stateful WebSocket per tab | `templ generate` pre-compile codegen step | Zero build, *but* untyped runtime templates | **Zero frontend build step, zero codegen—compiled directly by `flix`** |
| **Server Memory per Idle Tab** | Stateless HTTP | Stateful server process holding DOM diff tree per open tab | Stateless HTTP | Stateless HTTP | **Stateless HTTP (`~0` bytes per idle tab; rolling deploys never drop user state!)** |
| **XSS Context Awareness** | JSX escapes text/attrs, *allows* `href="javascript:..."` warning/exploit in many versions | HEEx validates tags & escapes attrs; `javascript:` URLs need care | Context-aware Go `html/template`-style URL/JS escaping | Context-blind HTML entity escaping only (`javascript:` & `</script` vulnerable!) | **4-layer AST shield: tag/attr whitelists, entities, `javascript:`/`data:` rewrite, `</script` guard** |
| **E2E Test Speed** | Headless Chromium / Playwright (`500ms–3,000ms` per test) | Fast `Phoenix.LiveViewTest` (~ms in-process!) | `httptest` + Go HTML parser | Capybara / Rack::Test | **In-process `TestSession` (`withAutoCsrf`) runs multi-page journeys in `<1ms` with zero browser binary!** |

> [!WARNING]
> **Maintainer Rules for `View.flix` and `Htmx.flix`**
> 1. **Keep `View.raw` strictly out of reach of untrusted strings:** `View.raw` exists only for `<!DOCTYPE html>`, trusted static SVG icons, and `View.elText` / shorthand helpers (`View.flix:111-114, 315-358`) that manually apply `sanitizeTagName`, `sanitizeUrl`, and `escapeHtml` before wrapping in `View.Raw`.
> 2. **Register any future URL-bearing HTML/HTMX attributes in `isUrlAttrName` (`View.flix:600-605`):** Whenever a new attribute can trigger navigation or fetch requests, adding its lowercase name to `isUrlAttrName` automatically protects both `View.attr` and `writeNodeNonClassAttrs`.
> 3. **Always emit `Vary: HX-Request` whenever a route branches on `HX-*` headers:** Use `Htmx.pageOrFragment`, `Htmx.fragmentOrRedirect`, or `Response.appendVary("HX-Request", res)` so browser Back-button navigation and intermediate caches never confuse fragments with full documents.

That concludes **Part II**. Next, **Part III (Chapters 10 & 11)** takes a dedicated deep dive into Weft's entire identity, cryptography, filesystem, and network security architecture—showing every attack vector Weft defeats and why each check is written the exact way it is.

---

[← Previous: Chapter 08](08-endpoints-form-pivot-formview-and-openapi.md) · [Table of Contents](README.md) · [Next: Chapter 10 →](10-cookies-sessions-and-csrf.md)
