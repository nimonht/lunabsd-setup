#!/usr/bin/env python3
"""lib/wifi-countries.py - write lib/wifi-countries.txt: for each country, the
FreeBSD Wi-Fi regulatory domain (regdomain.xml) to use with it.

FreeBSD's own table (regdomain.xml) is old in places: it gives a country
"APAC2", which has 2.4 GHz channels 1-11 only, while the country allows 1-13
(and a real laptop's networks sat on channel 13). Linux's database
(wireless-regdb, db.txt) is kept up to date. For every country both know,
this picks the FreeBSD domain that:
  - allows no channel the country does not allow (every 20 MHz channel of the
    domain lies inside one of the country's frequency rules),
  - only listens (PASSIVE) on channels where the country requires it (DFS
    radar channels, NO-IR), in every mode it has (802.11b/g/a/n/ac) and at
    every width (a 40, 80 or 160 MHz channel needs the country to allow
    that width there), and
  - of those, offers the most channels (a channel where it may transmit
    counts twice, one where it only listens once).
Domains bound to one country (FCC: US, JAPAN: JP, ETSI3: RO, KOREA: KR)
are only used for that country, as ifconfig requires. Ties go to the
country's own FreeBSD domain.

usage: python3 lib/wifi-countries.py db.txt regdomain.xml [SOURCES] > lib/wifi-countries.txt
  SOURCES        one line naming the versions used (written into the header)
  db.txt         https://git.kernel.org/pub/scm/linux/kernel/git/wens/wireless-regdb.git/plain/db.txt
  regdomain.xml  FreeBSD's lib/lib80211/regdomain.xml (/etc/regdomain.xml)
"""
import math
import re
import sys
import xml.etree.ElementTree as ET

# Domains for special hardware or licensed bands, and FreeBSD's debug one.
SKIP = {"debug", "sr9", "xr9", "gz901", "xc900m"}
# The 20 MHz channels Wi-Fi cards use: 2.4 GHz 1-14, 5 GHz 36-64, 100-144, 149-177.
STANDARD = set(range(1, 15)) | set(range(36, 65, 4)) | set(range(100, 145, 4)) | set(range(149, 178, 4))


def parse_regdb(path):
    """country -> list of rules (start MHz, end MHz, max bandwidth, flags)"""
    rules, cur = {}, None
    for line in open(path, encoding="utf-8"):
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        m = re.match(r"country (\w\w):", line)
        if m:
            cur = m.group(1)
            rules[cur] = []
            continue
        m = re.match(r"\(\s*([\d.]+)\s*-\s*([\d.]+)\s*@\s*([\d.]+)\s*\)\s*,\s*\(([^)]*)\)\s*(.*)", line)
        if m and cur:
            flags = {f.strip().upper() for f in m.group(5).split(",") if f.strip()}
            rules[cur].append((float(m.group(1)), float(m.group(2)), float(m.group(3)), flags, dbm(m.group(4))))
    return rules


def dbm(power):
    """'20' (dBm), '100 mW' or '100mW' -> dBm"""
    p = power.strip().lower()
    if p.endswith("mw"):
        return 10 * math.log10(float(p[:-2]))
    return float(p)


def rule_at(rules, center):
    """the country's rule holding the 20 MHz channel at center, or None"""
    for r in rules:
        if r[0] <= center - 10 and center + 10 <= r[1]:
            return r
    return None


def parse_regdomain(path):
    """(domains, countries): domain id -> {"name", "defcc", "chans": {center:
    passive?}}; country iso -> domain id."""
    root = ET.parse(path).getroot()
    fb = {}
    for f in root.iter("freqband"):
        if f.get("id") is None:
            continue
        fb[f.get("id")] = (int(f.findtext("freqstart")), int(f.findtext("freqend")),
                           int(f.findtext("chansep") or 5), int(f.findtext("chanwidth") or 20))
    domains = {}
    for rd in root.iter("rd"):
        rid = rd.get("id")
        if rid is None or rid in SKIP:
            continue
        defcc = rd.find("defcc")
        bands, chans = [], {}
        for nb in rd.findall("netband"):
            for band in nb.findall("band"):
                ref = band.find("freqband").get("ref")
                lo, hi, sep, width = fb[ref]
                passive = any(e.text and e.text.strip() == "IEEE80211_CHAN_PASSIVE" for e in band.findall("flags"))
                power = float(band.findtext("maxpower") or 0)
                bands.append((lo, hi, sep, max(width, 20), passive, power))
                if nb.get("mode") in ("11g", "11a") and width == 20:
                    for c in range(lo, hi + 1, sep):
                        # a channel listed twice keeps the stricter rule
                        chans[c] = chans.get(c, False) or passive
        domains[rid] = {"name": rd.findtext("name"), "defcc": defcc.get("ref") if defcc is not None else None,
                        "bands": bands, "chans": chans}
    countries = {}
    for c in root.iter("country"):
        if c.get("id") and c.find("rd") is not None:
            countries[c.get("id")] = c.find("rd").get("ref")
    return domains, countries


