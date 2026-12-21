pub mod Weft.Mailer {
    use Weft.Email
    use Weft.HttpClient
    use Weft.Job
    use Weft.JobError
    use Weft.JobQueue
    use Weft.JobWorker
    use Weft.JobWorker.Registry
    use Weft.Json
    use Weft.Mailer
    use Weft.MailError

    ///
    /// Algebraic effect for sending transactional emails and notifications
    /// (inspired by Laravel's `Mail`).
    ///
    /// Drivers / Handlers:
    /// - `Mailer.runPure` (100% pure deterministic sink for tests)
    /// - `Mailer.runRecording` (Laravel's `Mail::fake()` — captures every sent `Email`)
    /// - `Mailer.runFailing` (simulates delivery failures in tests)
    /// - `Mailer.runLogging` (dev driver logging emails via `Logger`)
    /// - `Mailer.runWithHttpApi` / `Mailer.runWithResend` (HTTP API providers via `HttpClient`)
    ///
    pub eff Mailer {
        def rawSend(email: Email): Result[String, String]
    }

    // --- Ergonomic Helpers ---

    ///
    /// Sends `email`, returning the provider message ID or raising `MailError`.
    ///
    pub def send(email: Email): String \ {Mailer, MailError} =
        match Mailer.rawSend(email) {
            case Ok(msgId) => msgId
            case Err(msg)  => MailError.fail(msg)
        }

    ///
    /// Sends `email` and returns `Result[String, String]` directly without raising `MailError`.
    ///
    pub def sendResult(email: Email): Result[String, String] \ Mailer =
        Mailer.rawSend(email)

    ///
    /// Built-in background job kind used by `Mailer.queue` and `Mailer.registerJobHandler`.
    ///
    pub def jobKind(): String = "weft.mail.send"

    ///
    /// Enqueues `email` for asynchronous background delivery on the `"default"` queue
    /// (like Laravel's `Mail::queue(...)`).
    ///
    pub def queue(email: Email): Job \ JobQueue =
        JobQueue.dispatch(jobKind(), Email.toJson(email))

    ///
    /// Enqueues `email` for asynchronous background delivery on a named `queueName`.
    ///
    pub def queueOn(queueName: String, email: Email): Job \ JobQueue =
        JobQueue.dispatchOn(queueName, jobKind(), Email.toJson(email))

    ///
    /// Registers the built-in `"weft.mail.send"` job handler on `reg`, decoding the
    /// queued `Email` payload and delivering it via `Mailer` (retrying via `JobError` on failure).
    ///
    pub def registerJobHandler(reg: Registry[ef]): Registry[ef + {Mailer, JobError}] =
        JobWorker.register(jobKind(), job -> {
            match Email.fromJson(Job.payload(job)) {
                case Err(errMsg) =>
                    JobError.fail("Invalid queued email payload: ${errMsg}")
                case Ok(email) =>
                    MailError.runToJobError(() -> {
                        let _ = send(email);
                        ()
                    })
            }
        }, reg)

    // --- Pure & Test Drivers ---

    ///
    /// 100% pure no-op `Mailer` handler returning deterministic message IDs (`"msg-1"`, `"msg-2"`, ...).
    ///
    pub def runPure(f: Unit -> a \ ef): a \ (ef - Mailer) =
        let (res, _) = runRecording(f);
        res

    ///
    /// 100% pure recording `Mailer` handler (Laravel's `Mail::fake()`), returning
    /// `(result, sentEmailsInOrder)`.
    ///
    pub def runRecording(f: Unit -> a \ ef): (a, List[Email]) \ (ef - Mailer) =
        region rc {
            let nextId = Ref.fresh(rc, 1);
            let sentRef = Ref.fresh(rc, Nil);
            let res = run {
                f()
            } with handler Mailer {
                def rawSend(email, k) = {
                    let id = Ref.get(nextId);
                    Ref.put(id + 1, nextId);
                    Ref.transform(xs -> email :: xs, sentRef);
                    k(Ok("msg-${id}"))
                }
            };
            (res, List.reverse(Ref.get(sentRef)))
        }

    ///
    /// 100% pure failing `Mailer` handler for testing delivery errors and retries.
    ///
    pub def runFailing(reason: String, f: Unit -> a \ ef): a \ (ef - Mailer) =
        run {
            f()
        } with handler Mailer {
            def rawSend(_email, k) = k(Err(reason))
        }

    // --- Development Log Driver ---

    ///
    /// Development `Mailer` handler (like Laravel's `log` mail driver) that logs email
    /// metadata via `Logger.info` without sending real network requests.
    /// Redacts message body contents (logging byte counts instead) so OTPs, magic links,
    /// and password reset tokens are never leaked into logs.
    ///
    pub def runLogging(f: Unit -> a \ ef): a \ (ef - Mailer) + Logger =
        region rc {
            let nextId = Ref.fresh(rc, 1);
            run {
                f()
            } with handler Mailer {
                def rawSend(email, k) = {
                    match Email.validate(email) {
                        case Err(errMsg) => k(Err(errMsg))
                        case Ok(_) =>
                            let id = Ref.get(nextId);
                            Ref.put(id + 1, nextId);
                            let toStr = String.intercalate(", ", Email.to(email));
                            let textLen = Option.map(String.length, Email.textBody(email)) |> Option.getWithDefault(0);
                            let htmlLen = Option.map(String.length, Email.htmlBody(email)) |> Option.getWithDefault(0);
                            Logger.info("[Mail #log-${id}] From: ${Email.sender(email)} | To: ${toStr} | Subject: ${Email.subject(email)} | Body: [redacted: text=${textLen} chars, html=${htmlLen} chars]");
                            k(Ok("log-${id}"))
                    }
                }
            }
        }

    // --- HTTP API Providers (built on `Weft.HttpClient`) ---

    def sanitizeUpstreamErrorBody(raw: String): String = {
        let singleLine = raw
            |> String.replace({src = "\r"}, {dst = " "})
            |> String.replace({src = "\n"}, {dst = " "})
            |> String.trim;
        if (String.length(singleLine) <= 160) singleLine
        else String.sliceLeft({end = 160}, singleLine) + "..."
    }

    ///
    /// Generic HTTP API `Mailer` driver built on `Weft.HttpClient`.
    /// Validates `endpoint` (`http://`/`https://`) and `email` headers before sending,
    /// and truncates/sanitizes upstream error bodies so raw provider responses never leak unboundedly.
    ///
    pub def runWithHttpApi(
        endpoint: String,
        apiKey: String,
        encode: Email -> Json \ ef2,
        f: Unit -> a \ ef1
    ): a \ (ef1 - Mailer) + ef2 + HttpClient = {
        let cleanEndpoint = String.trim(endpoint);
        let lowerEp = String.toLowerCase(cleanEndpoint);
        let validEndpoint =
            (String.startsWith({prefix = "https://"}, lowerEp) or String.startsWith({prefix = "http://"}, lowerEp)) and
            not String.exists(c -> c == '\r' or c == '\n' or c == ' ' or c == '\u0000', cleanEndpoint);
        run {
            f()
        } with handler Mailer {
            def rawSend(email, k) = {
                if (not validEndpoint) {
                    k(Err("Invalid mail API endpoint URL"))
                } else match Email.validate(email) {
                    case Err(errMsg) => k(Err(errMsg))
                    case Ok(_) =>
                        let payload = encode(email);
                        let req = HttpClient.postJsonReq(cleanEndpoint, payload)
                            |> HttpClient.withBearer(apiKey);
                        let res = match HttpClient.send(req) {
                            case Err(errMsg) =>
                                Err("Mail HTTP transport error: ${errMsg}")
                            case Ok(resp) =>
                                if (HttpClient.resIsSuccess(resp)) {
                                    let msgId = match HttpClient.resParseJson(resp) {
                                        case Ok(j) =>
                                            Option.flatMap(Json.asString, Json.getField("id", j))
                                                |> Option.getWithDefault("http-ok")
                                        case Err(_) =>
                                            "http-ok"
                                    };
                                    Ok(msgId)
                                } else {
                                    let safeDetail = sanitizeUpstreamErrorBody(HttpClient.resBody(resp));
                                    Err("Mail API returned HTTP ${HttpClient.resStatus(resp)}: ${safeDetail}")
                                }
                        };
                        k(res)
                }
            }
        }
    }

    ///
    /// Ready-to-use Resend (`https://api.resend.com/emails`) `Mailer` driver built on `HttpClient`.
    /// Testable 100% purely by pairing with `HttpClient.runRecording`!
    ///
    pub def runWithResend(apiKey: String, f: Unit -> a \ ef): a \ (ef - Mailer) + HttpClient =
        runWithHttpApi("https://api.resend.com/emails", apiKey, Email.toJson, f)

}
