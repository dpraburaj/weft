pub mod Weft.HttpError {
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use Weft.Accept
    use Weft.HttpError
    use Weft.Request
    use Weft.Response
    use Weft.Status
    use Weft.View

    ///
    /// Zero-shot algebraic effect for short-circuiting HTTP error responses.
    ///
    pub eff HttpError {
        def raise(status: Status, message: String): Void
    }

    // --- Short-Circuiting Raisers ---

    pub def badRequest(msg: String): a \ HttpError          = HttpError.raise(Status.badRequest(), msg)
    pub def unauthorized(msg: String): a \ HttpError        = HttpError.raise(Status.unauthorized(), msg)
    pub def forbidden(msg: String): a \ HttpError           = HttpError.raise(Status.forbidden(), msg)
    pub def notFound(msg: String): a \ HttpError            = HttpError.raise(Status.notFound(), msg)
    pub def methodNotAllowed(msg: String): a \ HttpError    = HttpError.raise(Status.methodNotAllowed(), msg)
    pub def conflict(msg: String): a \ HttpError             = HttpError.raise(Status.conflict(), msg)
    pub def payloadTooLarge(msg: String): a \ HttpError      = HttpError.raise(Status.payloadTooLarge(), msg)
    pub def unsupportedMediaType(msg: String): a \ HttpError = HttpError.raise(Status.unsupportedMediaType(), msg)
    pub def unprocessable(msg: String): a \ HttpError        = HttpError.raise(Status.unprocessableEntity(), msg)
    pub def tooManyRequests(msg: String): a \ HttpError     = HttpError.raise(Status.tooManyRequests(), msg)
    pub def internalError(msg: String): a \ HttpError       = HttpError.raise(Status.internalServerError(), msg)

    // --- Ergonomic Unwrappers ---

    pub def unwrapOr(status: Status, msg: String, opt: Option[a]): a \ HttpError =
        match opt {
            case Some(v) => v
            case None    => HttpError.raise(status, msg)
        }

    pub def orNotFound(msg: String, opt: Option[a]): a \ HttpError     = unwrapOr(Status.notFound(), msg, opt)
    pub def orBadRequest(msg: String, opt: Option[a]): a \ HttpError   = unwrapOr(Status.badRequest(), msg, opt)
    pub def orUnauthorized(msg: String, opt: Option[a]): a \ HttpError = unwrapOr(Status.unauthorized(), msg, opt)

    pub def fromResult(status: Status, res: Result[e, a]): a \ HttpError with ToString[e] =
        match res {
            case Ok(v)    => v
            case Err(err) => HttpError.raise(status, "${err}")
        }

    pub def ensure(cond: Bool, status: Status, msg: String): Unit \ HttpError =
        if (cond) () else HttpError.raise(status, msg)

    // --- Canonical Error Renderers (Single Source of Truth) ---

    pub def renderJson(st: Status, msg: String): Response = {
        let payload = JObject(Map#{
            "status" => ToJson.toJson(Status.code(st)),
            "reason" => JString(Status.reason(st)),
            "error"  => JString(msg)
        });
        Response.encodeJsonWithStatus(st, payload)
    }

    pub def renderText(st: Status, msg: String): Response =
        Response.text(msg) |> Response.withStatus(st)

    pub def renderHtml(st: Status, msg: String): Response = {
        let titleStr = "${Status.code(st)} ${Status.reason(st)}";
        let doc = View.page(
            titleStr,
            View.main_(Vector#{
                View.h1Text(titleStr),
                View.pText(msg)
            })
        );
        View.toResponseWithStatus(st, doc)
    }

    pub def renderNegotiated(req: Request, st: Status, msg: String): Response =
        match Accept.negotiate("application/json" :: "text/html" :: "text/plain" :: Nil, Request.header("Accept", req)) {
            case Some("text/html")  => renderHtml(st, msg)
            case Some("text/plain") => renderText(st, msg)
            case _                  => renderJson(st, msg)
        }

    // --- Handlers ---

    pub def runWith(render: (Status, String) -> Response \ ef2, f: Unit -> Response \ ef1): Response \ (ef1 - HttpError) + ef2 =
        run {
            f()
        } with handler HttpError {
            def raise(st, msg, _k) = render(st, msg)
        }

    pub def runAsJson(f: Unit -> Response \ ef): Response \ (ef - HttpError) =
        runWith(renderJson, f)

    pub def runAsText(f: Unit -> Response \ ef): Response \ (ef - HttpError) =
        runWith(renderText, f)

    pub def runAsHtml(f: Unit -> Response \ ef): Response \ (ef - HttpError) =
        runWith(renderHtml, f)

}
