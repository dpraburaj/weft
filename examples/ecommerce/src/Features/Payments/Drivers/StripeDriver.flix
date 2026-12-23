pub mod Features.Payments.Drivers.StripeDriver {
    use Features.Payments.PaymentGateway
    use Features.Payments.PaymentGateway.{
        NormalizedPaymentEvent, PaymentChargeResult, PaymentWebhookError, PaymentWebhookEventKind
    }
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JObject, JString}
    use weft::Weft.HttpClient
    use weft::Weft.HttpClient.ClientResponse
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
                    let dataObj = FromJson.getAtKey("data", j)
                        |> Result.flatMap(d -> FromJson.getAtKey("object", d))
                        |> Result.getWithDefault(JObject(Map.empty()));
                    let piId = PaymentGateway.jsonStr("id", dataObj);
                    let oidOpt = Result.toOption(FromJson.getAtKey("metadata", dataObj))
                        |> Option.flatMap(m -> Result.toOption(FromJson.getAtKey("order_id", m)))
                        |> Option.flatMap(v -> match v {
                            case JString(s) => Int64.fromString(s)
                            case _          => Result.toOption(FromJson.fromJson(v))
                        });
                    let amtCents = Result.toOption(FromJson.decodeAtKey("amount_received", dataObj))
                        |> Option.getWithDefault(
                            Result.getWithDefault(0i64, FromJson.decodeAtKey("amount", dataObj))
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
                    let baseReq = HttpClient.makeReq(Method.Post, "https://api.stripe.com/v1/payment_intents")
                        |> HttpClient.withBearer(apiKey)
                        |> HttpClient.withHeader("Content-Type", "application/x-www-form-urlencoded")
                        |> HttpClient.withBody(formBody)
                        |> HttpClient.withTimeoutMs(10000i64);
                    let req = match idemOpt {
                        case Some(ik) => HttpClient.withHeader("Idempotency-Key", ik, baseReq)
                        case None     => baseReq
                    };
                    k(parseStripeResponse("sale", HttpClient.send(req)))
                }
            }
            def capture(gatewayRef, amountCents, k) = {
                let formBody = encodeForm(("amount_to_capture", "${amountCents}") :: Nil);
                let req = HttpClient.makeReq(Method.Post, "https://api.stripe.com/v1/payment_intents/${gatewayRef}/capture")
                    |> HttpClient.withBearer(apiKey)
                    |> HttpClient.withHeader("Content-Type", "application/x-www-form-urlencoded")
                    |> HttpClient.withBody(formBody)
                    |> HttpClient.withTimeoutMs(10000i64);
                k(parseStripeResponse("capture", HttpClient.send(req)))
            }
            def refund(gatewayRef, amountCents, _reason, k) = {
                let formBody = encodeForm(
                    ("payment_intent", gatewayRef) ::
                    ("amount", "${amountCents}") ::
                    Nil
                );
                let req = HttpClient.makeReq(Method.Post, "https://api.stripe.com/v1/refunds")
                    |> HttpClient.withBearer(apiKey)
                    |> HttpClient.withHeader("Content-Type", "application/x-www-form-urlencoded")
                    |> HttpClient.withBody(formBody)
                    |> HttpClient.withTimeoutMs(10000i64);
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
                let body = HttpClient.resBody(resp);
                if (HttpClient.resIsSuccess(resp)) {
                    match Json.parse(body) {
                        case Ok(j) =>
                            let idStr = Result.getWithDefault("stripe_ref", FromJson.decodeAtKey("id", j));
                            let stStr = Result.getWithDefault("succeeded", FromJson.decodeAtKey("status", j));
                            Ok({ gateway = "stripe", gatewayRef = idStr, kind = kind, status = stStr })
                        case Err(_) =>
                            Ok({ gateway = "stripe", gatewayRef = "stripe_ref", kind = kind, status = "succeeded" })
                    }
                } else {
                    let msg = match Json.parse(body) {
                        case Ok(j) =>
                            match FromJson.getAtKey("error", j) |> Result.flatMap(e -> FromJson.decodeAtKey("message", e)) {
                                case Ok(m)  => m
                                case Err(_) => "Stripe returned HTTP ${HttpClient.resStatus(resp)}"
                            }
                        case Err(_) => "Stripe returned HTTP ${HttpClient.resStatus(resp)}"
                    };
                    Err(msg)
                }
        }

}
