pub mod Features.Payments.Drivers.RazorpayDriver {
    use Features.Payments.PaymentGateway
    use Features.Payments.PaymentGateway.{
        NormalizedPaymentEvent, PaymentChargeResult, PaymentWebhookError, PaymentWebhookEventKind
    }
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use weft::Weft.HttpClient
    use weft::Weft.HttpClient.ClientResponse
    use weft::Weft.Method

    ///
    /// Signs a webhook payload using Razorpay's raw hex HMAC-SHA256 `X-Razorpay-Signature` format.
    ///
    pub def signWebhook(webhookSecret: String, rawPayload: String): String =
        PaymentGateway.signRawHmac(webhookSecret, rawPayload)

    ///
    /// Verifies `X-Razorpay-Signature` in constant time and normalizes Razorpay's webhook JSON
    /// (`payload.payment.entity` / `payload.refund.entity`) into `NormalizedPaymentEvent`.
    ///
    pub def verifyAndParseWebhook(
        webhookSecret: String,
        rawPayload: String,
        headers: List[(String, String)]
    ): Result[PaymentWebhookError, NormalizedPaymentEvent] = {
        let sigHeader = PaymentGateway.headerLookup("X-Razorpay-Signature", headers) |> Option.getWithDefault("");
        if (not PaymentGateway.verifyRawHmac(webhookSecret, rawPayload, sigHeader))
            Err(PaymentWebhookError.InvalidSignature("Invalid X-Razorpay-Signature HMAC"))
        else
            match Json.parse(rawPayload) {
                case Err(e) => Err(PaymentWebhookError.InvalidPayload("Invalid Razorpay JSON payload: ${e}"))
                case Ok(j) =>
                    let evType = PaymentGateway.jsonStr("event", j);
                    let payloadObj = Result.getWithDefault(JObject(Map.empty()), FromJson.getAtKey("payload", j));
                    let payEnt = Result.toOption(FromJson.getAtKey("payment", payloadObj) |> Result.flatMap(p -> FromJson.getAtKey("entity", p)));
                    let entity = match payEnt {
                        case Some(e) => e
                        case None =>
                            FromJson.getAtKey("refund", payloadObj)
                                |> Result.flatMap(r -> FromJson.getAtKey("entity", r))
                                |> Result.getWithDefault(JObject(Map.empty()))
                    };
                    let payId =
                        match (FromJson.decodeAtKey("payment_id", entity): Result[_, String]) {
                            case Ok(pid) => pid
                            case Err(_)  => PaymentGateway.jsonStr("id", entity)
                        };
                    let oidOpt = Result.toOption(FromJson.getAtKey("notes", entity) |> Result.flatMap(n -> FromJson.getAtKey("order_id", n)))
                        |> Option.flatMap(v -> match v {
                            case JString(s) => Int64.fromString(s)
                            case _          => Result.toOption(FromJson.fromJson(v))
                        });
                    let amtCents = Result.getWithDefault(0i64, FromJson.decodeAtKey("amount", entity));
                    let kind = match evType {
                        case "payment.captured"   => PaymentWebhookEventKind.PaymentSucceeded
                        case "payment.authorized" => PaymentWebhookEventKind.PaymentAuthorized
                        case "payment.failed"     => PaymentWebhookEventKind.PaymentFailed
                        case "refund.processed"   => PaymentWebhookEventKind.PaymentRefunded
                        case "refund.created"     => PaymentWebhookEventKind.PaymentRefunded
                        case other                => PaymentWebhookEventKind.UnknownEvent(other)
                    };
                    Ok({
                        provider    = "razorpay",
                        eventType   = evType,
                        kind        = kind,
                        gatewayRef  = payId,
                        orderId     = oidOpt,
                        amountCents = amtCents
                    })
            }
    }

