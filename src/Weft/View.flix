pub mod Weft.View {
    use Weft.IntoResponse
    use Weft.Response
    use Weft.Status
    use Weft.View

    ///
    /// Pure, immutable, XSS-safe HTML representation uniting attributes and child nodes
    /// into a single algebraic data type (`Vector#{ ... }`) for zero-effect, single-pass
    /// HTML rendering.
    ///
    /// `Weft.View` builds plain Flix values with zero effect continuations, zero per-tag
    /// closures, and zero region parameters in view signatures — rendering an entire document
    /// in one pass into a single `StringBuilder`. All text and attribute values are
    /// HTML-escaped by default (`raw(...)` is explicit opt-in), and multiple `cls(...)`
    /// calls automatically merge into a single `class="..."` attribute.
    ///
    /// Example:
    /// ```flix
    /// View.div(Vector#{
    ///     View.cls("card"),
    ///     View.h2Text("Hello, ${name}"),
    ///     View.p(Vector#{ View.cls("muted"), View.text(bio) })
    /// })
    /// ```
    ///
    pub enum View with Eq {
        case Empty
        case Text(String)
        case Raw(String)
        case Attr(String, Option[String])
        case Class(String)
        case Elem(String, Vector[View])
        case VoidElem(String, Vector[View])
        case Frag(Vector[View])
        case ListFrag(List[View])
    }

    instance ToString[View] {
        pub def toString(v: View): String =
            Weft.View.render(v)
    }

    instance IntoResponse[View] {
        pub def intoResponse(v: View): Response =
            Response.html(Weft.View.render(v))
    }

    // --- Rendering Entry Points ---

    ///
    /// Renders a `View` tree directly into an HTML `String` using a single `StringBuilder`
    /// with zero algebraic effects and zero intermediate element strings.
    ///
    pub def render(v: View): String = region rc {
        let sb = StringBuilder.empty(rc);
        renderNode(v, sb);
        StringBuilder.toString(sb)
    }

    ///
    /// Renders `v` into a `200 OK` `text/html; charset=utf-8` `Response`.
    ///
    pub def toResponse(v: View): Response =
        Response.html(render(v))

    ///
    /// Renders `v` into a `text/html; charset=utf-8` `Response` with a custom `Status`.
    ///
    pub def toResponseWithStatus(st: Status, v: View): Response =
        Response.html(render(v)) |> Response.withStatus(st)

    ///
    /// Wraps `v` in a complete HTML5 document with a leading `<!DOCTYPE html>`.
    ///
    pub def document(v: View): View =
        View.Frag(Vector#{ doctype(), v })

    ///
    /// Builds a complete HTML5 page with UTF-8 charset, responsive viewport, and `<title>`.
    ///
    pub def page(pageTitle: String, bodyContent: View): View =
        pageWithHead(pageTitle, View.Empty, bodyContent)

    ///
    /// Builds a complete HTML5 page with custom `<head>` nodes (stylesheets, scripts, meta tags).
    ///
    pub def pageWithHead(pageTitle: String, extraHead: View, bodyContent: View): View =
        View.Frag(Vector#{
            View.Raw("<!DOCTYPE html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><title>"),
            View.Text(pageTitle),
            View.Raw("</title>"),
            extraHead,
            View.Raw("</head><body>"),
            bodyContent,
            View.Raw("</body></html>")
        })

    // --- Core Primitives & Control-Flow Helpers ---

    pub def empty(): View = View.Empty
    pub def doctype(): View = View.Raw("<!DOCTYPE html>")
    pub def text(s: String): View = View.Text(s)
    pub def raw(s: String): View = View.Raw(s)
    pub def frag(nodes: Vector[View]): View = View.Frag(nodes)
    pub def fragList(nodes: List[View]): View = View.ListFrag(nodes)

    pub def el(tag: String, items: Vector[View]): View = View.Elem(sanitizeTagName(tag), items)
    pub def voidEl(tag: String, items: Vector[View]): View = View.VoidElem(sanitizeTagName(tag), items)

    pub def elText(tag: String, content: String): View = {
        let safeTag = sanitizeTagName(tag);
        View.Raw("<" + safeTag + ">" + escapeHtml(content) + "</" + safeTag + ">")
    }

    ///
    /// Maps `xs` to `View` nodes without allocating an intermediate `Vector`.
    ///
    pub def each(xs: List[a], f: a -> View \ ef): View \ ef =
        View.ListFrag(List.map(f, xs))

    ///
    /// Includes `node` when `cond` is `true`, otherwise `View.Empty`.
    ///
    pub def when(cond: Bool, node: View): View =
        if (cond) node else View.Empty

    ///
    /// Lazily builds a `View` only when `cond` is `true`.
    ///
    pub def whenLazy(cond: Bool, f: Unit -> View \ ef): View \ ef =
        if (cond) f() else View.Empty

    ///
    /// Renders `f(v)` when `opt` is `Some(v)`, otherwise `View.Empty`.
    ///
    pub def whenSome(opt: Option[a], f: a -> View \ ef): View \ ef = match opt {
        case Some(v) => f(v)
        case None    => View.Empty
    }

    // --- Attributes ---

    pub def attr(name: String, v: String): View =
        if (name == "class") cls(v)
        else if (not isValidAttrName(name)) View.Empty
        else if (isUrlAttrName(name)) View.Attr(name, Some(sanitizeUrl(v)))
        else View.Attr(name, Some(v))

    pub def attrIf(cond: Bool, name: String, v: String): View =
        if (cond) attr(name, v) else View.Empty

    pub def boolAttr(name: String, cond: Bool): View =
        if (cond and isValidAttrName(name)) View.Attr(name, None) else View.Empty

    pub def cls(className: String): View = {
        let trimmed = String.trim(className);
        if (String.isEmpty(trimmed)) View.Empty else View.Class(trimmed)
    }

    pub def clsIf(cond: Bool, className: String): View =
        if (cond) cls(className) else View.Empty

    pub def data(key: String, v: String): View = attr("data-${key}", v)
    pub def aria(key: String, v: String): View = attr("aria-${key}", v)

    // Common global & element attributes
    pub def id(v: String): View           = attr("id", v)
    pub def styleAttr(v: String): View    = attr("style", v)
    pub def titleAttr(v: String): View    = attr("title", v)
    pub def lang(v: String): View         = attr("lang", v)
    pub def role(v: String): View         = attr("role", v)
    pub def tabindex(n: Int32): View      = attr("tabindex", "${n}")
    pub def hidden(): View                = View.Attr("hidden", None)

    pub def href(v: String): View         = attr("href", v)
    pub def src(v: String): View          = attr("src", v)
    pub def alt(v: String): View          = attr("alt", v)
    pub def rel(v: String): View          = attr("rel", v)
    pub def target(v: String): View       = attr("target", v)
    pub def width(v: String): View        = attr("width", v)
    pub def height(v: String): View       = attr("height", v)
    pub def loading(v: String): View      = attr("loading", v)

    pub def action(v: String): View       = attr("action", v)
    pub def method(v: String): View       = attr("method", v)
    pub def name(v: String): View         = attr("name", v)
    pub def value(v: String): View        = attr("value", v)
    pub def type_(v: String): View        = attr("type", v)
    pub def placeholder(v: String): View  = attr("placeholder", v)
    pub def for_(v: String): View         = attr("for", v)
    pub def rows(n: Int32): View          = attr("rows", "${n}")
    pub def cols(n: Int32): View          = attr("cols", "${n}")
    pub def autocomplete(v: String): View = attr("autocomplete", v)
    pub def enctype(v: String): View      = attr("enctype", v)
    pub def minAttr(v: String): View      = attr("min", v)
    pub def maxAttr(v: String): View      = attr("max", v)
    pub def stepAttr(v: String): View     = attr("step", v)
    pub def patternAttr(v: String): View  = attr("pattern", v)
    pub def minlength(n: Int32): View     = attr("minlength", "${n}")
    pub def maxlength(n: Int32): View     = attr("maxlength", "${n}")
    pub def accept(v: String): View       = attr("accept", v)

    pub def required(): View              = View.Attr("required", None)
    pub def disabled(): View              = View.Attr("disabled", None)
    pub def checked(): View               = View.Attr("checked", None)
    pub def selected(): View              = View.Attr("selected", None)
    pub def readonly(): View              = View.Attr("readonly", None)
    pub def multiple(): View              = View.Attr("multiple", None)
    pub def autofocus(): View             = View.Attr("autofocus", None)
    pub def defer(): View                 = View.Attr("defer", None)

    // HTMX attributes
    pub def hxGet(url: String): View          = attr("hx-get", url)
    pub def hxPost(url: String): View         = attr("hx-post", url)
    pub def hxPut(url: String): View          = attr("hx-put", url)
    pub def hxPatch(url: String): View        = attr("hx-patch", url)
    pub def hxDelete(url: String): View       = attr("hx-delete", url)
    pub def hxTarget(sel: String): View       = attr("hx-target", sel)
    pub def hxSwap(mode: String): View        = attr("hx-swap", mode)
    pub def hxSwapOob(mode: String): View     = attr("hx-swap-oob", mode)
    pub def hxSwapOobTrue(): View             = attr("hx-swap-oob", "true")
    pub def hxTrigger(ev: String): View       = attr("hx-trigger", ev)
    pub def hxConfirm(msg: String): View      = attr("hx-confirm", msg)
    pub def hxPushUrl(urlOrBool: String): View    = attr("hx-push-url", urlOrBool)
    pub def hxReplaceUrl(urlOrBool: String): View = attr("hx-replace-url", urlOrBool)
    pub def hxBoost(enabled: Bool): View      = attr("hx-boost", if (enabled) "true" else "false")
    pub def hxVals(jsonExpr: String): View    = attr("hx-vals", jsonExpr)
    pub def hxHeaders(jsonExpr: String): View = attr("hx-headers", jsonExpr)
    pub def hxIndicator(sel: String): View    = attr("hx-indicator", sel)
    pub def hxSelect(sel: String): View       = attr("hx-select", sel)
    pub def hxInclude(sel: String): View      = attr("hx-include", sel)
    pub def hxDisabledElt(sel: String): View  = attr("hx-disabled-elt", sel)
    pub def hxSync(spec: String): View        = attr("hx-sync", spec)
    pub def hxEncodingMultipart(): View       = attr("hx-encoding", "multipart/form-data")

    // --- Document & Section Elements ---

    pub def html(items: Vector[View]): View       = View.Elem("html", items)
    pub def head(items: Vector[View]): View       = View.Elem("head", items)
    pub def title(items: Vector[View]): View      = View.Elem("title", items)
    pub def body(items: Vector[View]): View       = View.Elem("body", items)
    pub def header(items: Vector[View]): View     = View.Elem("header", items)
    pub def footer(items: Vector[View]): View     = View.Elem("footer", items)
    pub def main_(items: Vector[View]): View      = View.Elem("main", items)
    pub def nav(items: Vector[View]): View        = View.Elem("nav", items)
    pub def section(items: Vector[View]): View    = View.Elem("section", items)
    pub def article(items: Vector[View]): View    = View.Elem("article", items)
    pub def aside(items: Vector[View]): View      = View.Elem("aside", items)
    pub def div(items: Vector[View]): View        = View.Elem("div", items)

    // --- Headings & Text Content ---

    pub def h1(items: Vector[View]): View         = View.Elem("h1", items)
    pub def h2(items: Vector[View]): View         = View.Elem("h2", items)
    pub def h3(items: Vector[View]): View         = View.Elem("h3", items)
    pub def h4(items: Vector[View]): View         = View.Elem("h4", items)
    pub def h5(items: Vector[View]): View         = View.Elem("h5", items)
    pub def h6(items: Vector[View]): View         = View.Elem("h6", items)
    pub def p(items: Vector[View]): View          = View.Elem("p", items)
    pub def span(items: Vector[View]): View       = View.Elem("span", items)
    pub def a(items: Vector[View]): View          = View.Elem("a", items)
    pub def strong(items: Vector[View]): View     = View.Elem("strong", items)
    pub def em(items: Vector[View]): View         = View.Elem("em", items)
    pub def small(items: Vector[View]): View      = View.Elem("small", items)
    pub def code(items: Vector[View]): View       = View.Elem("code", items)
    pub def pre(items: Vector[View]): View        = View.Elem("pre", items)
    pub def blockquote(items: Vector[View]): View = View.Elem("blockquote", items)
    pub def details(items: Vector[View]): View    = View.Elem("details", items)
    pub def summary(items: Vector[View]): View    = View.Elem("summary", items)
    pub def figure(items: Vector[View]): View     = View.Elem("figure", items)
    pub def figcaption(items: Vector[View]): View = View.Elem("figcaption", items)

    // --- Lists & Tables ---

    pub def ul(items: Vector[View]): View         = View.Elem("ul", items)
    pub def ol(items: Vector[View]): View         = View.Elem("ol", items)
    pub def li(items: Vector[View]): View         = View.Elem("li", items)
    pub def dl(items: Vector[View]): View         = View.Elem("dl", items)
    pub def dt(items: Vector[View]): View         = View.Elem("dt", items)
    pub def dd(items: Vector[View]): View         = View.Elem("dd", items)
    pub def table(items: Vector[View]): View      = View.Elem("table", items)
    pub def thead(items: Vector[View]): View      = View.Elem("thead", items)
    pub def tbody(items: Vector[View]): View      = View.Elem("tbody", items)
    pub def tfoot(items: Vector[View]): View      = View.Elem("tfoot", items)
    pub def tr(items: Vector[View]): View         = View.Elem("tr", items)
    pub def th(items: Vector[View]): View         = View.Elem("th", items)
    pub def td(items: Vector[View]): View         = View.Elem("td", items)

    // --- Forms & Interactive Elements ---

    pub def form(items: Vector[View]): View       = View.Elem("form", items)
    pub def label(items: Vector[View]): View      = View.Elem("label", items)
    pub def button(items: Vector[View]): View     = View.Elem("button", items)
    pub def select_(items: Vector[View]): View    = View.Elem("select", items)
    pub def optgroup(items: Vector[View]): View   = View.Elem("optgroup", items)
    pub def option(items: Vector[View]): View     = View.Elem("option", items)
    pub def textarea(items: Vector[View]): View   = View.Elem("textarea", items)
    pub def fieldset(items: Vector[View]): View   = View.Elem("fieldset", items)
    pub def legend(items: Vector[View]): View     = View.Elem("legend", items)

    // --- Embedded Resources & Void Elements ---

    pub def style(items: Vector[View]): View      = View.Elem("style", items)
    pub def script(items: Vector[View]): View     = View.Elem("script", items)
    pub def input(items: Vector[View]): View      = View.VoidElem("input", items)
    pub def imgEl(items: Vector[View]): View      = View.VoidElem("img", items)
    pub def linkTag(items: Vector[View]): View    = View.VoidElem("link", items)
    pub def metaTag(items: Vector[View]): View    = View.VoidElem("meta", items)
    pub def br(): View                            = View.Raw("<br>")
    pub def hr(): View                            = View.Raw("<hr>")

    // --- Ergonomic One-Liner Shorthands ---

    pub def titleText(s: String): View   = elText("title", s)
    pub def h1Text(s: String): View      = elText("h1", s)
    pub def h2Text(s: String): View      = elText("h2", s)
    pub def h3Text(s: String): View      = elText("h3", s)
    pub def h4Text(s: String): View      = elText("h4", s)
    pub def pText(s: String): View       = elText("p", s)
    pub def spanText(s: String): View    = elText("span", s)
    pub def liText(s: String): View      = elText("li", s)
    pub def thText(s: String): View      = elText("th", s)
    pub def tdText(s: String): View      = elText("td", s)
    pub def codeText(s: String): View    = elText("code", s)
    pub def strongText(s: String): View  = elText("strong", s)
    pub def emText(s: String): View      = elText("em", s)

    pub def link(url: String, labelText: String): View =
        View.Raw("<a href=\"" + escapeHtml(sanitizeUrl(url)) + "\">" + escapeHtml(labelText) + "</a>")

    pub def img(imgSrc: String, imgAlt: String): View =
        View.Raw("<img src=\"" + escapeHtml(sanitizeUrl(imgSrc)) + "\" alt=\"" + escapeHtml(imgAlt) + "\">")

    pub def metaCharset(charset: String): View =
        View.Raw("<meta charset=\"" + escapeHtml(charset) + "\">")

    pub def metaViewport(): View =
        View.Raw("<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">")

    pub def meta(metaName: String, content: String): View =
        View.Raw("<meta name=\"" + escapeHtml(metaName) + "\" content=\"" + escapeHtml(content) + "\">")

    pub def stylesheet(url: String): View =
        View.Raw("<link rel=\"stylesheet\" href=\"" + escapeHtml(sanitizeUrl(url)) + "\">")

    pub def scriptSrc(url: String): View =
        View.Raw("<script src=\"" + escapeHtml(sanitizeUrl(url)) + "\" defer></script>")

    pub def inlineStyle(css: String): View =
        View.Raw("<style>" + escapeInlineStyle(css) + "</style>")

    ///
    /// Renders an inline `<script>` block without HTML-escaping JS operators (`<`, `&&`, `"`),
    /// while neutralizing `</script` (case-insensitive), `<!--`, and U+2028/U+2029 breakouts.
    ///
    pub def inlineScript(js: String): View =
        View.Raw("<script>" + escapeInlineScript(js) + "</script>")

    ///
    /// Escapes `&`, `<`, `>`, `"`, and `'` for safe HTML text and attribute rendering.
    /// Zero-allocation fast path when no special characters are present.
    ///
    pub def escapeHtml(s: String): String =
        if (not needsEscape(s))
            s
        else
            region rc {
                let sb = StringBuilder.empty(rc);
                appendEscapedSlow(s, sb);
                StringBuilder.toString(sb)
            }

    // --- Single-Pass Streaming Renderer (Zero Effect Overhead) ---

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

    def renderRawTextChildren(esc: String -> String, items: Vector[View], sb: StringBuilder[r]): Unit \ {Read[r], Write[r]} = {
        let len = Vector.length(items);
        def renderOne(v: View): Unit \ {Read[r], Write[r]} = match v {
            case View.Text(s)         => StringBuilder.appendString(esc(s), sb)
            case View.Raw(s)          => StringBuilder.appendString(esc(s), sb)
            case View.Frag(xs)        => renderRawTextChildren(esc, xs, sb)
            case View.ListFrag(xs)    => List.forEach(renderOne, xs)
            case _                    => ()
        };
        def loop(i: Int32): Unit \ {Read[r], Write[r]} =
            if (i >= len) ()
            else {
                renderOne(Vector.get(i, items));
                loop(i + 1)
            };
        loop(0)
    }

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

    def renderVectorChildren(items: Vector[View], sb: StringBuilder[r]): Unit \ {Read[r], Write[r]} = {
        let len = Vector.length(items);
        def loop(i) =
            if (i >= len) ()
            else {
                renderNode(Vector.get(i, items), sb);
                loop(i + 1)
            };
        loop(0)
    }

    def renderListChildren(items: List[View], sb: StringBuilder[r]): Unit \ {Read[r], Write[r]} = match items {
        case Nil => ()
        case x :: rest =>
            renderNode(x, sb);
            renderListChildren(rest, sb)
    }

    def writeAttrs(items: Vector[View], sb: StringBuilder[r]): Unit \ {Read[r], Write[r]} = {
        let openedClass = writeVectorClasses(items, false, sb);
        if (openedClass) StringBuilder.append('"', sb) else ();
        writeVectorNonClassAttrs(items, sb)
    }

    def writeVectorClasses(items: Vector[View], opened: Bool, sb: StringBuilder[r]): Bool \ {Read[r], Write[r]} = {
        let len = Vector.length(items);
        def loop(i, isOpen) =
            if (i >= len) isOpen
            else {
                let nextOpen = writeNodeClasses(Vector.get(i, items), isOpen, sb);
                loop(i + 1, nextOpen)
            };
        loop(0, opened)
    }

    def writeListClasses(items: List[View], opened: Bool, sb: StringBuilder[r]): Bool \ {Read[r], Write[r]} = match items {
        case Nil => opened
        case x :: rest =>
            let nextOpen = writeNodeClasses(x, opened, sb);
            writeListClasses(rest, nextOpen, sb)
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

    def writeVectorNonClassAttrs(items: Vector[View], sb: StringBuilder[r]): Unit \ {Read[r], Write[r]} = {
        let len = Vector.length(items);
        def loop(i) =
            if (i >= len) ()
            else {
                writeNodeNonClassAttrs(Vector.get(i, items), sb);
                loop(i + 1)
            };
        loop(0)
    }

    def writeListNonClassAttrs(items: List[View], sb: StringBuilder[r]): Unit \ {Read[r], Write[r]} = match items {
        case Nil => ()
        case x :: rest =>
            writeNodeNonClassAttrs(x, sb);
            writeListNonClassAttrs(rest, sb)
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

    // --- HTML Tag, Attribute Name, URL, and Inline-Style Safety Helpers ---

    def isValidTagName(tag: String): Bool = {
        let len = String.length(tag);
        if (len <= 0) false
        else {
            let first = String.charAt(0, tag);
            let firstOk = (first >= 'a' and first <= 'z') or (first >= 'A' and first <= 'Z');
            if (not firstOk) false
            else {
                def check(i: Int32): Bool =
                    if (i >= len) true
                    else {
                        let c = String.charAt(i, tag);
                        let ok = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or
                                 (c >= '0' and c <= '9') or c == '-';
                        if (ok) check(i + 1) else false
                    };
                check(1)
            }
        }
    }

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

    def isUrlAttrName(name: String): Bool = {
        let low = String.toLowerCase(name);
        low == "href" or low == "src" or low == "action" or low == "formaction" or
        low == "xlink:href" or low == "hx-get" or low == "hx-post" or
        low == "hx-put" or low == "hx-patch" or low == "hx-delete"
    }

    ///
    /// Neutralizes dangerous URI schemes (`javascript:`, `vbscript:`, `data:text/html`,
    /// `data:image/svg+xml`, etc.) including control-character/whitespace obfuscation,
    /// while preserving relative URLs, `http(s):`, `mailto:`, `tel:`, and raster base64 `data:image/*`.
    ///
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

    ///
    /// Neutralizes case-insensitive `</style` sequences inside `<style>...</style>` so CSS
    /// cannot prematurely close the raw-text element and inject `<script>` markup.
    ///
    def escapeInlineStyle(css: String): String = {
        let lower = String.toLowerCase(css);
        if (not String.contains({substr = "</style"}, lower))
            css
        else
            region rc {
                let sb = StringBuilder.empty(rc);
                let len = String.length(css);
                def loop(i: Int32): Unit \ {Read[rc], Write[rc]} =
                    if (i >= len) ()
                    else if (i + 7 <= len and String.slice({start = i}, {end = i + 7}, lower) == "</style") {
                        StringBuilder.appendString("<\\/", sb);
                        StringBuilder.appendString(String.slice({start = i + 2}, {end = i + 7}, css), sb);
                        loop(i + 7)
                    } else {
                        StringBuilder.append(String.charAt(i, css), sb);
                        loop(i + 1)
                    };
                loop(0);
                StringBuilder.toString(sb)
            }
    }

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

    def appendEscapedSlow(s: String, sb: StringBuilder[r]): Unit \ {Read[r], Write[r]} = {
        let len = String.length(s);
        def loop(i) =
            if (i >= len) ()
            else {
                match String.charAt(i, s) {
                    case '&'  => StringBuilder.appendString("&amp;", sb)
                    case '<'  => StringBuilder.appendString("&lt;", sb)
                    case '>'  => StringBuilder.appendString("&gt;", sb)
                    case '"'  => StringBuilder.appendString("&quot;", sb)
                    case '\'' => StringBuilder.appendString("&#39;", sb)
                    case c    => StringBuilder.append(c, sb)
                };
                loop(i + 1)
            };
        loop(0)
    }

}
