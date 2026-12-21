pub mod Weft.IpAddr {

    ///
    /// Pure syntactic IPv4 / IPv6 / CIDR address matcher (zero DNS lookups).
    ///
    /// Supports exact IPv4, IPv6 (including `::` zero-compression, bracketed `[::1]`,
    /// zone IDs `%eth0`, and IPv4-mapped IPv6 `::ffff:a.b.c.d`), CIDR prefixes
    /// (e.g. `"10.0.0.0/8"`, `"172.16.0.0/12"`, `"fc00::/7"`), and `"*"`.
    ///
    pub def matchesRule(rule: String, ip: String): Bool = {
        let cleanRule = String.trim(rule);
        let cleanIp = stripZoneId(String.trim(ip));
        if (cleanRule == "*")
            true
        else if (String.isEmpty(cleanRule) or String.isEmpty(cleanIp))
            false
        else
            match String.indexOfLeft({substr = "/"}, cleanRule) {
                case Some(slashIdx) =>
                    let netStr = stripZoneId(String.trim(String.sliceLeft({end = slashIdx}, cleanRule)));
                    let prefixStr = String.trim(String.sliceRight({start = slashIdx + 1}, cleanRule));
                    match (parseIpBytes(netStr), parseIpBytes(cleanIp), Int32.fromString(prefixStr)) {
                        case (Some(netBytes), Some(ipBytes), Some(prefixLen)) =>
                            matchAlignedCidr(netBytes, ipBytes, prefixLen)
                        case _ => false
                    }
                case None =>
                    let netStr = stripZoneId(cleanRule);
                    match (parseIpBytes(netStr), parseIpBytes(cleanIp)) {
                        case (Some(a), Some(b)) => normalizeIpBytes(a) == normalizeIpBytes(b)
                        case _                  => netStr == cleanIp
                    }
            }
    }

    pub def matchesAnyRule(rules: List[String], ip: String): Bool =
        List.exists(r -> matchesRule(r, ip), rules)

    def stripZoneId(s: String): String =
        match String.indexOfLeft({substr = "%"}, s) {
            case Some(idx) => String.sliceLeft({end = idx}, s)
            case None      => s
        }

    def isIpv4Mapped(bs: Vector[Int8]): Bool =
        Vector.length(bs) == 16 and
        Vector.get(0, bs) == 0i8 and Vector.get(1, bs) == 0i8 and
        Vector.get(2, bs) == 0i8 and Vector.get(3, bs) == 0i8 and
        Vector.get(4, bs) == 0i8 and Vector.get(5, bs) == 0i8 and
        Vector.get(6, bs) == 0i8 and Vector.get(7, bs) == 0i8 and
        Vector.get(8, bs) == 0i8 and Vector.get(9, bs) == 0i8 and
        Vector.get(10, bs) == -1i8 and Vector.get(11, bs) == -1i8

    def normalizeIpBytes(bs: Vector[Int8]): Vector[Int8] =
        if (isIpv4Mapped(bs))
            Vector#{Vector.get(12, bs), Vector.get(13, bs), Vector.get(14, bs), Vector.get(15, bs)}
        else
            bs

    def matchPrefixBits(net: Vector[Int8], ip: Vector[Int8], prefixLen: Int32): Bool = {
        let len = Vector.length(net);
        let maxBits = len * 8;
        if (Vector.length(ip) != len or prefixLen < 0 or prefixLen > maxBits)
            false
        else {
            let fullBytes = prefixLen / 8;
            let remBits = Int32.modulo(prefixLen, 8);
            def checkBytes(i: Int32): Bool =
                if (i >= fullBytes) true
                else if (Vector.get(i, net) != Vector.get(i, ip)) false
                else checkBytes(i + 1);
            if (not checkBytes(0))
                false
            else if (remBits == 0)
                true
            else {
                let mask = Int32.bitwiseAnd(Int32.leftShift(255, 8 - remBits), 255);
                let nb = Int32.bitwiseAnd(Int8.toInt32(Vector.get(fullBytes, net)), mask);
                let ib = Int32.bitwiseAnd(Int8.toInt32(Vector.get(fullBytes, ip)), mask);
                nb == ib
            }
        }
    }

    def matchAlignedCidr(netRaw: Vector[Int8], ipRaw: Vector[Int8], prefixLen: Int32): Bool =
        if (Vector.length(netRaw) == 4) {
            // IPv4 rule (e.g. 10.0.0.0/8) matches IPv4 and IPv4-mapped IPv6 (::ffff:10.x.y.z)
            let ipNorm = normalizeIpBytes(ipRaw);
            matchPrefixBits(netRaw, ipNorm, prefixLen)
        } else if (Vector.length(netRaw) == 16) {
            if (Vector.length(ipRaw) == 16) {
                // IPv6 rule vs IPv6 address (including ::ffff:a.b.c.d): compare full 128-bit prefix
                matchPrefixBits(netRaw, ipRaw, prefixLen)
            } else if (Vector.length(ipRaw) == 4 and isIpv4Mapped(netRaw) and prefixLen >= 96 and prefixLen <= 128) {
                // IPv4-mapped IPv6 rule confined to ::ffff:0:0/96 (e.g. ::ffff:10.0.0.0/104) vs IPv4
                matchPrefixBits(normalizeIpBytes(netRaw), ipRaw, prefixLen - 96)
            } else {
                false
            }
        } else {
            false
        }

    def parseIpBytes(s: String): Option[Vector[Int8]] =
        if (String.contains({substr = ":"}, s)) parseIpv6Bytes(s)
        else parseIpv4Bytes(s)

    def parseIpv4Bytes(s: String): Option[Vector[Int8]] = {
        let parts = String.splitOn({substr = "."}, s);
        if (List.length(parts) != 4) None
        else match List.map(parseOctet, parts) {
            case Some(a) :: Some(b) :: Some(c) :: Some(d) :: Nil =>
                Some(Vector#{toSignedByte(a), toSignedByte(b), toSignedByte(c), toSignedByte(d)})
            case _ => None
        }
    }

    def parseOctet(seg: String): Option[Int32] =
        if (String.isEmpty(seg) or String.length(seg) > 3 or not isAllDigits(seg))
            None
        else match Int32.fromString(seg) {
            case Some(n) if n >= 0 and n <= 255 => Some(n)
            case _                              => None
        }

    def isAllDigits(s: String): Bool = {
        let len = String.length(s);
        def loop(i: Int32): Bool =
            if (i >= len) true
            else if (Char.isAsciiDigit(String.charAt(i, s))) loop(i + 1)
            else false;
        len > 0 and loop(0)
    }

    def parseIpv6Bytes(raw: String): Option[Vector[Int8]] = {
        let s = if (String.startsWith({prefix = "["}, raw) and String.endsWith({suffix = "]"}, raw))
            String.slice({start = 1}, {end = String.length(raw) - 1}, raw)
        else raw;
        match String.splitOn({substr = "::"}, s) {
            case single :: Nil =>
                parseIpv6Groups(single) |> Option.flatMap(gs ->
                    if (List.length(gs) == 8) Some(groupsToBytes(gs)) else None
                )
            case leftStr :: rightStr :: Nil =>
                let leftOpt = if (String.isEmpty(leftStr)) Some(Nil) else parseIpv6Groups(leftStr);
                let rightOpt = if (String.isEmpty(rightStr)) Some(Nil) else parseIpv6Groups(rightStr);
                match (leftOpt, rightOpt) {
                    case (Some(ls), Some(rs)) =>
                        let missing = 8 - (List.length(ls) + List.length(rs));
                        if (missing < 1) None
                        else Some(groupsToBytes(List.append(ls, List.append(List.repeat(missing, 0), rs))))
                    case _ => None
                }
            case _ => None
        }
    }

    def parseIpv6Groups(part: String): Option[List[Int32]] = {
        let segs = String.splitOn({substr = ":"}, part);
        def loop(xs: List[String], acc: List[Int32]): Option[List[Int32]] = match xs {
            case Nil => Some(List.reverse(acc))
            case seg :: Nil if String.contains({substr = "."}, seg) =>
                match parseIpv4Bytes(seg) {
                    case None => None
                    case Some(v4) =>
                        let hi = Int32.bitwiseOr(
                            Int32.leftShift(unsignedByte(Vector.get(0, v4)), 8),
                            unsignedByte(Vector.get(1, v4))
                        );
                        let lo = Int32.bitwiseOr(
                            Int32.leftShift(unsignedByte(Vector.get(2, v4)), 8),
                            unsignedByte(Vector.get(3, v4))
                        );
                        Some(List.reverse(lo :: hi :: acc))
                }
            case seg :: rest =>
                match parseHexGroup(seg) {
                    case Some(g) => loop(rest, g :: acc)
                    case None    => None
                }
        };
        loop(segs, Nil)
    }

    def parseHexGroup(seg: String): Option[Int32] = {
        let len = String.length(seg);
        if (len < 1 or len > 4) None
        else {
            def loop(i: Int32, acc: Int32): Option[Int32] =
                if (i >= len) Some(acc)
                else match hexVal(String.charAt(i, seg)) {
                    case Some(v) => loop(i + 1, acc * 16 + v)
                    case None    => None
                };
            loop(0, 0)
        }
    }

    def hexVal(c: Char): Option[Int32] = {
        let cp = Char.toBmpCodePoint(c);
        if (cp >= 48 and cp <= 57) Some(cp - 48)
        else if (cp >= 97 and cp <= 102) Some(10 + cp - 97)
        else if (cp >= 65 and cp <= 70) Some(10 + cp - 65)
        else None
    }

    def groupsToBytes(gs: List[Int32]): Vector[Int8] = region rc {
        let arr = Array.repeat(rc, 16, 0i8);
        def loop(i: Int32, xs: List[Int32]): Unit \ Write[rc] = match xs {
            case Nil => ()
            case g :: rest =>
                Array.put(toSignedByte(Int32.logicalRightShift({ dist = 8 }, g)), i * 2, arr);
                Array.put(toSignedByte(Int32.bitwiseAnd(g, 255)), i * 2 + 1, arr);
                loop(i + 1, rest)
        };
        loop(0, gs);
        Array.toVector(arr)
    }

    def unsignedByte(b: Int8): Int32 =
        Int32.bitwiseAnd(Int8.toInt32(b), 255)

    def toSignedByte(n: Int32): Int8 =
        if (n >= 128) Int32.clampToInt8(min = -128i8, max = 127i8, n - 256)
        else Int32.clampToInt8(min = -128i8, max = 127i8, n)

}
