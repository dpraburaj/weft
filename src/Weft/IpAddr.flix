pub mod Weft.IpAddr {
    use Net.{IpAddr => StdIpAddr}
    use Net.Ipv4Addr
    use Util.Codec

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

    def parseIpBytes(raw: String): Option[Vector[Int8]] = {
        let s = if (String.startsWith({prefix = "["}, raw) and String.endsWith({suffix = "]"}, raw))
            String.slice({start = 1}, {end = String.length(raw) - 1}, raw)
        else raw;
        let normalized = expandEmbeddedIpv4(s);
        normalized |> Option.flatMap(addrStr ->
            StdIpAddr.fromString(addrStr) |> Option.map(StdIpAddr.toBytes)
        )
    }

    ///
    /// Converts a trailing dotted-quad IPv4 suffix inside an IPv6 literal (e.g. `::ffff:10.0.0.1`)
    /// into two standard hex groups so `Net.IpAddr.fromString` can parse it uniformly.
    ///
    def expandEmbeddedIpv4(s: String): Option[String] =
        if (String.contains({substr = ":"}, s) and String.contains({substr = "."}, s)) {
            match String.indexOfRight({substr = ":"}, s) {
                case None => None
                case Some(lastColon) =>
                    let prefix = String.sliceLeft({end = lastColon + 1}, s);
                    let tail = String.sliceRight({start = lastColon + 1}, s);
                    Ipv4Addr.fromString(tail) |> Option.map(v4 -> {
                        let bs = StdIpAddr.toBytes(StdIpAddr.V4(v4));
                        let hex = Codec.encodeHex(bs);
                        let hi = String.slice({start = 0}, {end = 4}, hex);
                        let lo = String.slice({start = 4}, {end = 8}, hex);
                        "${prefix}${hi}:${lo}"
                    })
            }
        } else {
            Some(s)
        }

}
