# SJTUG mirror fetchTree shim injected into omniflake at lib/sjtug-mirror.nix.
#
# Rewrites allowlisted `type = "github"` fetches (without custom `host`) to
# SJTUG's tarball cache (`https://mirror.sjtu.edu.cn/omniflake/tarballs/...`),
# preserving `narHash`, `rev`, `shortRev`, `lastModified`, and
# `lastModifiedDate`. Non-whitelisted repos fall back cleanly to upstream
# `builtins.fetchTree`.
let
  inherit (builtins)
    filter
    isString
    listToAttrs
    readFile
    replaceStrings
    split
    stringLength
    substring
    ;

  mirrorBaseUrl = "@MIRROR_BASE_URL@";

  upperChars = [
    "A"
    "B"
    "C"
    "D"
    "E"
    "F"
    "G"
    "H"
    "I"
    "J"
    "K"
    "L"
    "M"
    "N"
    "O"
    "P"
    "Q"
    "R"
    "S"
    "T"
    "U"
    "V"
    "W"
    "X"
    "Y"
    "Z"
  ];
  lowerChars = [
    "a"
    "b"
    "c"
    "d"
    "e"
    "f"
    "g"
    "h"
    "i"
    "j"
    "k"
    "l"
    "m"
    "n"
    "o"
    "p"
    "q"
    "r"
    "s"
    "t"
    "u"
    "v"
    "w"
    "x"
    "y"
    "z"
  ];
  toLower = replaceStrings upperChars lowerChars;

  rawLines = filter (line: isString line && line != "") (split "\n" (readFile ../ALL.txt));
  allowed = listToAttrs (
    map (line: {
      name = toLower line;
      value = true;
    }) rawLines
  );

  pad2 = n: if n < 10 then "0${toString n}" else toString n;
  pad4 =
    n:
    let
      s = toString n;
      len = stringLength s;
    in
    if len == 1 then
      "000${s}"
    else if len == 2 then
      "00${s}"
    else if len == 3 then
      "0${s}"
    else
      s;

  # Howard Hinnant's civil-from-days algorithm: Unix epoch seconds -> YYYYMMDDHHMMSS (UTC).
  formatTimestamp =
    ts:
    let
      secsPerDay = 86400;
      days = ts / secsPerDay;
      rem = ts - days * secsPerDay;
      hour = rem / 3600;
      minute = (rem - hour * 3600) / 60;
      second = rem - hour * 3600 - minute * 60;

      z = days + 719468;
      era = (if z >= 0 then z else z - 146096) / 146097;
      doe = z - era * 146097;
      yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
      y0 = yoe + era * 400;
      doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
      mp = (5 * doy + 2) / 153;
      day = doy - (153 * mp + 2) / 5 + 1;
      month = mp + (if mp < 10 then 3 else -9);
      year = y0 + (if month <= 2 then 1 else 0);
    in
    "${pad4 year}${pad2 month}${pad2 day}${pad2 hour}${pad2 minute}${pad2 second}";

  fetchTree =
    spec:
    if
      (spec.type or null) == "github"
      && !(spec ? host)
      && spec ? owner
      && spec ? repo
      && spec ? rev
      && spec ? narHash
      && allowed ? ${toLower "${spec.owner}/${spec.repo}"}
    then
      let
        src = builtins.fetchTree {
          type = "tarball";
          url = "${mirrorBaseUrl}/${spec.owner}/${spec.repo}/${spec.rev}.tar.gz";
          inherit (spec) narHash;
        };
        lmAttrs =
          if spec ? lastModified then
            {
              inherit (spec) lastModified;
              lastModifiedDate = formatTimestamp spec.lastModified;
            }
          else
            { };
      in
      src
      // {
        inherit (spec) rev;
        shortRev = substring 0 7 spec.rev;
      }
      // lmAttrs
    else
      builtins.fetchTree spec;
in
{
  inherit fetchTree formatTimestamp allowed;
}