def stock_power(rules, bands, rule):
    """the most power stock FreeBSD (the country's own domain) already uses
    on any channel inside one of the country's rules"""
    return max((pw for lo, hi, sep, width, passive, pw in bands
                for c in range(lo, hi + 1, sep) if rule_at(rules, c) is rule), default=-1)


def safe_for(rules, bands, own_bands):
    """True when every channel any band of a domain can give a card is
    allowed by the country: in every mode (802.11b/g/a/n/ac) and width (20
    to 160 MHz: ifconfig keeps a wide channel's 20 MHz parts inside the
    band, and the country must allow that width there; AUTO-BW rules may
    join their neighbour), only listened on (PASSIVE) where the country
    requires it (radar/DFS, NO-IR), and with no more transmit power than the
    country allows, unless stock FreeBSD already uses that much there."""
    for lo, hi, sep, width, passive, power in bands:
        for c in range(lo, hi + 1, sep):
            r = rule_at(rules, c)
            if r is None or (r[2] < width and "AUTO-BW" not in r[3]):
                return False
            if r[3] & {"DFS", "NO-IR"} and not passive:
                return False
            if power > max(r[4], stock_power(rules, own_bands, r)) + 0.5:
                return False
    return True


def chan(c):
    return 14 if c == 2484 else (c - 2407) // 5 if c < 3000 else (c - 5000) // 5


def ranges(chs):
    """[1,2,3,5,36p,40p] -> '1-3,5,36-40p' (p: listen only)"""
    out, run = [], []
    for n, p in chs:
        if run and n == run[-1][0] + (1 if n < 15 else 4) and p == run[-1][1]:
            run.append((n, p))
            continue
        if run:
            out.append(run)
        run = [(n, p)]
    if run:
        out.append(run)
    return ",".join((f"{r[0][0]}" if len(r) == 1 else f"{r[0][0]}-{r[-1][0]}") + ("p" if r[0][1] else "")
                    for r in out) or "-"


def main():
    allowed = parse_regdb(sys.argv[1])
    domains, countries = parse_regdomain(sys.argv[2])
    print("# Wi-Fi regulatory domain per country: the FreeBSD domain (regdomain.xml) that")
    print("# allows no channel the country does not (Linux's wireless-regdb, db.txt) and")
    print("# listens only where the country requires it, with the most channels.")
    if len(sys.argv) > 3:
        print("# Sources: " + sys.argv[3])
    print("# Generated by lib/wifi-countries.py; do not edit. Used as")
    print("#   ifconfig wlan0 country <country> regdomain <domain>")
    print("# Format: <country> <domain> <2.4 GHz channels> <5 GHz channels>; domain \"-\": the")
    print("# country's own FreeBSD domain is right (ifconfig wlan0 country <country>)")
    print("# (the channel lists are for reading: p = listen only, radar/DFS rules)")
    for cc in sorted(countries):
        if cc not in allowed:
            continue
        rules, own = allowed[cc], domains.get(countries[cc])
        if own is None:
            continue
        best, best_score = None, score(own)
        for rid, d in sorted(domains.items()):
            if rid == countries[cc] or (d["defcc"] and d["defcc"] != cc):
                continue
            if score(d) > best_score and safe_for(rules, d["bands"], own["bands"]):
                best, best_score = rid, score(d)
        d = domains[best] if best else own
        g = sorted((chan(c), p) for c, p in d["chans"].items() if usable(c) and c < 3000)
        a = sorted((chan(c), p) for c, p in d["chans"].items() if usable(c) and c > 3000)
        print(f"{cc} {d['name'] if best else '-'} {ranges(g)} {ranges(a)}")


def score(d):
    """the channels Wi-Fi cards use that a domain offers: one it may
    transmit on counts twice"""
    return sum(1 if p else 2 for c, p in d["chans"].items() if usable(c))


def usable(c):
    return 2412 <= c <= 2484 or (5180 <= c <= 5885 and chan(c) in STANDARD)


if __name__ == "__main__":
    main()
