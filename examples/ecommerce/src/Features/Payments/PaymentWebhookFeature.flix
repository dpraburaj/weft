pub mod Features.Payments.PaymentWebhookFeature {
    use Features.Checkout.OrderStore
    use Features.Payments.PaymentGateway.PaymentWebhookError
    use weft::Weft.Headers
    use weft::Weft.HttpError
    use weft::Weft.Json
    use weft::Weft.Middleware
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Status

    ///
    /// Gateway-agnostic inbound payment webhook receiver (`POST /webhooks/payments/:provider`).
    ///
    /// Passes the raw request body and full HTTP headers directly to the active `PaymentGateway`
    /// driver (via `OrderStore.processPaymentWebhook`) for constant-time signature verification
    /// and provider-specific payload normalization into canonical domain events.
    ///
    pub def routes(): Router[{Req, OrderStore}] =
        Router.empty()
            |> Router.post("/webhooks/payments/:provider", handlePaymentWebhook)
            |> Router.withMiddleware(Middleware.routeErrorJson)

    def handlePaymentWebhook(): Response \ {Req, HttpError, OrderStore} = {
        let provider = Req.param("provider") |> Option.getWithDefault("generic");
        let rawBody = Req.body();
        let headers = Headers.toList(Req.headers());
        match OrderStore.processPaymentWebhook(provider, rawBody, headers) {
            case Err(PaymentWebhookError.InvalidSignature(msg)) =>
                HttpError.unauthorized(msg)
            case Err(PaymentWebhookError.InvalidPayload(msg)) =>
                HttpError.badRequest(msg)
            case Ok(receipt) =>
                Json.toResponseWithStatus(
                    Status.ok(),
                    Json.obj(
                        ("received", Json.bool(true)) ::
                        ("provider", Json.str(receipt#provider)) ::
                        ("eventType", Json.str(receipt#eventType)) ::
                        ("applied", Json.bool(receipt#applied)) ::
                        Nil
                    )
                )
        }
    }

}