    ///
    /// Razorpay REST API v1 driver (HTTP Basic Auth `key_id:key_secret`, JSON endpoints:
    /// `POST /v1/payments/:id/capture`, `POST /v1/payments/:id/refund`).
    ///
    pub def runGateway(
        keyId: String,
        keySecret: String,
        webhookSecret: String,
        f: Unit -> a \ ef
    ): a \ (ef - PaymentGateway) + HttpClient =
        run {
            f()
        } with handler PaymentGateway {
            def providerName(k) = k("razorpay")
            def charge(amountCents, currencyCode, paymentMethod, paymentToken, _idemOpt, _desc, k) = {
                if (amountCents <= 0i64)
                    k(Ok({ gateway = "gift_card", gatewayRef = "gc_settled", kind = "sale", status = "succeeded" }))
                else if (paymentMethod == "manual")
                    k(Ok({ gateway = "manual", gatewayRef = "manual_pending", kind = "authorization", status = "pending" }))
                else {
                    // Razorpay checkout returns a client-authorized `pay_*` payment ID; server captures it atomically.
                    let payId = String.trim(paymentToken);
                    if (String.isEmpty(payId))
                        k(Err("Missing Razorpay payment ID token."))
                    else {
                        let req = HttpClient.makeReq(Method.Post, "https://api.razorpay.com/v1/payments/${payId}/capture")
                            |> HttpClient.withBasicAuth(keyId, keySecret)
                            |> HttpClient.withJson(JObject(Map#{
                                "amount"   => ToJson.toJson(amountCents),
                                "currency" => JString(String.toUpperCase(currencyCode))
                            }))
                            |> HttpClient.withTimeoutMs(10000i64);
                        k(parseRazorpayResponse("sale", HttpClient.send(req)))
                    }
                }
            }
            def capture(gatewayRef, amountCents, k) = {
                let req = HttpClient.makeReq(Method.Post, "https://api.razorpay.com/v1/payments/${gatewayRef}/capture")
                    |> HttpClient.withBasicAuth(keyId, keySecret)
                    |> HttpClient.withJson(JObject(Map#{"amount" => ToJson.toJson(amountCents)}))
                    |> HttpClient.withTimeoutMs(10000i64);
                k(parseRazorpayResponse("capture", HttpClient.send(req)))
            }
            def refund(gatewayRef, amountCents, reason, k) = {
                let req = HttpClient.makeReq(Method.Post, "https://api.razorpay.com/v1/payments/${gatewayRef}/refund")
                    |> HttpClient.withBasicAuth(keyId, keySecret)
                    |> HttpClient.withJson(JObject(Map#{
                        "amount" => ToJson.toJson(amountCents),
                        "notes"  => JObject(Map#{"reason" => JString(reason)})
                    }))
                    |> HttpClient.withTimeoutMs(10000i64);
                k(parseRazorpayResponse("refund", HttpClient.send(req)))
            }
            def verifyAndParseWebhook(_provider, rawPayload, headers, k) =
                k(verifyAndParseWebhook(webhookSecret, rawPayload, headers))
        }

    def parseRazorpayResponse(
        kind: String,
        res: Result[String, ClientResponse]
    ): Result[String, PaymentChargeResult] =
        match res {
            case Err(netErr) => Err("Razorpay transport error: ${netErr}")
            case Ok(resp) =>
                let body = HttpClient.resBody(resp);
                if (HttpClient.resIsSuccess(resp)) {
                    match Json.parse(body) {
                        case Ok(j) =>
                            let idStr = Result.getWithDefault("rzp_ref", FromJson.decodeAtKey("id", j));
                            let rawSt = Result.getWithDefault("captured", FromJson.decodeAtKey("status", j));
                            let normSt = if (rawSt == "captured" or rawSt == "processed") "succeeded" else rawSt;
                            Ok({ gateway = "razorpay", gatewayRef = idStr, kind = kind, status = normSt })
                        case Err(_) =>
                            Ok({ gateway = "razorpay", gatewayRef = "rzp_ref", kind = kind, status = "succeeded" })
                    }
                } else {
                    let msg = match Json.parse(body) {
                        case Ok(j) =>
                            match FromJson.getAtKey("error", j) |> Result.flatMap(e -> FromJson.decodeAtKey("description", e)) {
                                case Ok(m)  => m
                                case Err(_) => "Razorpay returned HTTP ${HttpClient.resStatus(resp)}"
                            }
                        case Err(_) => "Razorpay returned HTTP ${HttpClient.resStatus(resp)}"
                    };
                    Err(msg)
                }
        }

}
