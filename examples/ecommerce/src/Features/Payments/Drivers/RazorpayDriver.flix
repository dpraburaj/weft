pub mod Features.Payments.Drivers.RazorpayDriver {
    use Features.Payments.PaymentGateway
    use Features.Payments.PaymentGateway.{
        NormalizedPaymentEvent, PaymentChargeResult, PaymentWebhookError, PaymentWebhookEventKind
    }
    use weft::Weft.ClientRequest
    use weft::Weft.ClientResponse
    use weft::Weft.HttpClient
    use weft::Weft.Json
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
                    let payloadObj = Json.getField("payload", j) |> Option.getWithDefault(Json.obj(Nil));
                    let payEnt = Json.getField("payment", payloadObj) |> Option.flatMap(p -> Json.getField("entity", p));
                    let entity = match payEnt {
                        case Some(e) => e
                        case None =>
                            Json.getField("refund", payloadObj)
                                |> Option.flatMap(r -> Json.getField("entity", r))
                                |> Option.getWithDefault(Json.obj(Nil))
                    };
                    let payId =
                        match Json.getField("payment_id", entity) {
                            case Some(Json.JString(pid)) => pid
                            case _                       => PaymentGateway.jsonStr("id", entity)
                        };
                    let oidOpt = Json.getField("notes", entity)
                        |> Option.flatMap(n -> Json.getField("order_id", n))
                        |> Option.flatMap(v -> match v {
                            case Json.JString(s) => Int64.fromString(s)
                            case _               => Json.asInt64(v)
                        });
                    let amtCents = Json.getField("amount", entity)
                        |> Option.flatMap(Json.asInt64)
                        |> Option.getWithDefault(0i64);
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
                        let req = ClientRequest.make(Method.Post, "https://api.razorpay.com/v1/payments/${payId}/capture")
                            |> ClientRequest.withBasicAuth(keyId, keySecret)
                            |> ClientRequest.withJson(Json.obj(
                                ("amount", Json.int64(amountCents)) ::
                                ("currency", Json.str(String.toUpperCase(currencyCode))) ::
                                Nil
                            ))
                            |> ClientRequest.withTimeoutMs(10000i64);
                        k(parseRazorpayResponse("sale", HttpClient.send(req)))
                    }
                }
            }
            def capture(gatewayRef, amountCents, k) = {
                let req = ClientRequest.make(Method.Post, "https://api.razorpay.com/v1/payments/${gatewayRef}/capture")
                    |> ClientRequest.withBasicAuth(keyId, keySecret)
                    |> ClientRequest.withJson(Json.obj(("amount", Json.int64(amountCents)) :: Nil))
                    |> ClientRequest.withTimeoutMs(10000i64);
                k(parseRazorpayResponse("capture", HttpClient.send(req)))
            }
            def refund(gatewayRef, amountCents, reason, k) = {
                let req = ClientRequest.make(Method.Post, "https://api.razorpay.com/v1/payments/${gatewayRef}/refund")
                    |> ClientRequest.withBasicAuth(keyId, keySecret)
                    |> ClientRequest.withJson(Json.obj(
                        ("amount", Json.int64(amountCents)) ::
                        ("notes", Json.obj(("reason", Json.str(reason)) :: Nil)) ::
                        Nil
                    ))
                    |> ClientRequest.withTimeoutMs(10000i64);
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
                let body = ClientResponse.body(resp);
                if (ClientResponse.isSuccess(resp)) {
                    match Json.parse(body) {
                        case Ok(j) =>
                            let idStr = match Json.getField("id", j) {
                                case Some(Json.JString(s)) => s
                                case _                     => "rzp_ref"
                            };
                            let rawSt = match Json.getField("status", j) {
                                case Some(Json.JString(s)) => s
                                case _                     => "captured"
                            };
                            let normSt = if (rawSt == "captured" or rawSt == "processed") "succeeded" else rawSt;
                            Ok({ gateway = "razorpay", gatewayRef = idStr, kind = kind, status = normSt })
                        case Err(_) =>
                            Ok({ gateway = "razorpay", gatewayRef = "rzp_ref", kind = kind, status = "succeeded" })
                    }
                } else {
                    let msg = match Json.parse(body) {
                        case Ok(j) =>
                            match Json.getField("error", j) |> Option.flatMap(e -> Json.getField("description", e)) {
                                case Some(Json.JString(m)) => m
                                case _                     => "Razorpay returned HTTP ${ClientResponse.status(resp)}"
                            }
                        case Err(_) => "Razorpay returned HTTP ${ClientResponse.status(resp)}"
                    };
                    Err(msg)
                }
        }

}
