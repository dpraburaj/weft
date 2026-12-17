pub mod Specs.CheckoutContracts {
    use weft::Weft.Endpoint
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.Status

    pub def endpoints(): List[EndpointMeta] = {
        let checkoutGetEp = Endpoint.get("/checkout")
            |> Endpoint.summary("Open Guest or Authenticated FormView checkout with dynamic shipping & tax")
            |> Endpoint.tag("Checkout")
            |> Endpoint.htmlResponse(Status.ok())
            |> Endpoint.errorResponse(Status.seeOther(), "Empty cart redirected to /cart (or /login when guest checkout disabled)");
        let checkoutPostEp = Endpoint.post("/checkout")
            |> Endpoint.summary("Place an order atomically with PaymentGateway, Idempotency Key, Gift Card & Outbox")
            |> Endpoint.tag("Checkout")
            |> Endpoint.seeOtherResponse
            |> Endpoint.errorResponse(Status.unprocessableEntity(), "Invalid shipping fields or declined payment")
            |> Endpoint.errorResponse(Status.conflict(), "Insufficient warehouse stock (atomic rollback)");
        let trackGetEp = Endpoint.get("/track")
            |> Endpoint.summary("Public guest order tracking lookup page")
            |> Endpoint.tag("Checkout")
            |> Endpoint.htmlResponse(Status.ok());
        let trackPostEp = Endpoint.post("/track")
            |> Endpoint.summary("Look up an order by order number and email")
            |> Endpoint.tag("Checkout")
            |> Endpoint.seeOtherResponse
            |> Endpoint.errorResponse(Status.notFound(), "No matching order found");
        let paymentWebhookEp = Endpoint.post("/webhooks/payments/:provider")
            |> Endpoint.summary("Receive HMAC-SHA256 signed payment lifecycle webhooks from any gateway driver")
            |> Endpoint.tag("Payments")
            |> Endpoint.textResponse(Status.ok())
            |> Endpoint.errorResponse(Status.unauthorized(), "Invalid gateway webhook HMAC signature")
            |> Endpoint.invariant("Delegates signature verification & payload normalization to the active PaymentGateway driver before mutating orders");

        Endpoint.meta(checkoutGetEp) ::
        Endpoint.meta(checkoutPostEp) ::
        Endpoint.meta(trackGetEp) ::
        Endpoint.meta(trackPostEp) ::
        Endpoint.meta(paymentWebhookEp) ::
        Nil
    }

}
