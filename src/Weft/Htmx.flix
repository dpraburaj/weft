pub mod Weft.Htmx {
    use Util.Json
    use Util.Json.Json.{JObject, JString}
    use Weft.Csrf
    use Weft.Random
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Session
    use Weft.Status
    use Weft.View

    // =========================================================================
    // Request Header Inspection (`HX-*`)
    // =========================================================================

    ///
    /// Returns `true` when the active `Req` was initiated by HTMX (`HX-Request: true`).
    ///
    pub def isRequest(): Bool \ Req =
        isRequestOn(Req.current())

    ///
    /// Pure `Request` variant of `isRequest`.
    ///
    pub def isRequestOn(req: Request): Bool =
        headerIsTrue("HX-Request", req)

    ///
    /// Returns `true` when the request came from an `hx-boost="true"` link or form (`HX-Boosted: true`).
    ///
    pub def isBoosted(): Bool \ Req =
        isBoostedOn(Req.current())

    pub def isBoostedOn(req: Request): Bool =
        headerIsTrue("HX-Boosted", req)

    ///
    /// Returns `true` when HTMX is performing a local history cache miss restore (`HX-History-Restore-Request: true`).
    ///
    pub def isHistoryRestore(): Bool \ Req =
        isHistoryRestoreOn(Req.current())

    pub def isHistoryRestoreOn(req: Request): Bool =
        headerIsTrue("HX-History-Restore-Request", req)

    ///
    /// Returns `true` when the request expects a partial HTML fragment rather than a full document
    /// (`HX-Request: true` and neither `HX-Boosted` nor `HX-History-Restore-Request`).
    ///
    pub def wantsFragment(): Bool \ Req =
        wantsFragmentOn(Req.current())

    pub def wantsFragmentOn(req: Request): Bool =
        isRequestOn(req) and (not isBoostedOn(req)) and (not isHistoryRestoreOn(req))

    ///
    /// Returns the browser's current URL reported by HTMX (`HX-Current-URL`), if present.
    ///
    pub def currentUrl(): Option[String] \ Req =
        currentUrlOn(Req.current())

    pub def currentUrlOn(req: Request): Option[String] =
        Request.header("HX-Current-URL", req)

    ///
    /// Returns the user's response to `hx-prompt` (`HX-Prompt`), if present.
    ///
    pub def prompt(): Option[String] \ Req =
        promptOn(Req.current())

    pub def promptOn(req: Request): Option[String] =
        Request.header("HX-Prompt", req)

    ///
    /// Returns the `id` of the target element (`HX-Target`), if present.
    ///
    pub def target(): Option[String] \ Req =
        targetOn(Req.current())

    pub def targetOn(req: Request): Option[String] =
        Request.header("HX-Target", req)

    ///
    /// Returns the `id` of the triggered element (`HX-Trigger`), if present.
    ///
    pub def triggerId(): Option[String] \ Req =
        triggerIdOn(Req.current())

    pub def triggerIdOn(req: Request): Option[String] =
        Request.header("HX-Trigger", req)

    ///
    /// Returns the `name` of the triggered element (`HX-Trigger-Name`), if present.
    ///
    pub def triggerName(): Option[String] \ Req =
        triggerNameOn(Req.current())

    pub def triggerNameOn(req: Request): Option[String] =
        Request.header("HX-Trigger-Name", req)

    // =========================================================================
    // Progressive-Enhancement & Fragment Responses
    // =========================================================================

    ///
    /// Renders `view` as a `200 OK` HTML fragment (`text/html; charset=utf-8`, no `<!DOCTYPE html>`).
    ///
    pub def fragment(view: View): Response =
        View.toResponse(view)

    ///
    /// Renders `view` as an HTML fragment with an explicit HTTP `Status`
    /// (for example `Status.unprocessableEntity()` when returning `422` validation errors).
    ///
    pub def fragmentWithStatus(st: Status, view: View): Response =
        View.toResponseWithStatus(st, view)

    ///
    /// Progressive-enhancement helper for `GET` routes:
    /// - Returns `partialView()` as an HTML fragment when `Htmx.wantsFragment()` is `true`.
    /// - Returns `fullPage()` (`<!DOCTYPE html>...`) for full browser loads, `hx-boost`, and history restores.
    /// - Always appends `Vary: HX-Request` so browser caches and CDNs never mix full documents with fragments.
    ///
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

    ///
    /// Progressive-enhancement helper for `POST` / mutation routes:
    /// - Returns `200 OK` with `partialView` when `Htmx.wantsFragment()` is `true`.
    /// - Returns `303 See Other` (`Location: fallbackUrl`) for standard HTML form submissions.
    /// - Always appends `Vary: HX-Request`.
    ///
    pub def fragmentOrRedirect(partialView: View, fallbackUrl: String): Response \ Req = {
        let safeUrl = View.sanitizeUrl(fallbackUrl);
        let res = if (wantsFragment())
            fragment(partialView)
        else
            Response.seeOther(safeUrl);
        Response.appendVary("HX-Request", res)
    }

    ///
    /// Client-side full-page redirect for HTMX callers (`200 OK` with `HX-Redirect: <url>`).
    /// Sanitizes dangerous URI schemes (`javascript:`, `vbscript:`, `data:text/html`) to prevent DOM XSS.
    ///
    pub def redirect(url: String): Response =
        Response.ok("") |> Response.withHeader("HX-Redirect", View.sanitizeUrl(url))

    ///
    /// Progressive-enhancement redirect that breaks out of partial HTMX targets cleanly:
    /// - Returns `200 OK` with `HX-Redirect: <url>` when `Htmx.isRequest()` is `true`.
    /// - Returns `303 See Other` (`Location: <url>`) otherwise.
    /// - Always appends `Vary: HX-Request`.
    ///
    pub def redirectOrSeeOther(url: String): Response \ Req = {
        let safeUrl = View.sanitizeUrl(url);
        let res = if (isRequest()) redirect(safeUrl) else Response.seeOther(safeUrl);
        Response.appendVary("HX-Request", res)
    }

    ///
    /// Client-side AJAX navigation without full reload (`200 OK` with `HX-Location: <url>`).
    /// Sanitizes dangerous URI schemes (`javascript:`, `vbscript:`, `data:text/html`) to prevent DOM XSS.
    ///
    pub def location(url: String): Response =
        Response.ok("") |> Response.withHeader("HX-Location", View.sanitizeUrl(url))

    ///
    /// Instructs HTMX to perform a full client-side refresh of the current page (`HX-Refresh: true`).
    ///
    pub def refresh(): Response =
        Response.ok("") |> Response.withHeader("HX-Refresh", "true")

    ///
    /// Returns HTTP `286` (HTMX's polling termination status code) to stop an `hx-trigger="every ..."` poller.
    ///
    pub def stopPolling(): Response =
        Response.ok("") |> Response.withStatus(Status.custom(286, "Stop Polling"))

    // =========================================================================
    // Response Header Combinators (`Response -> Response`)
    // =========================================================================

    /// Emits `HX-Trigger: <event>` on `res` so client listeners fire immediately upon receiving the response.
    pub def withTrigger(event: String, res: Response): Response =
        Response.withHeader("HX-Trigger", event, res)

    /// Emits `HX-Trigger: <json>` on `res` to trigger one or more client events with structured JSON payloads.
    pub def withTriggerJson(events: Json, res: Response): Response =
        Response.withHeader("HX-Trigger", Json.toCompactString(events), res)

    /// Emits `HX-Trigger-After-Swap: <event>` on `res`.
    pub def withTriggerAfterSwap(event: String, res: Response): Response =
        Response.withHeader("HX-Trigger-After-Swap", event, res)

    /// Emits `HX-Trigger-After-Settle: <event>` on `res`.
    pub def withTriggerAfterSettle(event: String, res: Response): Response =
        Response.withHeader("HX-Trigger-After-Settle", event, res)

    /// Overrides the target element selector for this response (`HX-Retarget: <selector>`).
    pub def withRetarget(selector: String, res: Response): Response =
        Response.withHeader("HX-Retarget", selector, res)

    /// Overrides the swap strategy for this response (`HX-Reswap: <mode>`).
    pub def withReswap(mode: String, res: Response): Response =
        Response.withHeader("HX-Reswap", mode, res)

    /// Overrides which subset of the response HTML is swapped (`HX-Reselect: <selector>`).
    pub def withReselect(selector: String, res: Response): Response =
        Response.withHeader("HX-Reselect", selector, res)

    /// Pushes `url` onto the browser history stack (`HX-Push-Url: <url>`).
    pub def withPushUrl(url: String, res: Response): Response =
        Response.withHeader("HX-Push-Url", View.sanitizeUrl(url), res)

    /// Replaces the current URL in the browser location bar (`HX-Replace-Url: <url>`).
    pub def withReplaceUrl(url: String, res: Response): Response =
        Response.withHeader("HX-Replace-Url", View.sanitizeUrl(url), res)

    // =========================================================================
    // Out-of-Band (`hx-swap-oob`) & CSRF View Helpers
    // =========================================================================

    ///
    /// Wraps `inner` in `<tagName id="<domId>" hx-swap-oob="true">...</tagName>` so HTMX
    /// updates an out-of-band DOM element (such as a navbar cart badge or toast area) alongside
    /// the primary target swap.
    ///
    pub def oob(tagName: String, domId: String, inner: View): View =
        View.el(tagName, Vector#{
            View.id(domId),
            View.hxSwapOobTrue(),
            inner
        })

    ///
    /// Like `oob`, using an explicit swap strategy (e.g. `"beforeend"`, `"innerHTML"`).
    ///
    pub def oobWith(swapMode: String, tagName: String, domId: String, inner: View): View =
        View.el(tagName, Vector#{
            View.id(domId),
            View.hxSwapOob(swapMode),
            inner
        })

    ///
    /// Returns `hx-headers='{"X-CSRF-Token":"..."}'` for placement on `<body>` so every
    /// `hx-post` / `hx-put` / `hx-patch` / `hx-delete` on the page automatically satisfies
    /// `Middleware.csrf` without repeating hidden inputs.
    ///
    pub def csrfHeadersAttr(tok: String): View = {
        let headerName = Csrf.headerName(Csrf.defaultConfig());
        let payload = JObject(Map#{headerName => JString(tok)});
        View.hxHeaders(Json.toCompactString(payload))
    }

    ///
    /// Effectful convenience wrapper around `csrfHeadersAttr` reading (or generating)
    /// the active session's CSRF token via `Csrf.token()`.
    ///
    pub def sessionCsrfHeadersAttr(): View \ {Session, Random} =
        csrfHeadersAttr(Csrf.token())

    // --- Internal ---

    def headerIsTrue(name: String, req: Request): Bool =
        match Request.header(name, req) {
            case Some(v) => String.toLowerCase(String.trim(v)) == "true"
            case None    => false
        }

}
