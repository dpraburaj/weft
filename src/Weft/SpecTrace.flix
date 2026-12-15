pub mod Weft.SpecTrace {
    use Weft.Email
    use Weft.JobQueue
    use Weft.JobSpec
    use Weft.Json
    use Weft.Mailer
    use Weft.Method
    use Weft.SpecTrace
    use Weft.SpecTrace.TraceEvent

    ///
    /// Algebraic effect for non-invasive recording of HTTP exchanges and domain side effects
    /// during executable behavioral specifications (`Weft.Spec`).
    ///
    pub eff SpecTrace {
        def emit(ev: TraceEvent): Unit
    }

    ///
    /// A single recorded event in a scenario's execution timeline.
    /// `HttpExchange` nests the algebraic `effects` triggered while handling that request
    /// so timelines, SVG sequence diagrams, and Mermaid exports preserve exact causal order.
    ///
    pub enum TraceEvent {
        case HttpExchange({
            method     = Method,
            path       = String,
            status     = Int32,
            reqPreview = Option[String],
            resPreview = Option[String],
            effects    = List[(String, String, String)]
        })
        case EffectCall({
            domain = String,
            action = String,
            detail = String
        })
    }

    // --- Recording Helpers ---

    ///
    /// Records a domain or infrastructure effect event (e.g. `("JobQueue", "enqueue", "send_receipt")`).
    ///
    pub def record(domain: String, action: String, detail: String): Unit \ SpecTrace =
        SpecTrace.emit(TraceEvent.EffectCall({
            domain = domain,
            action = action,
            detail = detail
        }))

    ///
    /// Records an HTTP request/response exchange in the active trace.
    ///
    pub def recordHttp(
        method: Method,
        path: String,
        status: Int32,
        reqPreview: Option[String],
        resPreview: Option[String]
    ): Unit \ SpecTrace =
        SpecTrace.emit(TraceEvent.HttpExchange({
            method     = method,
            path       = path,
            status     = status,
            reqPreview = reqPreview,
            resPreview = resPreview,
            effects    = Nil
        }))

    // --- Handlers ---

    ///
    /// Discards all `SpecTrace` events with zero overhead (for production or untraced runs).
    ///
    pub def runSilent(f: Unit -> a \ ef): a \ (ef - SpecTrace) =
        run {
            f()
        } with handler SpecTrace {
            def emit(_, k) = k()
        }

    ///
    /// Runs `f` purely and returns `(result, traceEventsInOrder)`.
    ///
    pub def runCollecting(f: Unit -> a \ ef): (a, List[TraceEvent]) \ (ef - SpecTrace) =
        region rc {
            let ref = Ref.fresh(rc, Nil);
            let res = runInto(ref, f);
            (res, List.reverse(Ref.get(ref)))
        }

    ///
    /// Runs `f` appending recorded `TraceEvent`s (in reverse order) into a region-scoped `Ref`.
    ///
    pub def runInto(
        eventsRef: Ref[List[TraceEvent], r],
        f: Unit -> a \ ef
    ): a \ (ef - SpecTrace) + r =
        run {
            f()
        } with handler SpecTrace {
            def emit(ev, k) = {
                Ref.transform(xs -> ev :: xs, eventsRef);
                k()
            }
        }

    // --- Built-in Non-Invasive Spy Wrappers for Standard Weft Effects ---

    ///
    /// Transparently observes every `JobQueue.enqueue` call, emitting a `SpecTrace` event
    /// (`domain = "JobQueue"`, `action = "enqueue"`) and forwarding to the outer `JobQueue` handler.
    ///
    pub def watchJobQueue(f: Unit -> a \ ef): a \ (ef - JobQueue) + {JobQueue, SpecTrace} =
        run {
            f()
        } with handler JobQueue {
            def enqueue(spec, k) = {
                let detail = "kind=${JobSpec.kind(spec)} queue=${JobSpec.queue(spec)}";
                record("JobQueue", "enqueue", detail);
                k(JobQueue.enqueue(spec))
            }
        }

    ///
    /// Transparently observes every `Mailer.rawSend` call, emitting a `SpecTrace` event
    /// (`domain = "Mailer"`, `action = "send"`) and forwarding to the outer `Mailer` handler.
    ///
    pub def watchMailer(f: Unit -> a \ ef): a \ (ef - Mailer) + {Mailer, SpecTrace} =
        run {
            f()
        } with handler Mailer {
            def rawSend(email, k) = {
                let recipients = String.intercalate(", ", Email.to(email));
                let detail = "to=${recipients} subject=${Email.subject(email)}";
                record("Mailer", "send", detail);
                k(Mailer.rawSend(email))
            }
        }

    ///
    /// Transparently observes every `Logger.log` call, emitting a `SpecTrace` event
    /// (`domain = "Logger"`, `action = "<severity>"`) and forwarding to the outer `Logger` handler.
    ///
    pub def watchLogger(f: Unit -> a \ ef): a \ (ef - Logger) + {Logger, SpecTrace} =
        run {
            f()
        } with handler Logger {
            def log(sev, msg, k) = {
                record("Logger", "${sev}", RichString.toString(msg));
                Logger.log(sev, msg);
                k()
            }
        }

    // --- Query & Inspection Helpers ---

    pub def effectCalls(events: List[TraceEvent]): List[(String, String, String)] =
        List.flatMap(ev -> match ev {
            case TraceEvent.EffectCall(r)   => (r#domain, r#action, r#detail) :: Nil
            case TraceEvent.HttpExchange(r) => r#effects
        }, events)

    pub def hasEffect(domain: String, action: String, events: List[TraceEvent]): Bool =
        List.exists(match (d, a, _) -> d == domain and a == action, effectCalls(events))

    pub def hasEffectContaining(
        domain: String,
        action: String,
        detailSubstr: String,
        events: List[TraceEvent]
    ): Bool =
        List.exists(
            match (d, a, det) ->
                d == domain and
                a == action and
                String.contains({substr = detailSubstr}, det),
            effectCalls(events)
        )

    pub def countEffects(domain: String, action: String, events: List[TraceEvent]): Int32 =
        List.count(match (d, a, _) -> d == domain and a == action, effectCalls(events))

    pub def httpExchanges(events: List[TraceEvent]): List[(Method, String, Int32)] =
        List.filterMap(ev -> match ev {
            case TraceEvent.HttpExchange(r) => Some((r#method, r#path, r#status))
            case _                          => None
        }, events)

    // --- Serialization, Mermaid & Native SVG Sequence Diagram ---

    pub def eventToJson(ev: TraceEvent): Json = match ev {
        case TraceEvent.HttpExchange(r) =>
            let effsJson = List.map(match (d, a, det) ->
                Json.obj(
                    ("domain", Json.str(d)) ::
                    ("action", Json.str(a)) ::
                    ("detail", Json.str(det)) ::
                    Nil
                ),
                r#effects
            );
            let base =
                ("kind",    Json.str("http")) ::
                ("method",  Json.str("${r#method}")) ::
                ("path",    Json.str(r#path)) ::
                ("status",  Json.int(r#status)) ::
                ("effects", Json.arr(effsJson)) ::
                Nil;
            let withReq = match r#reqPreview {
                case Some(p) => List.append(base, ("reqPreview", Json.str(p)) :: Nil)
                case None    => base
            };
            let withRes = match r#resPreview {
                case Some(p) => List.append(withReq, ("resPreview", Json.str(p)) :: Nil)
                case None    => withReq
            };
            Json.obj(withRes)
        case TraceEvent.EffectCall(r) =>
            Json.obj(
                ("kind",   Json.str("effect")) ::
                ("domain", Json.str(r#domain)) ::
                ("action", Json.str(r#action)) ::
                ("detail", Json.str(r#detail)) ::
                Nil
            )
    }

    ///
    /// Generates a causally ordered Mermaid `sequenceDiagram` from a scenario's recorded trace.
    ///
    pub def toMermaid(events: List[TraceEvent]): String = region rc {
        let sb = StringBuilder.empty(rc);
        StringBuilder.appendLine("sequenceDiagram", sb);
        StringBuilder.appendLine("    participant Client", sb);
        StringBuilder.appendLine("    participant App", sb);
        let domains = collectDomains(events);
        List.forEach(d -> StringBuilder.appendLine("    participant ${sanitizeParticipant(d)}", sb), domains);
        List.forEach(ev -> match ev {
            case TraceEvent.HttpExchange(r) =>
                let label = sanitizeLabel("${r#method} ${r#path}");
                StringBuilder.appendLine("    Client->>App: ${label}", sb);
                List.forEach(match (d, a, det) -> {
                    let target = sanitizeParticipant(d);
                    let effLabel = sanitizeLabel("${a}: ${truncate(64, det)}");
                    StringBuilder.appendLine("    App->>${target}: ${effLabel}", sb)
                }, r#effects);
                StringBuilder.appendLine("    App-->>Client: HTTP ${r#status}", sb)
            case TraceEvent.EffectCall(r) =>
                let target = sanitizeParticipant(r#domain);
                let label = sanitizeLabel("${r#action}: ${truncate(64, r#detail)}");
                StringBuilder.appendLine("    App->>${target}: ${label}", sb)
        }, events);
        StringBuilder.toString(sb)
    }

    enum DiagramArrow {
        case Arrow({
            fromIdx  = Int32,
            toIdx    = Int32,
            label    = String,
            sublabel = Option[String],
            dashed   = Bool,
            tone     = String
        })
    }

    ///
    /// Renders a clean, zero-dependency, theme-aware native SVG sequence diagram directly
    /// from recorded `TraceEvent`s (causally ordered: Request -> Effects -> Response).
    ///
    pub def toSvg(events: List[TraceEvent]): String = region rc {
        let domains = collectDomains(events);
        let participants = "Client" :: "App" :: domains;
        let pCount = List.length(participants);

        let idxMap = List.zipWithIndex(participants)
            |> List.foldLeft((acc, pair) -> {
                let (i, name) = pair;
                Map.insert(name, i, acc)
            }, Map.empty());

        let arrows = List.flatMap(ev -> match ev {
            case TraceEvent.HttpExchange(r) =>
                let reqArrow = DiagramArrow.Arrow({
                    fromIdx  = 0,
                    toIdx    = 1,
                    label    = "${r#method} ${truncate(32, r#path)}",
                    sublabel = None,
                    dashed   = false,
                    tone     = "accent"
                });
                let effArrows = List.map(match (d, a, det) -> {
                    let targetIdx = Map.getWithDefault(d, 1, idxMap);
                    DiagramArrow.Arrow({
                        fromIdx  = 1,
                        toIdx    = targetIdx,
                        label    = a,
                        sublabel = if (String.isEmpty(det)) None else Some(truncate(36, det)),
                        dashed   = false,
                        tone     = "pass"
                    })
                }, r#effects);
                let resTone = if (r#status >= 400) "fail" else "muted";
                let resArrow = DiagramArrow.Arrow({
                    fromIdx  = 1,
                    toIdx    = 0,
                    label    = "HTTP ${r#status}",
                    sublabel = None,
                    dashed   = true,
                    tone     = resTone
                });
                List.append(reqArrow :: effArrows, resArrow :: Nil)
            case TraceEvent.EffectCall(r) =>
                let targetIdx = Map.getWithDefault(r#domain, 1, idxMap);
                DiagramArrow.Arrow({
                    fromIdx  = 1,
                    toIdx    = targetIdx,
                    label    = r#action,
                    sublabel = if (String.isEmpty(r#detail)) None else Some(truncate(36, r#detail)),
                    dashed   = false,
                    tone     = "pass"
                }) :: Nil
        }, events);

        let colW = 190;
        let padX = 95;
        let width = Int32.max(460, (pCount - 1) * colW + padX * 2);
        let topY = 44;
        let rowH = 44;
        let startY = topY + 34;
        let arrowCount = List.length(arrows);
        let bottomY = startY + arrowCount * rowH + 14;
        let height = bottomY + 18;
        let xOf = i -> padX + i * colW;

        let sb = StringBuilder.empty(rc);
        StringBuilder.appendString(
            "<svg class=\"seq-svg\" viewBox=\"0 0 ${width} ${height}\" style=\"max-width:${width}px\" role=\"img\" aria-label=\"Execution sequence diagram\" xmlns=\"http://www.w3.org/2000/svg\">",
            sb
        );
        StringBuilder.appendString(
            "<defs>" +
            "<marker id=\"arr-accent\" viewBox=\"0 0 10 10\" refX=\"9\" refY=\"5\" markerWidth=\"6\" markerHeight=\"6\" orient=\"auto-start-reverse\"><path d=\"M0,1 L9,5 L0,9 z\" fill=\"var(--accent)\"/></marker>" +
            "<marker id=\"arr-pass\" viewBox=\"0 0 10 10\" refX=\"9\" refY=\"5\" markerWidth=\"6\" markerHeight=\"6\" orient=\"auto-start-reverse\"><path d=\"M0,1 L9,5 L0,9 z\" fill=\"var(--pass)\"/></marker>" +
            "<marker id=\"arr-fail\" viewBox=\"0 0 10 10\" refX=\"9\" refY=\"5\" markerWidth=\"6\" markerHeight=\"6\" orient=\"auto-start-reverse\"><path d=\"M0,1 L9,5 L0,9 z\" fill=\"var(--fail)\"/></marker>" +
            "<marker id=\"arr-muted\" viewBox=\"0 0 10 10\" refX=\"9\" refY=\"5\" markerWidth=\"6\" markerHeight=\"6\" orient=\"auto-start-reverse\"><path d=\"M0,1 L9,5 L0,9 z\" fill=\"var(--muted)\"/></marker>" +
            "</defs>",
            sb
        );

        // Lifelines & Participant headers
        List.forEach(match (i, pName) -> {
            let cx = xOf(i);
            let boxW = Int32.max(88, Int32.min(156, String.length(pName) * 8 + 28));
            let bx = cx - boxW / 2;
            StringBuilder.appendString(
                "<line x1=\"${cx}\" y1=\"${topY}\" x2=\"${cx}\" y2=\"${bottomY}\" stroke=\"var(--border-strong)\" stroke-width=\"1\" stroke-dasharray=\"3 4\"/>",
                sb
            );
            StringBuilder.appendString(
                "<rect x=\"${bx}\" y=\"12\" width=\"${boxW}\" height=\"28\" rx=\"2\" fill=\"var(--surface)\" stroke=\"var(--border-strong)\" stroke-width=\"1\"/>",
                sb
            );
            StringBuilder.appendString(
                "<text x=\"${cx}\" y=\"30\" text-anchor=\"middle\" font-size=\"11.5\" font-weight=\"600\" letter-spacing=\"0.02em\" fill=\"var(--text)\">${escapeXml(pName)}</text>",
                sb
            )
        }, List.zipWithIndex(participants));

        // Arrows
        List.forEach(match (idx, a) -> {
            let DiagramArrow.Arrow(r) = a;
            let y = startY + idx * rowH;
            let x1 = xOf(r#fromIdx);
            let x2 = xOf(r#toIdx);
            let strokeColor = match r#tone {
                case "accent" => "var(--accent)"
                case "pass"   => "var(--pass)"
                case "fail"   => "var(--fail)"
                case _        => "var(--muted)"
            };
            let marker = "url(#arr-${r#tone})";
            let dashAttr = if (r#dashed) " stroke-dasharray=\"5 4\"" else "";
            let midX = (x1 + x2) / 2;
            if (x1 == x2) {
                StringBuilder.appendString(
                    "<path d=\"M${x1},${y - 6} C${x1 + 42},${y - 6} ${x1 + 42},${y + 10} ${x1 + 4},${y + 10}\" fill=\"none\" stroke=\"${strokeColor}\" stroke-width=\"1.5\" marker-end=\"${marker}\"/>",
                    sb
                );
                StringBuilder.appendString(
                    "<text x=\"${x1 + 48}\" y=\"${y + 5}\" text-anchor=\"start\" font-size=\"11\" font-family=\"var(--font-mono)\" fill=\"var(--text)\">${escapeXml(r#label)}</text>",
                    sb
                )
            } else {
                let adjX2 = if (x2 > x1) x2 - 4 else x2 + 4;
                StringBuilder.appendString(
                    "<line x1=\"${x1}\" y1=\"${y}\" x2=\"${adjX2}\" y2=\"${y}\" stroke=\"${strokeColor}\" stroke-width=\"1.6\"${dashAttr} marker-end=\"${marker}\"/>",
                    sb
                );
                let textFill = if (r#tone == "fail") "var(--fail)" else "var(--text)";
                StringBuilder.appendString(
                    "<text x=\"${midX}\" y=\"${y - 7}\" text-anchor=\"middle\" font-size=\"11.5\" font-weight=\"500\" font-family=\"var(--font-mono)\" fill=\"${textFill}\">${escapeXml(r#label)}</text>",
                    sb
                );
                match r#sublabel {
                    case Some(sub) =>
                        StringBuilder.appendString(
                            "<text x=\"${midX}\" y=\"${y + 13}\" text-anchor=\"middle\" font-size=\"10\" font-family=\"var(--font-mono)\" fill=\"var(--muted)\">${escapeXml(sub)}</text>",
                            sb
                        )
                    case None => ()
                }
            }
        }, List.zipWithIndex(arrows));

        StringBuilder.appendString("</svg>", sb);
        StringBuilder.toString(sb)
    }

    def collectDomains(events: List[TraceEvent]): List[String] =
        effectCalls(events)
            |> List.map(match (d, _, _) -> d)
            |> List.distinct

    def escapeXml(s: String): String =
        s
            |> String.replace({src = "&"},  {dst = "&amp;"})
            |> String.replace({src = "<"},  {dst = "&lt;"})
            |> String.replace({src = ">"},  {dst = "&gt;"})
            |> String.replace({src = "\""}, {dst = "&quot;"})
            |> String.replace({src = "'"},  {dst = "&#39;"})

    def sanitizeParticipant(s: String): String =
        String.replace({src = " "}, {dst = "_"}, String.trim(s))

    def sanitizeLabel(s: String): String =
        s
            |> String.replace({src = "\n"}, {dst = " "})
            |> String.replace({src = "\r"}, {dst = ""})
            |> String.replace({src = ";"},  {dst = ","})

    def truncate(maxLen: Int32, s: String): String =
        if (String.length(s) <= maxLen) s
        else String.sliceLeft({end = maxLen}, s) + "..."

}
