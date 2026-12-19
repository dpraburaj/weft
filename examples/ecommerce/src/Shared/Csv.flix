pub mod Shared.Csv {

    ///
    /// Pure RFC 4180 CSV encoder & parser for catalog import/export and order accounting exports.
    ///

    pub def escapeCell(raw: String): String = {
        let needsQuote =
            String.contains({substr = ","}, raw) or
            String.contains({substr = "\""}, raw) or
            String.contains({substr = "\n"}, raw) or
            String.contains({substr = "\r"}, raw);
        if (needsQuote)
            "\"" + String.replace({src = "\""}, {dst = "\"\""}, raw) + "\""
        else
            raw
    }

    pub def encodeRow(cells: List[String]): String =
        String.intercalate(",", List.map(escapeCell, cells))

    pub def encodeTable(headers: List[String], rows: List[List[String]]): String =
        String.intercalate("\r\n", encodeRow(headers) :: List.map(encodeRow, rows)) + "\r\n"

    ///
    /// Parses RFC 4180 CSV text into rows of cell strings (handles quoted fields, embedded commas,
    /// escaped `""` quotes, and both CRLF and LF line endings).
    ///
    pub def parseCsv(input: String): List[List[String]] =
        parseCsvPure(input)

    def parseCsvPure(input: String): List[List[String]] = region rc {
        let len = String.length(input);
        let rows = MutList.empty(rc);
        let curRow = MutList.empty(rc);
        let sbRef = Ref.fresh(rc, StringBuilder.empty(rc));

        def finishCell(): Unit \ {Read[rc], Write[rc]} = {
            let cell = StringBuilder.toString(Ref.get(sbRef));
            MutList.push(cell, curRow);
            Ref.put(StringBuilder.empty(rc), sbRef)
        };

        def finishRow(): Unit \ {Read[rc], Write[rc]} = {
            finishCell();
            let rowList = MutList.toList(curRow);
            MutList.clear(curRow);
            // Skip completely blank trailing line
            match rowList {
                case "" :: Nil => ()
                case Nil       => ()
                case _         => MutList.push(rowList, rows)
            }
        };

        def loop(i: Int32, inQuotes: Bool): Unit \ {Read[rc], Write[rc]} = {
            if (i >= len) {
                if (MutList.length(curRow) > 0 or StringBuilder.length(Ref.get(sbRef)) > 0)
                    finishRow()
                else ()
            } else {
                let c = String.charAt(i, input);
                if (inQuotes) {
                    if (c == '"') {
                        if (i + 1 < len and String.charAt(i + 1, input) == '"') {
                            StringBuilder.append('"', Ref.get(sbRef));
                            loop(i + 2, true)
                        } else {
                            loop(i + 1, false)
                        }
                    } else {
                        StringBuilder.append(c, Ref.get(sbRef));
                        loop(i + 1, true)
                    }
                } else {
                    if (c == '"' and StringBuilder.length(Ref.get(sbRef)) == 0) {
                        loop(i + 1, true)
                    } else if (c == ',') {
                        finishCell();
                        loop(i + 1, false)
                    } else if (c == '\r') {
                        finishRow();
                        let nextI = if (i + 1 < len and String.charAt(i + 1, input) == '\n') i + 2 else i + 1;
                        loop(nextI, false)
                    } else if (c == '\n') {
                        finishRow();
                        loop(i + 1, false)
                    } else {
                        StringBuilder.append(c, Ref.get(sbRef));
                        loop(i + 1, false)
                    }
                }
            }
        };

        loop(0, false);
        MutList.toList(rows)
    }

    ///
    /// Parses CSV text with a header row into a list of lowercase-keyed `Map[String, String]` records.
    ///
    pub def parseWithHeaders(input: String): List[Map[String, String]] =
        match parseCsv(input) {
            case Nil => Nil
            case headerRow :: dataRows =>
                let headers = List.map(h -> String.toLowerCase(String.trim(h)), headerRow);
                List.map(row ->
                    List.foldLeft((acc, pair) -> {
                        let (k, v) = pair;
                        if (String.isEmpty(k)) acc else Map.insert(k, String.trim(v), acc)
                    }, Map.empty(), List.zip(headers, row))
                , dataRows)
        }

}
