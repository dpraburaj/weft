pub mod Features.Checkout.CheckoutJobs {
    use Features.Checkout.WebhookStore
    use Time.Clock
    use weft::Weft.ClientRequest
    use weft::Weft.ClientResponse
    use weft::Weft.Crypto
    use weft::Weft.HttpClient
    use weft::Weft.Job
    use weft::Weft.JobError
    use weft::Weft.JobRegistry
    use weft::Weft.Json
    use weft::Weft.Mailer
    use weft::Weft.MailError

    ///
    /// Registers all transactional outbox background job handlers:
    /// - `order.confirmation_email`
    /// - `order.fulfillment_email`
    /// - `order.refund_email`
    /// - `draft.invoice_email`
    /// - `giftcard.issued_email`
    /// - `auth.password_reset_email`
    /// - `return.status_email`
    /// - `webhook.deliver` (HMAC-SHA256 signed outbound HTTP webhook delivery via `Weft.HttpClient`)
    ///
    pub def register(baseUrl: String, reg: JobRegistry[ef]): JobRegistry[ef + {Mailer, HttpClient, WebhookStore, Clock, JobError}] =
        reg
            |> JobRegistry.register("order.confirmation_email", handleOrderConfirmation)
            |> JobRegistry.register("order.fulfillment_email", handleFulfillmentEmail)
            |> JobRegistry.register("order.refund_email", handleRefundEmail)
            |> JobRegistry.register("draft.invoice_email", handleDraftInvoiceEmail)
            |> JobRegistry.register("giftcard.issued_email", handleGiftCardEmail)
            |> JobRegistry.register("auth.password_reset_email", job -> handlePasswordResetEmail(baseUrl, job))
            |> JobRegistry.register("return.status_email", handleReturnStatusEmail)
            |> JobRegistry.register("webhook.deliver", handleWebhookDelivery)

    def handleOrderConfirmation(job: Job): Unit \ {Mailer, JobError} = {
        let p = Job.payload(job);
        let to = getStrField("email", p);
        let orderNum = getStrField("orderNumber", p);
        let name = getStrField("customerName", p);
        let total = getStrField("totalDisplay", p);
        if (String.isEmpty(to) or String.isEmpty(orderNum))
            JobError.fail("Invalid order.confirmation_email payload")
        else
            MailError.runToJobError(() -> {
                let email = Shared.Mailer.orderConfirmationEmail(to, name, orderNum, total);
                let _ = Mailer.send(email);
                ()
            })
    }

    def handleFulfillmentEmail(job: Job): Unit \ {Mailer, JobError} = {
        let p = Job.payload(job);
        let to = getStrField("email", p);
        let orderNum = getStrField("orderNumber", p);
        let name = getStrField("customerName", p);
        let carrier = getStrField("carrier", p);
        let tracking = getStrField("trackingNumber", p);
        if (String.isEmpty(to) or String.isEmpty(orderNum))
            JobError.fail("Invalid order.fulfillment_email payload")
        else
            MailError.runToJobError(() -> {
                let email = Shared.Mailer.fulfillmentTrackingEmail(to, name, orderNum, carrier, tracking);
                let _ = Mailer.send(email);
                ()
            })
    }

    def handleRefundEmail(job: Job): Unit \ {Mailer, JobError} = {
        let p = Job.payload(job);
        let to = getStrField("email", p);
        let orderNum = getStrField("orderNumber", p);
        let name = getStrField("customerName", p);
        let amt = getStrField("amountDisplay", p);
        let reason = getStrField("reason", p);
        if (String.isEmpty(to) or String.isEmpty(orderNum))
            JobError.fail("Invalid order.refund_email payload")
        else
            MailError.runToJobError(() -> {
                let email = Shared.Mailer.refundConfirmationEmail(to, name, orderNum, amt, reason);
                let _ = Mailer.send(email);
                ()
            })
    }

    def handleDraftInvoiceEmail(job: Job): Unit \ {Mailer, JobError} = {
        let p = Job.payload(job);
        let to = getStrField("email", p);
        let draftNum = getStrField("draftNumber", p);
        let name = getStrField("customerName", p);
        let total = getStrField("totalDisplay", p);
        if (String.isEmpty(to) or String.isEmpty(draftNum))
            JobError.fail("Invalid draft.invoice_email payload")
        else
            MailError.runToJobError(() -> {
                let email = Shared.Mailer.draftInvoiceEmail(to, name, draftNum, total);
                let _ = Mailer.send(email);
                ()
            })
    }

    def handleGiftCardEmail(job: Job): Unit \ {Mailer, JobError} = {
        let p = Job.payload(job);
        let to = getStrField("email", p);
        let code = getStrField("code", p);
        let amt = getStrField("amountDisplay", p);
        let note = getStrField("note", p);
        if (String.isEmpty(to) or String.isEmpty(code))
            JobError.fail("Invalid giftcard.issued_email payload")
        else
            MailError.runToJobError(() -> {
                let email = Shared.Mailer.giftCardIssuedEmail(to, code, amt, note);
                let _ = Mailer.send(email);
                ()
            })
    }

    def handlePasswordResetEmail(baseUrl: String, job: Job): Unit \ {Mailer, JobError} = {
        let p = Job.payload(job);
        let to = getStrField("email", p);
        let name = getStrField("name", p);
        let tok = getStrField("token", p);
        if (String.isEmpty(to) or String.isEmpty(tok))
            JobError.fail("Invalid auth.password_reset_email payload")
        else
            MailError.runToJobError(() -> {
                let cleanBase = match String.stripSuffix({substr = "/"}, String.trim(baseUrl)) {
                    case Some(b) => b
                    case None    => String.trim(baseUrl)
                };
                let email = Shared.Mailer.passwordResetEmail(to, name, "${cleanBase}/reset-password/${tok}");
                let _ = Mailer.send(email);
                ()
            })
    }

    def handleReturnStatusEmail(job: Job): Unit \ {Mailer, JobError} = {
        let p = Job.payload(job);
        let to = getStrField("email", p);
        let orderNum = getStrField("orderNumber", p);
        let status = getStrField("status", p);
        let note = getStrField("note", p);
        if (String.isEmpty(to) or String.isEmpty(orderNum))
            JobError.fail("Invalid return.status_email payload")
        else
            MailError.runToJobError(() -> {
                let email = Shared.Mailer.returnStatusEmail(to, orderNum, status, note);
                let _ = Mailer.send(email);
                ()
            })
    }

    def handleWebhookDelivery(job: Job): Unit \ {HttpClient, WebhookStore, Clock, JobError} = {
        let p = Job.payload(job);
        let subId = Json.getField("subscriptionId", p)
            |> Option.flatMap(Json.asInt64)
            |> Option.getWithDefault(0i64);
        let topic = getStrField("topic", p);
        let targetUrl = getStrField("targetUrl", p);
        let secret = getStrField("secret", p);
        let bodyJson = Option.getWithDefault(Json.obj(Nil), Json.getField("body", p));
        if (String.isEmpty(targetUrl) or String.isEmpty(topic))
            JobError.fail("Invalid webhook.deliver payload")
        else {
            let rawBody = Json.encode(bodyJson);
            let sig = Crypto.hmacSha256Base64Url(secret, rawBody);
            let deliveryId = "wh-${Job.id(job)}";
            let req = ClientRequest.postJson(targetUrl, bodyJson)
                |> ClientRequest.withHeader("X-Weft-Topic", topic)
                |> ClientRequest.withHeader("X-Weft-Delivery-Id", deliveryId)
                |> ClientRequest.withHeader("X-Weft-Hmac-Sha256", sig)
                |> ClientRequest.withTimeoutMs(5000i64);
            let startMs = Clock.now();
            let res = HttpClient.send(req);
            let durMs = Int64.max(0i64, Clock.now() - startMs);
            let preview = if (String.length(rawBody) > 160) String.sliceLeft({end = 160}, rawBody) + "…" else rawBody;
            match res {
                case Ok(resp) =>
                    let code = ClientResponse.status(resp);
                    let ok = code >= 200 and code < 300;
                    WebhookStore.recordWebhookDelivery(subId, topic, targetUrl, code, ok, durMs, preview);
                    if (ok) () else JobError.fail("Webhook returned HTTP ${code}")
                case Err(errMsg) =>
                    WebhookStore.recordWebhookDelivery(subId, topic, targetUrl, 0, false, durMs, errMsg);
                    JobError.fail("Webhook transport error: ${errMsg}")
            }
        }
    }

    def getStrField(k: String, j: Json): String =
        match Json.getField(k, j) {
            case Some(Json.JString(s)) => s
            case _                     => ""
        }

}
