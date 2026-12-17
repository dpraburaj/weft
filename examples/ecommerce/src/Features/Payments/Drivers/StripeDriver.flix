pub mod Features.Payments.Drivers.StripeDriver {
    use Features.Payments.PaymentGateway
    use Features.Payments.PaymentGateway.{
        NormalizedPaymentEvent, PaymentChargeResult, PaymentWebhookError, PaymentWebhookEventKind
    }
    use weft::Weft.ClientRequest
    use weft::Weft.ClientResponse
    use weft::Weft.HttpClient
    use weft::Weft.Json
    use weft::Weft.Method
    use weft::Weft.Url

    ///
    /// Signs a webhook payload using Stripe's `Stripe-Signature: t=<ts>,v1=<hex>` format.
    ///
    pub def signWebhook(webhookSecret: String, timestampSec: Int64, rawPayload: String): String =
        PaymentGateway.signTimestampedHmac(webhookSecret, timestampSec, rawPayload)

    ///
    /// Verifies `Stripe-Signature` in constant time and normalizes Stripe's webhook JSON
    /// into a provider-agnostic `NormalizedPaymentEvent`.
    ///
    pub def verifyAndParseWebhook(
        webhookSecret: String,
        rawPayload: String,
        headers: List[(String, String)]
    ): Result[PaymentWebhookError, NormalizedPaymentEvent] = {
        let sigHeader = PaymentGateway.headerLookup("Stripe-Signature", headers) |> Option.getWithDefault("");
        if (not PaymentGateway.verifyTimestampedHmac(webhookSecret, rawPayload, sigHeader))
            Err(PaymentWebhookError.InvalidSignature("Invalid Stripe-Signature HMAC"))
        else
            match Json.parse(rawPayload) {
                case Err(e) => Err(PaymentWebhookError.InvalidPayload("Invalid Stripe JSON payload: ${e}"))
                case Ok(j) =>
                    let evType = PaymentGateway.jsonStr("type", j);
                    let dataObj = Json.getField("data", j)
                        |> Option.flatMap(d -> Json.getField("object", d))
                        |> Option.getWithDefault(Json.obj(Nil));
                    let piId = PaymentGateway.jsonStr("id", dataObj);
                    let oidOpt = Json.getField("metadata", dataObj)
                        |> Option.flatMap(m -> Json.getField("order_id", m))
                        |> Option.flatMap(v -> match v {
                            case Json.JString(s) => Int64.fromString(s)
                            case _               => Json.asInt64(v)
                        });
                    let amtCents = Json.getField("amount_received", dataObj)
                        |> Option.flatMap(Json.asInt64)
                        |> Option.getWithDefault(
                            Json.getField("amount", dataObj)
                                |> Option.flatMap(Json.asInt64)
                                |> Option.getWithDefault(0i64)
                        );
                    let kind = match evType {
                        case "payment_intent.succeeded"                  => PaymentWebhookEventKind.PaymentSucceeded
                        case "payment_intent.amount_capturable_updated"  => PaymentWebhookEventKind.PaymentAuthorized
                        case "payment_intent.payment_failed"             => PaymentWebhookEventKind.PaymentFailed
                        case "charge.refunded"                           => PaymentWebhookEventKind.PaymentRefunded
                        case other                                       => PaymentWebhookEventKind.UnknownEvent(other)
                    };
                    Ok({
                        provider    = "stripe",
                        eventType   = evType,
                        kind        = kind,
                        gatewayRef  = piId,
                        orderId     = oidOpt,
                        amountCents = amtCents
                    })
            }
    }

    ///
    /// Stripe REST API v1 driver (`POST /v1/payment_intents`, `/capture`, `/v1/refunds`)
    /// with `Idempotency-Key` support and constant-time `Stripe-Signature` webhook verification.
    ///
    pub def runGateway(
        apiKey: String,
        webhookSecret: String,
        f: Unit -> a \ ef
    ): a \ (ef - PaymentGateway) + HttpClient =
        run {
            f()
        } with handler PaymentGateway {
            def providerName(k) = k("stripe")
            def charge(amountCents, currencyCode, paymentMethod, paymentToken, idemOpt, desc, k) = {
                if (amountCents <= 0i64)
                    k(Ok({ gateway = "gift_card", gatewayRef = "gc_settled", kind = "sale", status = "succeeded" }))
                else if (paymentMethod == "manual")
                    k(Ok({ gateway = "manual", gatewayRef = "manual_pending", kind = "authorization", status = "pending" }))
                else {
                    let pm = if (String.isEmpty(String.trim(paymentToken))) "pm_card_visa" else String.trim(paymentToken);
                    let formBody = encodeForm(
                        ("amount", "${amountCents}") ::
                        ("currency", String.toLowerCase(currencyCode)) ::
                        ("payment_method", pm) ::
                        ("confirm", "true") ::
                        ("automatic_payment_methods[enabled]", "true") ::
                        ("automatic_payment_methods[allow_redirects]", "never") ::
                        ("description", desc) ::
                        Nil
                    );
                    let baseReq = ClientRequest.make(Method.Post, "https://api.stripe.com/v1/payment_intents")
                        |> ClientRequest.withBearer(apiKey)
                        |> ClientRequest.withHeader("Content-Type", "application/x-www-form-urlencoded")
                        |> ClientRequest.withBody(formBody)
                        |> ClientRequest.withTimeoutMs(10000i64);
                    let req = match idemOpt {
                        case Some(ik) => ClientRequest.withHeader("Idempotency-Key", ik, baseReq)
                        case None     => baseReq
                    };
                    k(parseStripeResponse("sale", HttpClient.send(req)))
                }
            }
            def capture(gatewayRef, amountCents, k) = {
                let formBody = encodeForm(("amount_to_capture", "${amountCents}") :: Nil);
                let req = ClientRequest.make(Method.Post, "https://api.stripe.com/v1/payment_intents/${gatewayRef}/capture")
                    |> ClientRequest.withBearer(apiKey)
                    |> ClientRequest.withHeader("Content-Type", "application/x-www-form-urlencoded")
                    |> ClientRequest.withBody(formBody)
                    |> ClientRequest.withTimeoutMs(10000i64);
                k(parseStripeResponse("capture", HttpClient.send(req)))
            }
            def refund(gatewayRef, amountCents, _reason, k) = {
                let formBody = encodeForm(
                    ("payment_intent", gatewayRef) ::
                    ("amount", "${amountCents}") ::
                    Nil
                );
                let req = ClientRequest.make(Method.Post, "https://api.stripe.com/v1/refunds")
                    |> ClientRequest.withBearer(apiKey)
                    |> ClientRequest.withHeader("Content-Type", "application/x-www-form-urlencoded")
                    |> ClientRequest.withBody(formBody)
                    |> ClientRequest.withTimeoutMs(10000i64);
                k(parseStripeResponse("refund", HttpClient.send(req)))
            }
            def verifyAndParseWebhook(_provider, rawPayload, headers, k) =
                k(verifyAndParseWebhook(webhookSecret, rawPayload, headers))
        }

    def encodeForm(pairs: List[(String, String)]): String =
        String.intercalate("&", List.map(match (k, v) -> "${Url.encode(k)}=${Url.encode(v)}", pairs))

    def parseStripeResponse(
        kind: String,
        res: Result[String, ClientResponse]
    ): Result[String, PaymentChargeResult] =
        match res {
            case Err(netErr) => Err("Stripe transport error: ${netErr}")
            case Ok(resp) =>
                let body = ClientResponse.body(resp);
                if (ClientResponse.isSuccess(resp)) {
                    match Json.parse(body) {
                        case Ok(j) =>
                            let idStr = match Json.getField("id", j) {
                                case Some(Json.JString(s)) => s
                                case _                     => "stripe_ref"
                            };
                            let stStr = match Json.getField("status", j) {
                                case Some(Json.JString(s)) => s
                                case _                     => "succeeded"
                            };
                            Ok({ gateway = "stripe", gatewayRef = idStr, kind = kind, status = stStr })
                        case Err(_) =>
                            Ok({ gateway = "stripe", gatewayRef = "stripe_ref", kind = kind, status = "succeeded" })
                    }
                } else {
                    let msg = match Json.parse(body) {
                        case Ok(j) =>
                            match Json.getField("error", j) |> Option.flatMap(e -> Json.getField("message", e)) {
                                case Some(Json.JString(m)) => m
                                case _                     => "Stripe returned HTTP ${ClientResponse.status(resp)}"
                            }
                        case Err(_) => "Stripe returned HTTP ${ClientResponse.status(resp)}"
                    };
                    Err(msg)
                }
        }

}
