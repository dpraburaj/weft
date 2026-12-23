pub mod Features.Payments.PaymentWebhookFeature {
    use Features.Checkout.OrderStore
    use Features.Payments.PaymentGateway.PaymentWebhookError
    use weft::Weft.Headers
    use weft::Weft.HttpError
    use Util.Json.Json.{JBool, JObject, JString}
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
                Response.encodeJsonWithStatus(
                    Status.ok(),
                    JObject(Map#{
                        "received"  => JBool(true),
                        "provider"  => JString(receipt#provider),
                        "eventType" => JString(receipt#eventType),
                        "applied"   => JBool(receipt#applied)
                    })
                )
        }
    }

}
