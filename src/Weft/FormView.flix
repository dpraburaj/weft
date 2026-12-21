pub mod Weft.FormView {
    use Weft.Codec
    use Weft.Codec.Constraint
    use Weft.Codec.FieldMeta
    use Weft.Csrf
    use Weft.FormView
    use Weft.OpenApi.Schema
    use Weft.Random
    use Weft.Session
    use Weft.ValidationError
    use Weft.ValidationError.ValidationErrors
    use Weft.View

    ///
    /// `Codec[a]`-bound HTML form state uniting:
    /// - Submitted or pre-populated field values (`Map[String, String]`)
    /// - Per-field validation errors (`ValidationErrors`)
    /// - Declarative HTML5 constraints (`required`, `minlength`, `maxlength`, `min`, `max`,
    ///   input types, `<select>` options, and help text) derived directly from `Codec[a]`
    /// - Optional CSRF hidden input (`_csrf`)
    ///
    /// Ensures your HTML form fields, client-side constraints, `aria-invalid` accessibility
    /// attributes, and server-side validation rules never drift out of sync.
    ///
    pub enum FormView[a] {
        case FormView({
            codec      = Codec[a],
            fieldMetas = Map[String, FieldMeta],
            ordered    = List[FieldMeta],
            values     = Map[String, String],
            errors     = ValidationErrors,
            csrfToken  = Option[String],
            idPrefix   = String
        })
    }

    // =========================================================================
    // Constructors & State Combinators
    // =========================================================================

    ///
    /// Creates an empty `FormView[a]` for `codec` (initial `GET` render).
    ///
    pub def empty(codec: Codec[a]): FormView[a] =
        fromMap(codec, Map.empty(), ValidationError.empty())

    ///
    /// Creates a `FormView[a]` from raw submitted form parameters (`Req.formParams()`) and
    /// `ValidationErrors` (ideal for `422 Unprocessable Entity` re-renders that preserve user input).
    ///
    pub def fromMap(
        codec: Codec[a],
        rawValues: Map[String, String],
        errs: ValidationErrors
    ): FormView[a] = {
        let metas = Codec.fields(codec);
        let metaMap = List.foldLeft((acc, fm) -> {
            let FieldMeta.FieldMeta(m) = fm;
            Map.insert(m#name, fm, acc)
        }, Map.empty(), metas);
        FormView.FormView({
            codec      = codec,
            fieldMetas = metaMap,
            ordered    = metas,
            values     = rawValues,
            errors     = errs,
            csrfToken  = None,
            idPrefix   = "field-"
        })
    }

    ///
    /// Creates a `FormView[a]` pre-populated from an existing typed domain value `currentValue`
    /// (ideal for "Edit" forms), using `Codec.encodeFormMap`.
    ///
    pub def fromValue(
        codec: Codec[a],
        currentValue: a,
        errs: ValidationErrors
    ): FormView[a] =
        fromMap(codec, Codec.encodeFormMap(codec, currentValue), errs)

    ///
    /// Replaces the `ValidationErrors` on `fv`.
    ///
    pub def withErrors(errs: ValidationErrors, fv: FormView[a]): FormView[a] = {
        let FormView.FormView(r) = fv;
        FormView.FormView({ errors = errs | r })
    }

    ///
    /// Decodes the current submitted form values using the bound `Codec[a]`.
    ///
    pub def decode(fv: FormView[a]): Result[ValidationErrors, a] = {
        let FormView.FormView(r) = fv;
        Codec.decodeFormMap(r#codec, r#values)
    }

    ///
    /// Attaches an explicit CSRF token string to `fv` (rendered by `csrfInput` and `autoFields`).
    ///
    pub def withCsrf(tok: String, fv: FormView[a]): FormView[a] = {
        let FormView.FormView(r) = fv;
        FormView.FormView({ csrfToken = Some(tok) | r })
    }

    ///
    /// Reads (or lazily generates) the active session's CSRF token via `Csrf.token()` and attaches it to `fv`.
    ///
    pub def withSessionCsrf(fv: FormView[a]): FormView[a] \ {Session, Random} =
        withCsrf(Csrf.token(), fv)

    ///
    /// Sets a custom DOM `id` prefix (default `"field-"`) so multiple forms on the same page
    /// never collide on `<label for="...">` / `<input id="...">` attributes.
    ///
    pub def withIdPrefix(prefix: String, fv: FormView[a]): FormView[a] = {
        let FormView.FormView(r) = fv;
        FormView.FormView({ idPrefix = prefix | r })
    }

    // =========================================================================
    // Introspection Helpers
    // =========================================================================

    pub def valueOf(fieldName: String, fv: FormView[a]): String = {
        let FormView.FormView(r) = fv;
        Map.getWithDefault(fieldName, "", r#values)
    }

    pub def errorsFor(fieldName: String, fv: FormView[a]): List[String] = {
        let FormView.FormView(r) = fv;
        ValidationError.forField(fieldName, r#errors)
    }

    pub def firstErrorFor(fieldName: String, fv: FormView[a]): Option[String] = {
        let FormView.FormView(r) = fv;
        ValidationError.firstForField(fieldName, r#errors)
    }

    pub def hasError(fieldName: String, fv: FormView[a]): Bool = {
        let FormView.FormView(r) = fv;
        ValidationError.hasField(fieldName, r#errors)
    }

    pub def hasAnyErrors(fv: FormView[a]): Bool = {
        let FormView.FormView(r) = fv;
        not ValidationError.isEmpty(r#errors)
    }

    pub def domIdFor(fieldName: String, fv: FormView[a]): String = {
        let FormView.FormView(r) = fv;
        "${r#idPrefix}${fieldName}"
    }

    // =========================================================================
    // CSRF & Form-Level Error Summary Views
    // =========================================================================

    ///
    /// Renders `<input type="hidden" name="_csrf" value="...">` when a CSRF token is attached,
    /// or `View.empty()` otherwise.
    ///
    pub def csrfInput(fv: FormView[a]): View = {
        let FormView.FormView(r) = fv;
        match r#csrfToken {
            case Some(tok) => Csrf.hiddenInputForToken(tok)
            case None      => View.empty()
        }
    }

    ///
    /// Renders an accessible `<div class="weft-form-errors" role="alert">` summary list when
    /// `fv` contains validation errors, or `View.empty()` when valid.
    ///
    pub def errorSummary(fv: FormView[a]): View = {
        let FormView.FormView(r) = fv;
        if (ValidationError.isEmpty(r#errors)) {
            View.empty()
        } else {
            let items = Map.toList(ValidationError.toMap(r#errors))
                |> List.flatMap(match (f, msgs) ->
                    List.map(m -> View.liText("${humanizeLabel(f)}: ${m}"), msgs)
                );
            View.div(Vector#{
                View.cls("weft-form-errors"),
                View.role("alert"),
                View.ul(Vector#{ View.fragList(items) })
            })
        }
    }

    // =========================================================================
    //Codec-Bound Field Renderers
    // =========================================================================

    ///
    /// Renders a labeled `<input>` field automatically enriched with `Codec` constraints
    /// (`required`, `minlength`, `maxlength`, `min`, `max`), current value, `aria-invalid`,
    /// optional description help text, and inline field error messages.
    ///
    pub def inputField(
        fieldName: String,
        labelText: String,
        inputType: String,
        extraAttrs: Vector[View],
        fv: FormView[a]
    ): View = {
        let domId = domIdFor(fieldName, fv);
        let curVal = if (inputType == "password") "" else valueOf(fieldName, fv);
        let control = View.input(Vector#{
            View.type_(inputType),
            View.id(domId),
            View.name(fieldName),
            View.value(curVal),
            codecConstraintAttrs(fieldName, fv),
            a11yErrorAttrs(fieldName, domId, fv),
            View.frag(extraAttrs)
        });
        wrapFieldGroup(fieldName, labelText, domId, control, fv)
    }

    pub def textField(fieldName: String, labelText: String, fv: FormView[a]): View =
        inputField(fieldName, labelText, "text", Vector#{}, fv)

    pub def emailField(fieldName: String, labelText: String, fv: FormView[a]): View =
        inputField(fieldName, labelText, "email", Vector#{}, fv)

    pub def passwordField(fieldName: String, labelText: String, fv: FormView[a]): View =
        inputField(fieldName, labelText, "password", Vector#{}, fv)

    pub def numberField(fieldName: String, labelText: String, fv: FormView[a]): View =
        inputField(fieldName, labelText, "number", Vector#{}, fv)

    ///
    /// Renders a labeled `<textarea>` field enriched with `Codec` length/required constraints,
    /// current text content, `aria-invalid`, and inline error messages.
    ///
    pub def textareaField(
        fieldName: String,
        labelText: String,
        rowsCount: Int32,
        fv: FormView[a]
    ): View = {
        let domId = domIdFor(fieldName, fv);
        let curVal = valueOf(fieldName, fv);
        let control = View.textarea(Vector#{
            View.id(domId),
            View.name(fieldName),
            View.rows(rowsCount),
            codecConstraintAttrs(fieldName, fv),
            a11yErrorAttrs(fieldName, domId, fv),
            View.text(curVal)
        });
        wrapFieldGroup(fieldName, labelText, domId, control, fv)
    }

    ///
    /// Renders a labeled `<select>` field from `(optionValue, optionLabel)` pairs,
    /// marking the active `valueOf(fieldName, fv)` as `selected`.
    ///
    pub def selectField(
        fieldName: String,
        labelText: String,
        options: List[(String, String)],
        fv: FormView[a]
    ): View = {
        let domId = domIdFor(fieldName, fv);
        let curVal = valueOf(fieldName, fv);
        let isReq = isFieldRequired(fieldName, fv);
        let placeholderOpt =
            if (isReq)
                View.empty()
            else
                View.option(Vector#{
                    View.value(""),
                    View.boolAttr("selected", String.isEmpty(curVal)),
                    View.text("—")
                });
        let optionNodes = options |> List.map(match (optVal, optLabel) ->
            View.option(Vector#{
                View.value(optVal),
                View.boolAttr("selected", curVal == optVal),
                View.text(optLabel)
            })
        );
        let control = View.select_(Vector#{
            View.id(domId),
            View.name(fieldName),
            View.boolAttr("required", isReq),
            a11yErrorAttrs(fieldName, domId, fv),
            placeholderOpt,
            View.fragList(optionNodes)
        });
        wrapFieldGroup(fieldName, labelText, domId, control, fv)
    }

    ///
    /// Renders a `<label><input type="checkbox" ...> labelText</label>` field,
    /// treating `"true"`, `"on"`, `"1"`, and `"yes"` as checked.
    /// Emits a preceding `<input type="hidden" name="<field>" value="false">` so unchecked
    /// checkboxes still submit `"false"` (while checked checkboxes send `"false"` then `"true"`,
    /// where last-value-wins yields `true`).
    ///
    pub def checkboxField(fieldName: String, labelText: String, fv: FormView[a]): View = {
        let domId = domIdFor(fieldName, fv);
        let raw = String.toLowerCase(String.trim(valueOf(fieldName, fv)));
        let isChecked = raw == "true" or raw == "on" or raw == "1" or raw == "yes";
        let errs = errorsFor(fieldName, fv);
        let hasErr = not List.isEmpty(errs);
        View.div(Vector#{
            View.cls("weft-field weft-field-checkbox"),
            View.clsIf(hasErr, "has-error"),
            View.input(Vector#{
                View.type_("hidden"),
                View.name(fieldName),
                View.value("false")
            }),
            View.label(Vector#{
                View.for_(domId),
                View.input(Vector#{
                    View.type_("checkbox"),
                    View.id(domId),
                    View.name(fieldName),
                    View.value("true"),
                    View.boolAttr("checked", isChecked),
                    a11yErrorAttrs(fieldName, domId, fv)
                }),
                View.spanText(labelText)
            }),
            renderHelpAndErrors(fieldName, domId, errs, fv)
        })
    }

    ///
    /// Automatically selects and renders the appropriate HTML control (`<select>`, `checkbox`,
    /// `email`, `number`, or `text`) for `fieldName` by inspecting its `Codec` schema & constraints.
    ///
    pub def autoField(fieldName: String, fv: FormView[a]): View =
        autoFieldLabeled(fieldName, humanizeLabel(fieldName), fv)

    ///
    /// Like `autoField`, with an explicit human-readable `labelText`.
    ///
    pub def autoFieldLabeled(fieldName: String, labelText: String, fv: FormView[a]): View = {
        let FormView.FormView(r) = fv;
        match Map.get(fieldName, r#fieldMetas) {
            case None =>
                textField(fieldName, labelText, fv)
            case Some(FieldMeta.FieldMeta(m)) =>
                match extractEnumChoices(m#schema, m#constraints) {
                    case Some(choices) =>
                        let opts = List.map(c -> (c, c), choices);
                        selectField(fieldName, labelText, opts, fv)
                    case None =>
                        match unwrapNullable(m#schema) {
                            case Schema.Prim("boolean", _) =>
                                checkboxField(fieldName, labelText, fv)
                            case Schema.Prim("integer", _) =>
                                numberField(fieldName, labelText, fv)
                            case Schema.Prim("number", _) =>
                                inputField(fieldName, labelText, "number", Vector#{ View.stepAttr("any") }, fv)
                            case _ =>
                                if (hasEmailFormat(m#constraints, m#schema))
                                    emailField(fieldName, labelText, fv)
                                else if (isPasswordName(fieldName))
                                    passwordField(fieldName, labelText, fv)
                                else
                                    textField(fieldName, labelText, fv)
                        }
                }
        }
    }

    ///
    /// Renders `csrfInput(fv)` (when attached) followed by `autoField` for every declared
    /// field on `Codec[a]` in declaration order.
    ///
    pub def autoFields(fv: FormView[a]): View = {
        let FormView.FormView(r) = fv;
        let renderedFields = r#ordered |> List.map(fm -> {
            let FieldMeta.FieldMeta(m) = fm;
            autoField(m#name, fv)
        });
        View.frag(Vector#{
            csrfInput(fv),
            View.fragList(renderedFields)
        })
    }

    // =========================================================================
    // Internal Helpers
    // =========================================================================

    def wrapFieldGroup(
        fieldName: String,
        labelText: String,
        domId: String,
        control: View,
        fv: FormView[a]
    ): View = {
        let errs = errorsFor(fieldName, fv);
        let hasErr = not List.isEmpty(errs);
        View.div(Vector#{
            View.cls("weft-field"),
            View.clsIf(hasErr, "has-error"),
            View.label(Vector#{
                View.for_(domId),
                View.text(labelText)
            }),
            control,
            renderHelpAndErrors(fieldName, domId, errs, fv)
        })
    }

    def renderHelpAndErrors(
        fieldName: String,
        domId: String,
        errs: List[String],
        fv: FormView[a]
    ): View = {
        let FormView.FormView(r) = fv;
        let helpView = match Map.get(fieldName, r#fieldMetas) {
            case Some(FieldMeta.FieldMeta(m)) =>
                match m#description {
                    case Some(desc) if not String.isEmpty(desc) =>
                        View.small(Vector#{ View.cls("weft-help"), View.text(desc) })
                    case _ => View.empty()
                }
            case None => View.empty()
        };
        let errView = match errs {
            case Nil => View.empty()
            case msgs =>
                View.span(Vector#{
                    View.id("${domId}-error"),
                    View.cls("weft-error"),
                    View.role("alert"),
                    View.text(String.intercalate("; ", msgs))
                })
        };
        View.frag(Vector#{ helpView, errView })
    }

    def a11yErrorAttrs(fieldName: String, domId: String, fv: FormView[a]): View =
        if (hasError(fieldName, fv))
            View.frag(Vector#{
                View.cls("is-invalid"),
                View.aria("invalid", "true"),
                View.aria("describedby", "${domId}-error")
            })
        else
            View.empty()

    def isFieldRequired(fieldName: String, fv: FormView[a]): Bool = {
        let FormView.FormView(r) = fv;
        match Map.get(fieldName, r#fieldMetas) {
            case None => false
            case Some(FieldMeta.FieldMeta(m)) => m#required
        }
    }

    def codecConstraintAttrs(fieldName: String, fv: FormView[a]): View = {
        let FormView.FormView(r) = fv;
        match Map.get(fieldName, r#fieldMetas) {
            case None => View.empty()
            case Some(FieldMeta.FieldMeta(m)) =>
                let reqAttr = View.boolAttr("required", m#required);
                let cAttrs = m#constraints |> List.map(c -> match c {
                    case Constraint.NonEmpty     => if (m#required) View.minlength(1) else View.empty()
                    case Constraint.MinLength(n) => View.minlength(n)
                    case Constraint.MaxLength(n) => View.maxlength(n)
                    case Constraint.MinInt(n)    => View.minAttr("${n}")
                    case Constraint.MaxInt(n)    => View.maxAttr("${n}")
                    case Constraint.MinInt64(n)  => View.minAttr("${n}")
                    case Constraint.MaxInt64(n)  => View.maxAttr("${n}")
                    case _                       => View.empty()
                });
                View.frag(Vector#{ reqAttr, View.fragList(cAttrs) })
        }
    }

    def unwrapNullable(s: Schema): Schema = match s {
        case Schema.Nullable(inner)     => unwrapNullable(inner)
        case Schema.Annotated(inner, _) => unwrapNullable(inner)
        case other                      => other
    }

    def extractEnumChoices(s: Schema, cs: List[Constraint]): Option[List[String]] = {
        let fromConstraint = List.findMap(c -> match c {
            case Constraint.OneOf(vals) if not List.isEmpty(vals) => Some(vals)
            case _ => None
        }, cs);
        match fromConstraint {
            case Some(vals) => Some(vals)
            case None =>
                match unwrapNullable(s) {
                    case Schema.EnumValues(vals) if not List.isEmpty(vals) => Some(vals)
                    case _ => None
                }
        }
    }

    def hasEmailFormat(cs: List[Constraint], s: Schema): Bool = {
        let inConstraints = List.exists(c -> c == Constraint.Format("email"), cs);
        let inSchema = match unwrapNullable(s) {
            case Schema.Prim("string", Some("email")) => true
            case _                                    => false
        };
        inConstraints or inSchema
    }

    def isPasswordName(fieldName: String): Bool = {
        let lower = String.toLowerCase(fieldName);
        String.contains({substr = "password"}, lower) or String.contains({substr = "passwd"}, lower)
    }

    def humanizeLabel(raw: String): String = {
        let normalized = raw
            |> String.replace({src = "_"}, {dst = " "})
            |> String.replace({src = "-"}, {dst = " "});
        let words = splitCamelWords(normalized)
            |> String.splitOn({substr = " "})
            |> List.filter(w -> not String.isEmpty(w))
            |> List.map(capitalizeWord);
        if (List.isEmpty(words)) raw else String.intercalate(" ", words)
    }

    def splitCamelWords(s: String): String = region rc {
        let sb = StringBuilder.empty(rc);
        let len = String.length(s);
        def loop(i) =
            if (i >= len) ()
            else {
                let ch = String.charAt(i, s);
                if (i > 0 and Char.isUpperCase(ch) and Char.isLowerCase(String.charAt(i - 1, s))) {
                    StringBuilder.append(' ', sb);
                    StringBuilder.append(ch, sb)
                } else {
                    StringBuilder.append(ch, sb)
                };
                loop(i + 1)
            };
        loop(0);
        StringBuilder.toString(sb)
    }

    def capitalizeWord(w: String): String =
        if (String.isEmpty(w)) ""
        else {
            let first = Char.toUpperCase(String.charAt(0, w));
            let rest = String.sliceRight({start = 1}, w);
            "${first}${rest}"
        }

}
