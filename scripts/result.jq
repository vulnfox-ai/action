# Checks the JSON that `vulnfox scan --json` wrote (read with --slurp, so a second document shows
# up) and returns {ok, why, complete, counts, lines}. Only a result with the real shape of a
# compatible CLI counts: anything else (an error document, {}, [], a short batch) is not one.
#
# The CLI writes one of three shapes:
#   one target       {n_components, counts, findings, ...}
#   several targets  [{file, result: <one target>}, ...] (one entry per target, in order)
#   a directory      {roots, complete, truncated, counts, files: [{file, result, ...}],
#                     skipped: [...], errors: [...]} (newer CLIs, when a target is a folder)
# A result with no findings has "findings": null. counts has "total" and only the keys above 0.
#
# $targets: the files and images given to the action, in order. $walk: a target is a directory.

def count: type == "number" and . >= 0 and . == floor;

def counts_ok: type == "object" and (.total | count) and all(.[]; count);

def findings: if .findings == null then [] else .findings end;

def result_ok:
  type == "object"
  and (.counts | counts_ok)
  and (.n_components | count)
  and (.findings == null or (.findings | type == "array" and all(.[]; type == "object")))
  and .counts.total == (findings | length);

def entry_ok: type == "object" and (.file | type == "string") and (.result | result_ok);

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
      elif ($d.files | all(.[]; entry_ok) | not) then fail("a scanned file has no valid result")
      elif ($d.counts | counts_ok | not) then fail("no valid counts")
      elif $d.counts.total != ([$d.files[].result | findings | length] | add) then
        fail("counts do not match the findings")
      elif $d.complete and ($d.truncated or ($d.errors | length) > 0) then
        fail("marked complete with errors or a truncated walk")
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
