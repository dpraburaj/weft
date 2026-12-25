pub mod Weft.Codec.Gen {
    use Util.Json
    use Util.Json.Json.{JArray, JObject}
    use Util.Json.ToJson
    use Weft.Codec
    use Weft.Codec.Constraint

    ///
    /// Deterministic SplitMix64 PRNG, constraint-aware value generators,
    /// generative sampling, and negative boundary example synthesis for `Weft.Codec`.
    ///

    // --- Generative Sampling & Example Introspection ---

    ///
    /// Deterministically generates a valid domain value satisfying `codec` from `seed`.
    ///
    pub def generate(seed: Int64, codec: Codec[a]): a = {
        let Codec.Codec(c) = codec;
        (c#generate)(seed)
    }

    ///
    /// Deterministically generates a valid `Json` payload satisfying `codec` from `seed`.
    ///
    pub def generateJson(seed: Int64, codec: Codec[a]): Json =
        Codec.encode(codec, generate(seed, codec))

    ///
    /// Deterministically generates `count` diverse valid domain values from `seed`.
    ///
    pub def samples(seed: Int64, count: Int32, codec: Codec[a]): List[a] =
        if (count <= 0) Nil
        else List.range(0, count) |> List.map(i -> generate(mixSeed(seed, Int32.toInt64(i + 1)), codec))

    ///
    /// Deterministically generates `count` diverse valid `Json` payloads from `seed`.
    ///
    pub def sampleJsons(seed: Int64, count: Int32, codec: Codec[a]): List[Json] =
        List.map(Codec.encode(codec), samples(seed, count, codec))

    ///
    /// Returns the canonical valid `Json` example declared or derived for `codec`.
    ///
    pub def example(codec: Codec[a]): Json =
        let Codec.Codec(c) = codec;
        c#example

    ///
    /// Returns the list of `(reason, invalidJson)` negative boundary payloads for `codec`.
    ///
    pub def invalidExamples(codec: Codec[a]): List[(String, Json)] =
        let Codec.Codec(c) = codec;
        c#invalidExamples

    // --- Deterministic SplitMix64 PRNG ---

    ///
    /// Deterministically mixes `seed` and `salt` via a SplitMix64 finalizer.
    ///
    pub def mixSeed(seed: Int64, salt: Int64): Int64 = {
        let s = seed + (salt * -7046029254386353131i64) + -7046029254386353131i64;
        let z1 = Int64.bitwiseXor(s, Int64.logicalRightShift({ dist = 30 }, s)) * -4658895280553007687i64;
        let z2 = Int64.bitwiseXor(z1, Int64.logicalRightShift({ dist = 27 }, z1)) * -7723592293110705685i64;
        Int64.bitwiseXor(z2, Int64.logicalRightShift({ dist = 31 }, z2))
    }

    ///
    /// Deterministic uniform index in `[0, bound - 1]` for `bound > 0`.
    ///
    pub def randIndex(seed: Int64, bound: Int32): Int32 =
        if (bound <= 1) 0
        else {
            let positive = Int64.logicalRightShift({ dist = 33 }, mixSeed(seed, 1i64));
            let m = Int64.modulo(positive, Int32.toInt64(bound));
            Option.getWithDefault(0, Int64.tryToInt32(m))
        }

    // --- Primitive & Combinator Generators ---

    pub def genDateTime(seed: Int64): String = {
        let day = 1 + randIndex(mixSeed(seed, 1i64), 28);
        let hour = 10 + randIndex(mixSeed(seed, 2i64), 13);
        let dayStr = if (day < 10) "0${day}" else "${day}";
        "2026-03-${dayStr}T${hour}:15:00Z"
    }

    pub def genFloat64(seed: Int64): Float64 = {
        let whole = randIndex(seed, 1000);
        Int32.toFloat64(whole) / 10.0f64
    }

    pub def genBool(seed: Int64): Bool =
        randIndex(seed, 2) == 0

    pub def genJson(seed: Int64): Json =
        JObject(Map#{"seed" => ToJson.toJson(randIndex(seed, 1000))})

    pub def genOneOf(seed: Int64, allowedVec: Vector[String]): String = {
        let count = Vector.length(allowedVec);
        if (count <= 0) ""
        else Vector.get(randIndex(seed, count), allowedVec)
    }

    pub def genList(seed: Int64, genItem: Int64 -> a): List[a] = {
        let len = randIndex(seed, 4);
        List.range(0, len) |> List.map(i -> genItem(mixSeed(seed, Int32.toInt64(i + 1))))
    }

    pub def genNullable(seed: Int64, genInner: Int64 -> a): Option[a] =
        if (randIndex(seed, 4) == 0) None
        else Some(genInner(mixSeed(seed, 17i64)))

    pub def genOptionalField(seed: Int64, genInner: Int64 -> a): Option[a] =
        if (randIndex(seed, 3) == 0) None
        else Some(genInner(mixSeed(seed, 97i64)))

    pub def genRefined(seed: Int64, pred: a -> Bool, genInner: Int64 -> a): a = {
        def findValid(attempt: Int32): a = {
            let candidate = genInner(mixSeed(seed, Int32.toInt64(attempt)));
            if (pred(candidate) or attempt >= 32) candidate
            else findValid(attempt + 1)
        };
        findValid(0)
    }

    pub def genNonEmptyList(seed: Int64, codec: Codec[List[a]]): List[a] = {
        let Codec.Codec(c) = codec;
        def findNonEmpty(attempt: Int32): List[a] = {
            let xs = (c#generate)(mixSeed(seed, Int32.toInt64(attempt)));
            if (not List.isEmpty(xs)) xs
            else if (attempt >= 16)
                match Codec.decode(codec, c#example) {
                    case Ok(exList) => exList
                    case Err(_)     => xs
                }
            else findNonEmpty(attempt + 1)
        };
        findNonEmpty(0)
    }

    // --- Constraint-Aware Generators ---

    pub def genInt32ForConstraints(seed: Int64, cs: List[Constraint]): Int32 = {
        let (minOpt, maxOpt) = List.foldLeft((acc, c) -> {
            let (lo, hi) = acc;
            match c {
                case Constraint.MinInt(m) => (Some(match lo { case Some(prev) => Int32.max(prev, m) case None => m }), hi)
                case Constraint.MaxInt(m) => (lo, Some(match hi { case Some(prev) => Int32.min(prev, m) case None => m }))
                case _                    => acc
            }
        }, (None, None), cs);
        let loDefault = match maxOpt {
            case Some(mx) if mx < -500 =>
                if (mx > Int32.minValue() + 1000) mx - 1000 else Int32.minValue()
            case _ => -500
        };
        let lo = Option.getWithDefault(loDefault, minOpt);
        let hiDefault = if (lo > 1000) (if (lo <= Int32.maxValue() - 1000) lo + 1000 else Int32.maxValue()) else 1000;
        let hi = Int32.max(lo, Option.getWithDefault(hiDefault, maxOpt));
        if (lo == hi) lo
        else {
            let pick = randIndex(seed, 8);
            if (pick == 0) lo
            else if (pick == 1) hi
            else {
                let span64 = Int32.toInt64(hi) - Int32.toInt64(lo) + 1i64;
                let cappedSpan = if (span64 <= 0i64 or span64 > 100000i64) 100000i64 else span64;
                let offset = Int64.modulo(Int64.logicalRightShift({ dist = 17 }, mixSeed(seed, 3i64)), cappedSpan);
                lo + Option.getWithDefault(0, Int64.tryToInt32(offset))
            }
        }
    }

    pub def genInt64ForConstraints(seed: Int64, cs: List[Constraint]): Int64 = {
        let (minOpt, maxOpt) = List.foldLeft((acc, c) -> {
            let (lo, hi) = acc;
            match c {
                case Constraint.MinInt64(m) => (Some(match lo { case Some(prev) => Int64.max(prev, m) case None => m }), hi)
                case Constraint.MaxInt64(m) => (lo, Some(match hi { case Some(prev) => Int64.min(prev, m) case None => m }))
                case _                      => acc
            }
        }, (None, None), cs);
        let loDefault = match maxOpt {
            case Some(mx) if mx < -5000i64 =>
                if (mx > Int64.minValue() + 50000i64) mx - 50000i64 else Int64.minValue()
            case _ => -5000i64
        };
        let lo = Option.getWithDefault(loDefault, minOpt);
        let hiDefault = if (lo > 50000i64) (if (lo <= Int64.maxValue() - 50000i64) lo + 50000i64 else Int64.maxValue()) else 50000i64;
        let hi = Int64.max(lo, Option.getWithDefault(hiDefault, maxOpt));
        if (lo == hi) lo
        else {
            let pick = randIndex(seed, 8);
            if (pick == 0) lo
            else if (pick == 1) hi
            else {
                let span = hi - lo + 1i64;
                let capped = if (span <= 0i64 or span > 1000000i64) 1000000i64 else span;
                let offset = Int64.modulo(Int64.logicalRightShift({ dist = 17 }, mixSeed(seed, 5i64)), capped);
                lo + offset
            }
        }
    }

    pub def genStringForConstraints(seed: Int64, cs: List[Constraint]): String = {
        let isNonEmpty = List.exists(c -> c == Constraint.NonEmpty, cs);
        let minOpt = List.foldLeft((acc, c) -> match c {
            case Constraint.MinLength(m) => Some(match acc { case Some(p) => Int32.max(p, m) case None => m })
            case _                       => acc
        }, None, cs);
        let maxOpt = List.foldLeft((acc, c) -> match c {
            case Constraint.MaxLength(m) => Some(match acc { case Some(p) => Int32.min(p, m) case None => m })
            case _                       => acc
        }, None, cs);
        let fmtOpt = List.foldLeft((acc, c) -> match c {
            case Constraint.Format(f) => Some(f)
            case _                    => acc
        }, None, cs);

        match fmtOpt {
            case Some("email") =>
                let names = Vector#{"ada", "grace", "alan", "barbara", "robin", "dana"};
                let domains = Vector#{"example.com", "weft.dev", "acme.org", "mail.test"};
                let u = Vector.get(randIndex(seed, Vector.length(names)), names);
                let n = 1 + randIndex(mixSeed(seed, 2i64), 999);
                let d = Vector.get(randIndex(mixSeed(seed, 3i64), Vector.length(domains)), domains);
                "${u}${n}@${d}"
            case Some("uri") =>
                let hosts = Vector#{"example.com", "weft.dev", "docs.flix.dev", "api.acme.org"};
                let h = Vector.get(randIndex(seed, Vector.length(hosts)), hosts);
                let slug = genAlphaNum(mixSeed(seed, 7i64), 6);
                "https://${h}/${slug}"
            case Some("uuid") =>
                genUuid(seed)
            case _ =>
                let baseMin = match minOpt {
                    case Some(m) => Int32.max(if (isNonEmpty) 1 else 0, m)
                    case None    =>
                        if (isNonEmpty) {
                            match maxOpt {
                                case Some(mx) => Int32.max(0, Int32.min(4, mx))
                                case None     => 4
                            }
                        } else 0
                };
                let defaultMax = Int32.max(baseMin, Int32.min(24, baseMin + 16));
                let effMax = match maxOpt {
                    case Some(mx) => Int32.max(baseMin, mx)
                    case None     => defaultMax
                };
                let span = Int32.min(24, effMax - baseMin) + 1;
                let targetLen = baseMin + randIndex(seed, span);
                if (targetLen <= 0) ""
                else genAlphaNum(mixSeed(seed, 11i64), targetLen)
        }
    }

    pub def genAlphaNum(seed: Int64, len: Int32): String = region rc {
        let alphabet = Vector#{
            'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm',
            'n', 'o', 'p', 'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z',
            '0', '1', '2', '3', '4', '5', '6', '7', '8', '9'
        };
        let nChars = Vector.length(alphabet);
        let sb = StringBuilder.empty(rc);
        List.forEach(i -> {
            let idx = if (i == 0) randIndex(mixSeed(seed, 1i64), 26)
                      else randIndex(mixSeed(seed, Int32.toInt64(i + 1)), nChars);
            StringBuilder.append(Vector.get(idx, alphabet), sb)
        }, List.range(0, len));
        StringBuilder.toString(sb)
    }

    pub def genHex(seed: Int64, len: Int32): String = region rc {
        let hex = Vector#{'0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f'};
        let sb = StringBuilder.empty(rc);
        List.forEach(i -> {
            let idx = randIndex(mixSeed(seed, Int32.toInt64(i + 1)), 16);
            StringBuilder.append(Vector.get(idx, hex), sb)
        }, List.range(0, len));
        StringBuilder.toString(sb)
    }

    pub def genUuid(seed: Int64): String = {
        let p1 = genHex(mixSeed(seed, 1i64), 8);
        let p2 = genHex(mixSeed(seed, 2i64), 4);
        let p3 = "4" + genHex(mixSeed(seed, 3i64), 3);
        let p4 = "a" + genHex(mixSeed(seed, 4i64), 3);
        let p5 = genHex(mixSeed(seed, 5i64), 12);
        "${p1}-${p2}-${p3}-${p4}-${p5}"
    }

    // --- Invalid Example Synthesis ---

    ///
    /// Synthesizes negative boundary JSON payloads for an object codec:
    /// a non-object root payload, a missing-field payload for each required field,
    /// and each field's invalid boundary values spliced into `baseExample`.
    ///
    pub def synthesizeObjectInvalids(
        baseExample: List[(String, Json)],
        fieldInvalids: List[(String, Bool, List[(String, Json)])]
    ): List[(String, Json)] = {
        let baseMap = List.toMap(baseExample);
        let invalidObjs = List.flatMap(match (fname, isReq, badVals) -> {
            let missingCase = if (isReq)
                ("missing required field '${fname}'", JObject(Map.remove(fname, baseMap))) :: Nil
            else
                Nil;
            let badFieldCases = List.map(match (reason, badJ) ->
                ("field '${fname}': ${reason}", JObject(Map.insert(fname, badJ, baseMap))),
                badVals
            );
            List.append(missingCase, badFieldCases)
        }, fieldInvalids);
        ("expected object, got array", JArray(Vector.empty())) :: invalidObjs
    }

}
