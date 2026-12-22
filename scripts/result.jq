# Checks the JSON that `vulnfox scan --json` wrote (read with --slurp, so a second document shows
# up) and returns {ok, why, complete, counts, lines}. Only a result with the real shape of a
# compatible CLI counts: anything else (an error document, {}, [], a short batch) is not one.
#
# The CLI writes one of three shapes:
#   one target       {n_components, counts, findings, ...}
#   several targets  [{file, result: <one target>}, ...] (one entry per target, in order)
#   a directory      {roots, complete, truncated, counts, files: [{file, result, ...}],
#                     skipped: [...], errors: [...]} (newer CLIs, when a target is a folder)
# Every result has n_components, distros, counts and findings ("findings": null when there are
# none; a missing key is not the same). counts is what the CLI's counts() recomputes from the
# findings (same in 0.3.0, 0.4.0 and later): "total", one key per severity, and "kev",
# "malicious", "unfixed" when true; a key appears only above 0. The published counts must be
# exactly that, so a critical finding cannot be reported as critical=0.
#
# $targets: the files and images given to the action, in order. $walk: a target is a directory.

def count: type == "number" and . >= 0 and . == floor;

def counts_ok: type == "object" and (.total | count) and all(.[]; count);

def findings: if .findings == null then [] else .findings end;

# The CLI's counts() (internal/cli/scan.go): total, then +1 per finding for its "sev" (a
# non-string sev counts under ""), and for kev, malicious and unfixed when they are true.
def recount: reduce .[] as $f ({total: length};
  ($f.sev | if type == "string" then . else "" end) as $s
  | .[$s] += 1
  | if $f.kev == true then .kev += 1 else . end
  | if $f.malicious == true then .malicious += 1 else . end
  | if $f.unfixed == true then .unfixed += 1 else . end);

def result_ok:
  type == "object"
  and has("n_components") and has("distros") and has("counts") and has("findings")
  and (.counts | counts_ok)
  and (.n_components | count)
  and (.findings == null or (.findings | type == "array" and all(.[]; type == "object")))
  and .counts == (findings | recount);

def entry_ok: type == "object" and (.file | type == "string") and (.result | result_ok);

# A file of a folder scan: also says whether the CLI read it only in part.
def file_ok: entry_ok and (.partial | type == "boolean");

def pick: {total, critical, high, kev, malicious} | map_values(. // 0);

def sum_counts: reduce .[] as $c ({total: 0, critical: 0, high: 0, kev: 0, malicious: 0};
  with_entries(.value += ($c[.key] // 0)));

# One log line per finding: only structured fields, control characters turned into spaces.
def lines($file):
  findings[]
  | [(.sev // "?"), (if .kev then "KEV" else "-" end), .id, "\(.ecosystem)/\(.name)@\(.version)",
     ("fixed: " + (.fixed // "-")), $file]
  | map(tostring | explode | map(if . < 32 or . == 127 then 32 else . end) | implode)
  | join("  ");

def fail($why): {ok: false, why: $why};

if length != 1 then fail("expected one JSON document, got \(length)")
else .[0] as $d
  | if $walk then
      if ($d | type) != "object" or ($d | has("roots") | not) then fail("not a directory scan result")
      elif ($d.roots | type != "array" or length == 0) then fail("no roots in the directory scan result")
      elif ($d.complete | type) != "boolean" or ($d.truncated | type) != "boolean" then
        fail("no complete/truncated flags in the directory scan result")
      elif ($d.files | type) != "array" or ($d.skipped | type) != "array" or ($d.errors | type) != "array" then
        fail("files, skipped or errors missing in the directory scan result")
      elif ($d.files | length) == 0 then fail("nothing was scanned")
      elif ($d.files | all(.[]; file_ok) | not) then fail("a scanned file has no valid result")
      elif ($d.counts | counts_ok | not) then fail("no valid counts")
      elif $d.counts != ([$d.files[].result | findings[]] | recount) then
        fail("counts do not match the findings")
      elif $d.complete and ($d.truncated or ($d.errors | length) > 0) then
        fail("marked complete with errors or a truncated walk")
      elif $d.complete and any($d.files[]; .partial) then fail("marked complete with a partial file")
      elif $d.complete and any($d.skipped[]; .reason != "no_deps") then
        fail("marked complete with files not scanned")
      else {ok: true, complete: $d.complete, counts: ($d.counts | pick),
            lines: [$d.files[] | .file as $f | .result | lines($f)]}
      end
    elif ($targets | length) == 1 then
      if ($d | result_ok) then {ok: true, complete: true, counts: ($d.counts | pick), lines: [$d | lines("")]}
      else fail("not a scan result")
      end
    elif ($d | type) != "array" then fail("expected one result per target (\($targets | length))")
    elif ($d | length) != ($targets | length) then
      fail("incomplete batch: \($d | length) results for \($targets | length) targets")
    elif ($d | all(.[]; entry_ok) | not) then fail("a target has no valid result")
    elif ([$d[].file] != $targets) then fail("results do not match the targets")
    else {ok: true, complete: true, counts: ([$d[].result.counts] | sum_counts),
          lines: [$d[] | .file as $f | .result | lines($f)]}
    end
  end
