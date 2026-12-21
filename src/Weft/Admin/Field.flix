pub mod Weft.Admin.Field {
    use Weft.Admin.Types
    use Weft.Admin.Types.Tone
    use Weft.Codec
    use Weft.Codec.FieldMeta
    use Weft.FormView
    use Weft.Url
    use Weft.View

    ///
    /// Declarative table column specification for list views and CSV export.
    ///
    pub enum Column[row] {
        case Column({
            key        = String,
            label      = String,
            sortable   = Bool,
            alignRight = Bool,
            renderCell = (String, String, row) -> View,
            csvValue   = row -> String
        })
    }

    ///
    /// Form input widget override for individual fields in `FormView`-driven admin forms.
    ///
    pub enum Widget {
        case Auto
        case Text
        case Textarea(Int32)
        case Select(List[(String, String)])
        case Radio(List[(String, String)])
        case Checkbox
        case Number
        case MoneyCents(String)
        case Date
        case DateTime
        case Password
        case ReadOnly
        case Hidden
        case FkLookup(String, String -> String)
        case Custom((String, String, List[String]) -> View)
    }

    ///
    /// Visual grouping of form fields into cards, collapsible disclosures, or tabs.
    ///
    pub enum Fieldset {
        case Fieldset({
            title              = String,
            description        = Option[String],
            fields             = List[String],
            collapsible        = Bool,
            collapsedByDefault = Bool,
            tab                = Option[String]
        })
    }

    // =========================================================================
    // Column Builders
    // =========================================================================

    pub def text(key: String, label: String, extract: row -> String): Column[row] =
        Column.Column({
            key        = key,
            label      = label,
            sortable   = false,
            alignRight = false,
            renderCell = (_, _, r) -> View.text(extract(r)),
            csvValue   = extract
        })

    ///
    /// Renders the cell value as a primary link to the record's detail/edit page.
    ///
    pub def link(key: String, label: String, extract: row -> String): Column[row] =
        Column.Column({
            key        = key,
            label      = label,
            sortable   = false,
            alignRight = false,
            renderCell = (_, detailUrl, r) ->
                View.a(Vector#{
                    View.cls("wa-row-link"),
                    View.href(detailUrl),
                    View.text(extract(r))
                }),
            csvValue   = extract
        })

    pub def code(key: String, label: String, extract: row -> String): Column[row] =
        Column.Column({
            key        = key,
            label      = label,
            sortable   = false,
            alignRight = false,
            renderCell = (_, _, r) ->
                View.code(Vector#{ View.cls("wa-code"), View.text(extract(r)) }),
            csvValue   = extract
        })

    pub def int(key: String, label: String, extract: row -> Int32): Column[row] =
        Column.Column({
            key        = key,
            label      = label,
            sortable   = false,
            alignRight = true,
            renderCell = (_, _, r) ->
                View.span(Vector#{ View.cls("wa-num"), View.text("${extract(r)}") }),
            csvValue   = r -> "${extract(r)}"
        })

    pub def int64(key: String, label: String, extract: row -> Int64): Column[row] =
        Column.Column({
            key        = key,
            label      = label,
            sortable   = false,
            alignRight = true,
            renderCell = (_, _, r) ->
                View.span(Vector#{ View.cls("wa-num"), View.text("${extract(r)}") }),
            csvValue   = r -> "${extract(r)}"
        })

    pub def money(key: String, label: String, symbol: String, extractCents: row -> Int64): Column[row] =
        Column.Column({
            key        = key,
            label      = label,
            sortable   = false,
            alignRight = true,
            renderCell = (_, _, r) ->
                View.span(Vector#{
                    View.cls("wa-num"),
                    View.text(Types.formatMoneyCents(symbol, extractCents(r)))
                }),
            csvValue   = r -> Types.formatMoneyCents(symbol, extractCents(r))
        })

    pub def badge(
        key: String,
        label: String,
        toneOf: row -> Tone,
        textOf: row -> String
    ): Column[row] =
        Column.Column({
            key        = key,
            label      = label,
            sortable   = false,
            alignRight = false,
            renderCell = (_, _, r) ->
                View.span(Vector#{
                    View.cls("wa-badge ${Types.toneClass(toneOf(r))}"),
                    View.text(textOf(r))
                }),
            csvValue   = textOf
        })

    pub def boolBadge(
        key: String,
        label: String,
        extract: row -> Bool
    ): Column[row] =
        boolBadgeLabeled(key, label, "Yes", "No", extract)

    pub def boolBadgeLabeled(
        key: String,
        label: String,
        trueLabel: String,
        falseLabel: String,
        extract: row -> Bool
    ): Column[row] =
        badge(
            key,
            label,
            r -> if (extract(r)) Tone.Success else Tone.Neutral,
            r -> if (extract(r)) trueLabel else falseLabel
        )

    pub def timestampMs(key: String, label: String, extract: row -> Int64): Column[row] =
        Column.Column({
            key        = key,
            label      = label,
            sortable   = false,
            alignRight = false,
            renderCell = (_, _, r) ->
                View.span(Vector#{
                    View.cls("wa-muted wa-num"),
                    View.text(Types.formatUtcTimestampMs(extract(r)))
                }),
            csvValue   = r -> Types.formatUtcTimestampMs(extract(r))
        })

    pub def truncate(key: String, label: String, maxChars: Int32, extract: row -> String): Column[row] =
        Column.Column({
            key        = key,
            label      = label,
            sortable   = false,
            alignRight = false,
            renderCell = (_, _, r) -> {
                let s = extract(r);
                let lim = Int32.max(4, maxChars);
                let shown = if (String.length(s) <= lim) s
                            else "${String.sliceLeft({end = lim - 1}, s)}…";
                View.span(Vector#{ View.titleAttr(s), View.text(shown) })
            },
            csvValue   = extract
        })

    pub def thumb(key: String, label: String, extractUrl: row -> String): Column[row] =
        Column.Column({
            key        = key,
            label      = label,
            sortable   = false,
            alignRight = false,
            renderCell = (_, _, r) -> {
                let u = String.trim(extractUrl(r));
                if (String.isEmpty(u))
                    View.span(Vector#{ View.cls("wa-thumb-empty"), View.text("—") })
                else
                    View.imgEl(Vector#{
                        View.cls("wa-thumb"),
                        View.src(u),
                        View.alt(label),
                        View.loading("lazy")
                    })
            },
            csvValue   = extractUrl
        })

    pub def custom(
        key: String,
        label: String,
        renderFn: (String, String, row) -> View,
        csvFn: row -> String
    ): Column[row] =
        Column.Column({
            key        = key,
            label      = label,
            sortable   = false,
            alignRight = false,
            renderCell = renderFn,
            csvValue   = csvFn
        })

    pub def sortable(col: Column[row]): Column[row] = {
        let Column.Column(r) = col;
        Column.Column({ sortable = true | r })
    }

    pub def alignRight(col: Column[row]): Column[row] = {
        let Column.Column(r) = col;
        Column.Column({ alignRight = true | r })
    }

    pub def colKey(c: Column[row]): String           = let Column.Column(r) = c; r#key
    pub def colLabel(c: Column[row]): String         = let Column.Column(r) = c; r#label
    pub def colSortable(c: Column[row]): Bool        = let Column.Column(r) = c; r#sortable
    pub def colAlignRight(c: Column[row]): Bool      = let Column.Column(r) = c; r#alignRight
    pub def colRender(basePath: String, detailUrl: String, row: row, c: Column[row]): View =
        let Column.Column(r) = c; (r#renderCell)(basePath, detailUrl, row)
    pub def colCsv(row: row, c: Column[row]): String =
        let Column.Column(r) = c; (r#csvValue)(row)

    // =========================================================================
    // Widget Constructors
    // =========================================================================

    pub def textarea(rows: Int32): Widget                      = Widget.Textarea(Int32.max(2, rows))
    pub def selectWidget(opts: List[(String, String)]): Widget = Widget.Select(opts)
    pub def radio(opts: List[(String, String)]): Widget        = Widget.Radio(opts)
    pub def checkbox(): Widget                                 = Widget.Checkbox
    pub def number(): Widget                                   = Widget.Number
    pub def moneyCents(symbol: String): Widget                 = Widget.MoneyCents(symbol)
    pub def date(): Widget                                     = Widget.Date
    pub def dateTime(): Widget                                 = Widget.DateTime
    pub def password(): Widget                                 = Widget.Password
    pub def readOnly(): Widget                                 = Widget.ReadOnly
    pub def hidden(): Widget                                   = Widget.Hidden
    pub def fkLookup(lookupUrl: String, labelForId: String -> String): Widget =
        Widget.FkLookup(lookupUrl, labelForId)
    pub def customWidget(renderFn: (String, String, List[String]) -> View): Widget =
        Widget.Custom(renderFn)

    // =========================================================================
    // Fieldset Constructors
    // =========================================================================

    pub def fieldset(title: String, fields: List[String]): Fieldset =
        Fieldset.Fieldset({
            title              = title,
            description        = None,
            fields             = fields,
            collapsible        = false,
            collapsedByDefault = false,
            tab                = None
        })

    pub def collapsibleFieldset(title: String, fields: List[String]): Fieldset =
        Fieldset.Fieldset({
            title              = title,
            description        = None,
            fields             = fields,
            collapsible        = true,
            collapsedByDefault = true,
            tab                = None
        })

    pub def withFieldsetDesc(desc: String, fs: Fieldset): Fieldset = {
        let Fieldset.Fieldset(r) = fs;
        Fieldset.Fieldset({ description = Some(desc) | r })
    }

    pub def withFieldsetTab(tabName: String, fs: Fieldset): Fieldset = {
        let Fieldset.Fieldset(r) = fs;
        Fieldset.Fieldset({ tab = Some(tabName) | r })
    }

    pub def fieldsetFields(fs: Fieldset): List[String] =
        let Fieldset.Fieldset(r) = fs; r#fields

    // =========================================================================
    // FormView + Widget + Fieldset Rendering Engine
    // =========================================================================

    ///
    /// Renders a single field from `FormView[a]` applying any `Widget` override.
    ///
    pub def renderField(
        fieldName: String,
        widget: Widget,
        fv: FormView[a]
    ): View = {
        let labelText = Types.humanize(fieldName);
        match widget {
            case Widget.Auto              => FormView.autoFieldLabeled(fieldName, labelText, fv)
            case Widget.Text              => FormView.textField(fieldName, labelText, fv)
            case Widget.Textarea(rows)    => FormView.textareaField(fieldName, labelText, rows, fv)
            case Widget.Select(opts)      => FormView.selectField(fieldName, labelText, opts, fv)
            case Widget.Checkbox          => FormView.checkboxField(fieldName, labelText, fv)
            case Widget.Number            => FormView.numberField(fieldName, labelText, fv)
            case Widget.Date              => FormView.inputField(fieldName, labelText, "date", Vector#{}, fv)
            case Widget.DateTime          => FormView.inputField(fieldName, labelText, "datetime-local", Vector#{}, fv)
            case Widget.Password          => FormView.passwordField(fieldName, labelText, fv)
            case Widget.Hidden            =>
                View.input(Vector#{
                    View.type_("hidden"),
                    View.name(fieldName),
                    View.value(FormView.valueOf(fieldName, fv))
                })
            case Widget.ReadOnly          =>
                let cur = FormView.valueOf(fieldName, fv);
                View.div(Vector#{
                    View.cls("weft-field wa-field-readonly"),
                    View.label(Vector#{ View.text(labelText) }),
                    View.input(Vector#{
                        View.type_("hidden"),
                        View.name(fieldName),
                        View.value(cur)
                    }),
                    View.div(Vector#{ View.cls("wa-readonly-box"), View.text(if (String.isEmpty(cur)) "—" else cur) })
                })
            case Widget.MoneyCents(sym)   =>
                let raw = FormView.valueOf(fieldName, fv);
                let preview = match Int64.fromString(String.trim(raw)) {
                    case Some(c) => " (${Types.formatMoneyCents(sym, c)})"
                    case None    => ""
                };
                FormView.inputField(
                    fieldName,
                    "${labelText} (cents${preview})",
                    "number",
                    Vector#{ View.stepAttr("1") },
                    fv
                )
            case Widget.Radio(opts)       =>
                let cur = FormView.valueOf(fieldName, fv);
                let errs = FormView.errorsFor(fieldName, fv);
                View.div(Vector#{
                    View.cls("weft-field wa-field-radio"),
                    View.clsIf(not List.isEmpty(errs), "has-error"),
                    View.label(Vector#{ View.text(labelText) }),
                    View.div(Vector#{
                        View.cls("wa-radio-group"),
                        View.each(opts, match (v, lbl) ->
                            View.label(Vector#{
                                View.cls("wa-radio-opt"),
                                View.input(Vector#{
                                    View.type_("radio"),
                                    View.name(fieldName),
                                    View.value(v),
                                    View.boolAttr("checked", cur == v)
                                }),
                                View.spanText(lbl)
                            })
                        )
                    }),
                    View.when(not List.isEmpty(errs),
                        View.div(Vector#{
                            View.cls("weft-field-errors"),
                            View.each(errs, e -> View.spanText(e))
                        })
                    )
                })
            case Widget.FkLookup(lookupUrl, labelForId) =>
                let domId = FormView.domIdFor(fieldName, fv);
                let curVal = FormView.valueOf(fieldName, fv);
                let resolvedLabel = if (String.isEmpty(String.trim(curVal))) "" else labelForId(curVal);
                let resultsId = "${domId}-results";
                let errs = FormView.errorsFor(fieldName, fv);
                let sep = if (String.contains({substr = "?"}, lookupUrl)) "&" else "?";
                let targetUrl = "${lookupUrl}${sep}target=${Url.encode(domId)}&results=${Url.encode(resultsId)}";
                View.div(Vector#{
                    View.cls("weft-field wa-fk-field"),
                    View.clsIf(not List.isEmpty(errs), "has-error"),
                    View.label(Vector#{ View.for_(domId), View.text(labelText) }),
                    View.div(Vector#{
                        View.cls("wa-fk-row"),
                        View.input(Vector#{
                            View.type_("text"),
                            View.id(domId),
                            View.name(fieldName),
                            View.value(curVal),
                            View.cls("wa-fk-id"),
                            View.placeholder("ID")
                        }),
                        View.input(Vector#{
                            View.type_("search"),
                            View.id("${domId}-search"),
                            View.name("q"),
                            View.value(resolvedLabel),
                            View.cls("wa-fk-search"),
                            View.placeholder("Search ${labelText}…"),
                            View.autocomplete("off"),
                            View.data("wa-fk-search", targetUrl),
                            View.data("wa-fk-results", resultsId),
                            View.hxGet(targetUrl),
                            View.hxTrigger("input changed delay:200ms, focus"),
                            View.hxTarget("#${resultsId}"),
                            View.hxSwap("innerHTML")
                        })
                    }),
                    View.div(Vector#{ View.id(resultsId), View.cls("wa-fk-results") }),
                    View.when(not List.isEmpty(errs),
                        View.div(Vector#{
                            View.cls("weft-field-errors"),
                            View.each(errs, e -> View.spanText(e))
                        })
                    )
                })
            case Widget.Custom(renderFn) =>
                renderFn(fieldName, FormView.valueOf(fieldName, fv), FormView.errorsFor(fieldName, fv))
        }
    }

    ///
    /// Renders all fields of `FormView[a]`, organized by `fieldsets` (if provided) and applying
    /// `widgets` overrides. Any codec field omitted from `fieldsets` is automatically appended
    /// in an `"Additional Fields"` card so required inputs are never silently dropped.
    ///
    pub def renderFormBody(
        codec: Codec[a],
        fieldsets: List[Fieldset],
        widgets: Map[String, Widget],
        fv: FormView[a]
    ): View = {
        let allFieldNames = Codec.fields(codec) |> List.map(fm -> {
            let FieldMeta.FieldMeta(m) = fm;
            m#name
        });
        let renderOne = fname -> {
            let w = Map.getWithDefault(fname, Widget.Auto, widgets);
            renderField(fname, w, fv)
        };
        if (List.isEmpty(fieldsets)) {
            View.section(Vector#{
                View.cls("wa-fieldset wa-fieldset-plain"),
                View.div(Vector#{
                    View.cls("wa-form-rows"),
                    View.each(allFieldNames, renderOne)
                })
            })
        } else {
            let covered = List.foldLeft((acc, fs) ->
                List.foldLeft((s, f) -> Set.insert(f, s), acc, fieldsetFields(fs)),
                Set.empty(),
                fieldsets
            );
            let remaining = List.filter(f -> not Set.memberOf(f, covered), allFieldNames);
            let renderSet = fs -> {
                let Fieldset.Fieldset(r) = fs;
                let inner = View.div(Vector#{
                    View.cls("wa-form-rows"),
                    View.each(r#fields, renderOne)
                });
                if (r#collapsible) {
                    View.details(Vector#{
                        View.cls("wa-fieldset wa-fieldset-collapsible"),
                        View.boolAttr("open", not r#collapsedByDefault),
                        View.summary(Vector#{
                            View.cls("wa-fieldset-summary"),
                            View.span(Vector#{
                                View.cls("wa-fieldset-title"),
                                View.text(r#title),
                                View.whenSome(r#description, d -> View.span(Vector#{ View.cls("wa-fieldset-desc"), View.text(" — ${d}") }))
                            }),
                            View.span(Vector#{ View.cls("wa-collapse-hint"), View.text("") })
                        }),
                        View.div(Vector#{ View.cls("wa-fieldset-body"), inner })
                    })
                } else {
                    View.section(Vector#{
                        View.cls("wa-fieldset"),
                        View.div(Vector#{
                            View.cls("wa-fieldset-head"),
                            View.h3Text(r#title),
                            View.whenSome(r#description, d -> View.p(Vector#{ View.cls("wa-fieldset-desc"), View.text(d) }))
                        }),
                        View.div(Vector#{ View.cls("wa-fieldset-body"), inner })
                    })
                }
            };
            View.frag(Vector#{
                View.each(fieldsets, renderSet),
                View.when(not List.isEmpty(remaining),
                    renderSet(fieldset("Other Fields", remaining))
                )
            })
        }
    }

}
