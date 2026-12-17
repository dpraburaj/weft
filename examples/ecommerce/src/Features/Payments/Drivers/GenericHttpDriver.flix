pub mod Features.Payments.Drivers.GenericHttpDriver {
    use Features.Payments.PaymentGateway
    use Features.Payments.PaymentGateway.{
        NormalizedPaymentEvent, PaymentChargeResult, PaymentWebhookError
    }
    use weft::Weft.ClientRequest
    use weft::Weft.ClientResponse
    use weft::Weft.HttpClient
    use weft::Weft.Json
    use weft::Weft.Method

    ///
    /// Bring-Your-Own-Gateway (BYOG) HTTP adapter for any payment processor or custom payment service.
    ///
    /// Expects JSON endpoints under `baseUrl`:
    /// - `POST <baseUrl>/charge`  -> `{ amountCents, currencyCode, paymentMethod, paymentToken, description }`
    /// - `POST <baseUrl>/capture` -> `{ gatewayRef, amountCents }`
    /// - `POST <baseUrl>/refund`  -> `{ gatewayRef, amountCents, reason }`
    ///
    /// Inbound webhooks are verified via `X-Payment-Signature` (timestamped `t=...,v1=...` or raw hex HMAC-SHA256)
    /// and parsed via the canonical JSON schema `{ event, gatewayRef, orderId, amountCents }`.
    ///
    pub def runGateway(
        providerSlug: String,
        baseUrl: String,
        apiKey: String,
        webhookSecret: String,
        f: Unit -> a \ ef
    ): a \ (ef - PaymentGateway) + HttpClient = {
        let cleanBase = match String.stripSuffix({substr = "/"}, String.trim(baseUrl)) {
            case Some(s) => s
            case None    => String.trim(baseUrl)
        };
        let gwName = if (String.isEmpty(String.trim(providerSlug))) "custom" else String.trim(providerSlug);
        run {
            f()
        } with handler PaymentGateway {
            def providerName(k) = k(gwName)
            def charge(amountCents, currencyCode, paymentMethod, paymentToken, idemOpt, desc, k) = {
                if (amountCents <= 0i64)
                    k(Ok({ gateway = "gift_card", gatewayRef = "gc_settled", kind = "sale", status = "succeeded" }))
                else if (paymentMethod == "manual")
                    k(Ok({ gateway = "manual", gatewayRef = "manual_pending", kind = "authorization", status = "pending" }))
                else {
                    let baseReq = ClientRequest.make(Method.Post, "${cleanBase}/charge")
                        |> ClientRequest.withBearer(apiKey)
                        |> ClientRequest.withJson(Json.obj(
                            ("amountCents", Json.int64(amountCents)) ::
                            ("currencyCode", Json.str(currencyCode)) ::
                            ("paymentMethod", Json.str(paymentMethod)) ::
                            ("paymentToken", Json.str(paymentToken)) ::
                            ("description", Json.str(desc)) ::
                            Nil
                        ))
                        |> ClientRequest.withTimeoutMs(10000i64);
                    let req = match idemOpt {
                        case Some(ik) => ClientRequest.withHeader("Idempotency-Key", ik, baseReq)
                        case None     => baseReq
                    };
                    k(parseGenericResponse(gwName, "sale", HttpClient.send(req)))
                }
            }
            def capture(gatewayRef, amountCents, k) = {
                let req = ClientRequest.make(Method.Post, "${cleanBase}/capture")
                    |> ClientRequest.withBearer(apiKey)
                    |> ClientRequest.withJson(Json.obj(
                        ("gatewayRef", Json.str(gatewayRef)) ::
                        ("amountCents", Json.int64(amountCents)) ::
                        Nil
                    ))
                    |> ClientRequest.withTimeoutMs(10000i64);
                k(parseGenericResponse(gwName, "capture", HttpClient.send(req)))
            }
            def refund(gatewayRef, amountCents, reason, k) = {
                let req = ClientRequest.make(Method.Post, "${cleanBase}/refund")
                    |> ClientRequest.withBearer(apiKey)
                    |> ClientRequest.withJson(Json.obj(
                        ("gatewayRef", Json.str(gatewayRef)) ::
                        ("amountCents", Json.int64(amountCents)) ::
                        ("reason", Json.str(reason)) ::
                        Nil
                    ))
                    |> ClientRequest.withTimeoutMs(10000i64);
                k(parseGenericResponse(gwName, "refund", HttpClient.send(req)))
            }
            def verifyAndParseWebhook(provider, rawPayload, headers, k) =
                k(PaymentGateway.verifyAndParseGenericWebhook(webhookSecret, provider, rawPayload, headers))
        }
    }

    def parseGenericResponse(
        gateway: String,
        kind: String,
        res: Result[String, ClientResponse]
    ): Result[String, PaymentChargeResult] =
        match res {
            case Err(netErr) => Err("Payment gateway transport error: ${netErr}")
            case Ok(resp) =>
                let body = ClientResponse.body(resp);
                if (ClientResponse.isSuccess(resp)) {
                    match Json.parse(body) {
                        case Ok(j) =>
                            let idField = match Json.getField("gatewayRef", j) {
                                case Some(v) => Some(v)
                                case None    => Json.getField("id", j)
                            };
                            let idStr = match idField {
                                case Some(Json.JString(s)) => s
                                case _                     => "${gateway}_ref"
                            };
                            let stStr = match Json.getField("status", j) {
                                case Some(Json.JString(s)) => s
                                case _                     => "succeeded"
                            };
                            Ok({ gateway = gateway, gatewayRef = idStr, kind = kind, status = stStr })
                        case Err(_) =>
                            Ok({ gateway = gateway, gatewayRef = "${gateway}_ref", kind = kind, status = "succeeded" })
                    }
                } else {
                    let msg = match Json.parse(body) {
                        case Ok(j) =>
                            match Json.getField("error", j) {
                                case Some(Json.JString(m)) => m
                                case _                     => "Gateway '${gateway}' returned HTTP ${ClientResponse.status(resp)}"
                            }
                        case Err(_) => "Gateway '${gateway}' returned HTTP ${ClientResponse.status(resp)}"
                    };
                    Err(msg)
                }
        }

}
