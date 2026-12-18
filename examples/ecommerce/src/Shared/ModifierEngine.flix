pub mod Shared.ModifierEngine {
    use Shared.Domain.CartLine
    use Shared.Money

    ///
    /// Enterprise Commerce Customizable Options / POS-style Modifier Groups & Scoped Cart Price Rules
    /// (BOGO, Buy X Get Y, Category %, SKU Fixed).
    ///

    pub type alias ModifierGroup = {
        id            = Int64,
        productId     = Int64,
        name          = String,
        selectionType = String, // "single" | "multi"
        required      = Bool,
        minSelect     = Int32,
        maxSelect     = Int32,
        position      = Int32
    }

    pub type alias ModifierOption = {
        id              = Int64,
        groupId         = Int64,
        name            = String,
        skuSuffix       = String,
        priceDeltaCents = Int64,
        isDefault       = Bool,
        position        = Int32
    }

    pub type alias CartPriceRule = {
        id             = Int64,
        name           = String,
        ruleKind       = String,         // "bogo" | "buy_x_get_y" | "category_pct" | "sku_fixed"
        targetCategory = Option[String],
        targetSku      = Option[String],
        buyQty         = Int32,
        getQty         = Int32,
        discountPct    = Int32,
        discountCents  = Int64,
        active         = Bool,
        priority       = Int32
    }

    ///
    /// Validates selected `optionIds` against a product's Modifier Groups (`required`,
    /// `single` vs `multi`, `minSelect`, `maxSelect`).
    ///
    /// On success returns `Ok((canonicalSignature, humanSummary, totalDeltaCents))`.
    ///
    pub def validateAndPriceModifiers(
        groupsWithOpts: List[(ModifierGroup, List[ModifierOption])],
        selectedOptionIds: List[Int64],
        currencySymbol: String
    ): Result[String, (String, String, Int64)] = {
        let dedupSelected = List.foldLeft((acc, id) ->
            if (List.memberOf(id, acc)) acc else id :: acc
        , Nil, selectedOptionIds);

        def checkGroups(
            rem: List[(ModifierGroup, List[ModifierOption])],
            accIds: List[Int64],
            accParts: List[String],
            accDelta: Int64
        ): Result[String, (String, String, Int64)] =
            match rem {
                case Nil =>
                    let sortedIds = List.sort(accIds);
                    let sig = List.map(i -> "${i}", sortedIds) |> String.intercalate(",");
                    let summary = String.intercalate("; ", List.reverse(accParts));
                    Ok((sig, summary, accDelta))
                case (grp, opts) :: rest =>
                    let chosen = List.filter(o -> List.memberOf(o#id, dedupSelected), opts);
                    let cnt = List.length(chosen);
                    let effMin = if (grp#required) Int32.max(1, grp#minSelect) else Int32.max(0, grp#minSelect);
                    let effMax = if (grp#selectionType == "single") 1
                                 else if (grp#maxSelect > 0) grp#maxSelect
                                 else 99;
                    if (cnt < effMin)
                        Err("Modifier group '${grp#name}' requires at least ${effMin} selection(s)")
                    else if (cnt > effMax)
                        Err("Modifier group '${grp#name}' allows at most ${effMax} selection(s)")
                    else if (cnt == 0)
                        checkGroups(rest, accIds, accParts, accDelta)
                    else {
                        let optLabels = List.map(o ->
                            if (o#priceDeltaCents > 0i64)
                                "${o#name} (+${Money.formatCentsIn(currencySymbol, o#priceDeltaCents)})"
                            else o#name
                        , chosen);
                        let part = "${grp#name}: ${String.intercalate(", ", optLabels)}";
                        let deltaSum = List.foldLeft((s, o) -> s + o#priceDeltaCents, 0i64, chosen);
                        let ids = List.map(o -> o#id, chosen);
                        checkGroups(rest, List.append(accIds, ids), part :: accParts, accDelta + deltaSum)
                    }
            };
        checkGroups(groupsWithOpts, Nil, Nil, 0i64)
    }

    ///
    /// Evaluates active Commerce Cart Price Rules (`bogo`, `buy_x_get_y`, `category_pct`, `sku_fixed`)
    /// across cart lines and returns `(totalDiscountCents, bestLabelOpt)`.
    ///
    pub def computeCartPriceRulesDiscount(
        lines: List[CartLine],
        categoryOfProduct: Int64 -> String \ ef,
        rules: List[CartPriceRule]
    ): (Int64, Option[String]) \ ef = {
        let activeRules = rules
            |> List.filter(r -> r#active)
            |> List.sortWith((a, b) -> a#priority <=> b#priority);
        let taggedLines = List.map(l -> (l, String.toLowerCase(String.trim(categoryOfProduct(l#productId)))), lines);
        List.foldLeft((acc, rule) -> {
            let (accDisc, accLbl) = acc;
            let ruleDisc = evaluateSingleCartRule(taggedLines, rule);
            if (ruleDisc > 0i64) {
                let nextLbl = match accLbl {
                    case None    => Some(rule#name)
                    case Some(l) => Some("${l} + ${rule#name}")
                };
                (accDisc + ruleDisc, nextLbl)
            } else acc
        }, (0i64, None), activeRules)
    }

    def evaluateSingleCartRule(
        taggedLines: List[(CartLine, String)],
        rule: CartPriceRule
    ): Int64 = {
        let matching = List.filter(pair -> {
            let (line, cat) = pair;
            let catOk = match rule#targetCategory {
                case None    => true
                case Some(c) => String.toLowerCase(String.trim(c)) == cat
            };
            let skuOk = match rule#targetSku {
                case None    => true
                case Some(s) => String.toUpperCase(String.trim(s)) == String.toUpperCase(String.trim(line#sku))
            };
            catOk and skuOk
        }, taggedLines);
        if (List.isEmpty(matching)) 0i64
        else match rule#ruleKind {
            case "bogo" =>
                // Buy 1 Get 1 at discountPct% off (default 100% = free)
                let pct = Int32.toInt64(Int32.min(100, Int32.max(1, rule#discountPct)));
                List.foldLeft((sum, pair) -> {
                    let (line, _) = pair;
                    let freeUnits = Int32.toInt64(line#quantity / 2);
                    sum + ((freeUnits * line#unitCents * pct) / 100i64)
                }, 0i64, matching)
            case "buy_x_get_y" =>
                let buyQ = Int32.max(1, rule#buyQty);
                let getQ = Int32.max(1, rule#getQty);
                let groupSize = buyQ + getQ;
                let pct = Int32.toInt64(Int32.min(100, Int32.max(1, rule#discountPct)));
                List.foldLeft((sum, pair) -> {
                    let (line, _) = pair;
                    let bundles = line#quantity / groupSize;
                    let discUnits = Int32.toInt64(bundles * getQ);
                    sum + ((discUnits * line#unitCents * pct) / 100i64)
                }, 0i64, matching)
            case "category_pct" =>
                let pct = Int32.toInt64(Int32.min(95, Int32.max(0, rule#discountPct)));
                List.foldLeft((sum, pair) -> {
                    let (line, _) = pair;
                    sum + ((line#lineTotalCents * pct) / 100i64)
                }, 0i64, matching)
            case "sku_fixed" =>
                let perUnit = Int64.max(0i64, rule#discountCents);
                List.foldLeft((sum, pair) -> {
                    let (line, _) = pair;
                    sum + Int64.min(line#lineTotalCents, perUnit * Int32.toInt64(line#quantity))
                }, 0i64, matching)
            case _ => 0i64
        }
    }

    pub def defaultModifierSeed(): (List[ModifierGroup], List[ModifierOption]) = {
        let groups: List[ModifierGroup] =
            { id = 1i64, productId = 1i64, name = "Connector & Cable Option", selectionType = "single", required = false, minSelect = 0, maxSelect = 1, position = 1 } ::
            { id = 2i64, productId = 1i64, name = "Protection & Desk Add-Ons", selectionType = "multi", required = false, minSelect = 0, maxSelect = 2, position = 2 } ::
            { id = 3i64, productId = 12i64, name = "Select Primary Audio Module", selectionType = "single", required = true, minSelect = 1, maxSelect = 1, position = 1 } ::
            { id = 4i64, productId = 12i64, name = "Bundle Add-On Modules", selectionType = "multi", required = false, minSelect = 0, maxSelect = 2, position = 2 } ::
            Nil;
        let opts: List[ModifierOption] =
            { id = 1i64, groupId = 1i64, name = "Standard USB-C", skuSuffix = "USBC", priceDeltaCents = 0i64, isDefault = true, position = 1 } ::
            { id = 2i64, groupId = 1i64, name = "USB-C + Lightning Adapter", skuSuffix = "LTG", priceDeltaCents = 0i64, isDefault = false, position = 2 } ::
            { id = 3i64, groupId = 1i64, name = "Balanced 4.4mm Pentaconn", skuSuffix = "BAL", priceDeltaCents = 100i64, isDefault = false, position = 3 } ::
            { id = 4i64, groupId = 2i64, name = "Hardshell Travel Case", skuSuffix = "CASE", priceDeltaCents = 400i64, isDefault = false, position = 1 } ::
            { id = 5i64, groupId = 2i64, name = "2-Year Extended Warranty", skuSuffix = "WARR", priceDeltaCents = 150i64, isDefault = false, position = 2 } ::
            { id = 6i64, groupId = 2i64, name = "Braided Magnetic Cable", skuSuffix = "MAG", priceDeltaCents = 600i64, isDefault = false, position = 3 } ::
            { id = 7i64, groupId = 3i64, name = "Pulse USB-C DAC Amp", skuSuffix = "DAC", priceDeltaCents = 0i64, isDefault = true, position = 1 } ::
            { id = 8i64, groupId = 3i64, name = "Nova Studio In-Ear Monitors", skuSuffix = "IEM", priceDeltaCents = 200i64, isDefault = false, position = 2 } ::
            { id = 9i64, groupId = 4i64, name = "Add OLED USB-C Power Meter", skuSuffix = "PWR", priceDeltaCents = 5500i64, isDefault = false, position = 1 } ::
            { id = 10i64, groupId = 4i64, name = "Add Braided USB4 Cable", skuSuffix = "USB4", priceDeltaCents = 700i64, isDefault = false, position = 2 } ::
            Nil;
        (groups, opts)
    }

    pub def defaultCartPriceRules(): List[CartPriceRule] =
        {
            id = 1i64, name = "Buy 2 Get 1 Free Accessories", ruleKind = "buy_x_get_y",
            targetCategory = Some("accessories"), targetSku = None,
            buyQty = 2, getQty = 1, discountPct = 100, discountCents = 0i64,
            active = true, priority = 10
        } ::
        Nil
}
