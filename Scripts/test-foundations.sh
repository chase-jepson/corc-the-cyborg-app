#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

schema="${COMMANDOS_FOUNDATION_SCHEMA:-Tests/ContractFixtures/FoundationProofManifest.schema.json}"
fixture_root="${COMMANDOS_FOUNDATION_FIXTURE_ROOT:-Prototypes/FoundationProofs/Shared/TestFixtures}"
invalid_fixture="$fixture_root/missing-required-fields.json"
complete_fixture="$fixture_root/complete.json"

usage() {
  printf 'Usage: %s <--schema-contract|--validate-manifest FILE|--all>\n' "$0" >&2
}

validate_schema_instance() {
  local fixture="$1"

  jq -e --slurpfile instances "$fixture" '
    def is_nonnegative_json_integer($value):
      ($value | type) == "number"
      and ($value | tojson | test("^(0|[1-9][0-9]*)$"));

    def jq_preserves_number_literals:
      (1.0000000000000000001 | tojson | test("[.eE]"));

    def schema_is_supported:
      . as $schema
      | (($schema | type) == "object")
      and (
        [$schema | keys[] | select(
          . as $key
          | [
              "$schema", "$id", "$ref", "$defs", "title", "description", "type",
              "additionalProperties", "required", "properties", "minLength", "maxLength", "minimum",
              "pattern", "format", "enum", "minProperties", "minItems", "uniqueItems", "items",
              "propertyNames", "allOf", "if", "then"
            ]
          | index($key)
          | not
        )]
        | length == 0
      )
      and (
        if $schema | has("maxLength") then
          jq_preserves_number_literals
          and is_nonnegative_json_integer($schema.maxLength)
        else
          true
        end
      )
      and ([($schema.properties // {})[] | schema_is_supported] | all)
      and ([($schema["$defs"] // {})[] | schema_is_supported] | all)
      and ([($schema.allOf // [])[] | schema_is_supported] | all)
      and (if (($schema.propertyNames? | type) == "object") then $schema.propertyNames | schema_is_supported else true end)
      and (if (($schema.if? | type) == "object") then $schema.if | schema_is_supported else true end)
      and (if (($schema.then? | type) == "object") then $schema.then | schema_is_supported else true end)
      and (
        if (($schema.additionalProperties? | type) == "object") then
          $schema.additionalProperties | schema_is_supported
        else
          true
        end
      )
      and (
        if (($schema.items? | type) == "object") then
          $schema.items | schema_is_supported
        else
          true
        end
      );

    def resolve($root; $schema):
      if $schema["$ref"]? then
        $root | getpath($schema["$ref"] | ltrimstr("#/") | split("/"))
      else
        $schema
      end;

    def type_matches_one($expected; $value):
      if $expected == "integer" then
        ($value | type) == "number" and ($value | floor) == $value
      else
        ($value | type) == $expected
      end;

    def type_matches($expected; $value):
      if ($expected | type) == "array" then
        [$expected[] | type_matches_one(.; $value)] | any
      else
        type_matches_one($expected; $value)
      end;

    def is_leap_year($year):
      (($year % 4) == 0 and ($year % 100) != 0) or (($year % 400) == 0);

    def maximum_day($year; $month):
      if ([1, 3, 5, 7, 8, 10, 12] | index($month)) != null then
        31
      elif ([4, 6, 9, 11] | index($month)) != null then
        30
      elif $month == 2 and is_leap_year($year) then
        29
      elif $month == 2 then
        28
      else
        0
      end;

    def days_before_year($year):
      ($year - 1) as $prior_year
      | ($prior_year * 365)
        + (($prior_year / 4) | floor)
        - (($prior_year / 100) | floor)
        + (($prior_year / 400) | floor);

    def days_before_month($year; $month):
      [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334][$month - 1]
      + (if $month > 2 and is_leap_year($year) then 1 else 0 end);

    def valid_date_time($value):
      "^(?<year>[0-9]{4})-(?<month>[0-9]{2})-(?<day>[0-9]{2})T(?<hour>[0-9]{2}):(?<minute>[0-9]{2}):(?<second>[0-9]{2})(?<fraction>\\.[0-9]+)?(?<zone>Z|[+-][0-9]{2}:[0-9]{2})(?![\\s\\S])" as $pattern
      | if ($value | test($pattern) | not) then
          false
        else try (
        ($value | capture($pattern)) as $parts
        | ($parts.year | tonumber) as $year
        | ($parts.month | tonumber) as $month
        | ($parts.day | tonumber) as $day
        | ($parts.hour | tonumber) as $hour
        | ($parts.minute | tonumber) as $minute
        | ($parts.second | tonumber) as $second
        | ($year >= 1 and $year <= 9999)
        and ($month >= 1 and $month <= 12)
        and ($day >= 1 and $day <= maximum_day($year; $month))
        and ($hour >= 0 and $hour <= 23)
        and ($minute >= 0 and $minute <= 59)
        and ($second >= 0 and $second <= 59)
        and (
          $parts.zone == "Z"
          or ((($parts.zone[1:3] | tonumber) <= 23) and (($parts.zone[4:6] | tonumber) <= 59))
        )
        ) catch false
        end;

    def date_time_tuple($value):
      "^(?<year>[0-9]{4})-(?<month>[0-9]{2})-(?<day>[0-9]{2})T(?<hour>[0-9]{2}):(?<minute>[0-9]{2}):(?<second>[0-9]{2})(?<fraction>\\.[0-9]+)?(?<zone>Z|[+-][0-9]{2}:[0-9]{2})(?![\\s\\S])" as $pattern
      | ($value | capture($pattern)) as $parts
      | ($parts.year | tonumber) as $year
      | ($parts.month | tonumber) as $month
      | ($parts.day | tonumber) as $day
      | ($parts.hour | tonumber) as $hour
      | ($parts.minute | tonumber) as $minute
      | ($parts.second | tonumber) as $second
      | (
          (days_before_year($year) + days_before_month($year; $month) + $day - 1
            - days_before_year(1970)) * 86400
          + $hour * 3600
          + $minute * 60
          + $second
        ) as $base
      | (if $parts.zone == "Z" then
          $base
        else
          (($parts.zone[1:3] | tonumber) * 3600 + ($parts.zone[4:6] | tonumber) * 60) as $offset
          | ($base - (if $parts.zone[0:1] == "+" then $offset else -$offset end))
        end) as $whole_second
      | {
          whole_second: $whole_second,
          fractional_digits: (($parts.fraction // "")[1:])
        };

    def right_pad_fraction($digits; $width):
      $digits + ("0" * ($width - ($digits | length)));

    def date_time_not_before($finish; $start):
      if $finish.whole_second != $start.whole_second then
        $finish.whole_second > $start.whole_second
      else
        ([($finish.fractional_digits | length), ($start.fractional_digits | length)] | max) as $width
        | right_pad_fraction($finish.fractional_digits; $width)
          >= right_pad_fraction($start.fractional_digits; $width)
      end;

    def semantic_contract($instance):
      $instance.result as $result
      | date_time_not_before(
          date_time_tuple($result.finishedAt);
          date_time_tuple($result.startedAt)
        );

    def validates($root; $definition; $value):
      resolve($root; $definition) as $schema
      | (($schema | type) == "object")
      and (($schema.type? == null) or type_matches($schema.type; $value))
      and (($schema.enum? == null) or ([$schema.enum[] | . == $value] | any))
      and ([($schema.allOf // [])[] | validates($root; .; $value)] | all)
      and (
        if (($schema.if? | type) == "object") and validates($root; $schema.if; $value) then
          if (($schema.then? | type) == "object") then validates($root; $schema.then; $value) else true end
        else
          true
        end
      )
      and (
        if ($value | type) == "string" then
          (($schema.minLength? == null) or (($value | length) >= $schema.minLength))
          and (($schema.maxLength? == null) or (($value | length) <= $schema.maxLength))
          and (($schema.pattern? == null) or ($value | test($schema.pattern)))
          and (
            ($schema.format? != "date-time") or valid_date_time($value)
          )
        else
          true
        end
      )
      and (
        if ($value | type) == "number" then
          (($schema.minimum? == null) or ($value >= $schema.minimum))
        else
          true
        end
      )
      and (
        if ($value | type) == "array" then
          (($schema.minItems? == null) or (($value | length) >= $schema.minItems))
          and (($schema.uniqueItems? != true) or (($value | unique | length) == ($value | length)))
          and (
            if $schema.items? then
              [$value[] | validates($root; $schema.items; .)] | all
            else
              true
            end
          )
        else
          true
        end
      )
      and (
        if ($value | type) == "object" then
          ((($schema.required // []) - ($value | keys)) | length == 0)
          and (($schema.minProperties? == null) or (($value | length) >= $schema.minProperties))
          and (
            if (($schema.propertyNames? | type) == "object") then
              [$value | keys[] | validates($root; $schema.propertyNames; .)] | all
            else
              true
            end
          )
          and (
            if $schema.additionalProperties? == false then
              (($value | keys) - (($schema.properties // {}) | keys) | length) == 0
            else
              true
            end
          )
          and ([
            ($schema.properties // {}) | to_entries[]
            | .key as $key
            | select($value | has($key))
            | validates($root; .value; $value[$key])
          ] | all)
          and (
            if (($schema.additionalProperties? | type) == "object") then
              [
                $value | to_entries[]
                | .key as $key
                | select((($schema.properties // {}) | has($key)) | not)
                | validates($root; $schema.additionalProperties; .value)
              ] | all
            else
              true
            end
          )
        else
          true
        end
      );

    . as $root
    | schema_is_supported
    and (($instances | length) == 1)
    and validates($root; $root; $instances[0])
    and semantic_contract($instances[0])
  ' "$schema"
}

run_schema_contract() {
  if validate_schema_instance "$invalid_fixture" >/dev/null 2>&1; then
    printf 'FAIL: missing-required-fields fixture was accepted; expected missing verdict, toolVersions, assertions, negativeControl, and artifactHashes.\n' >&2
    return 1
  fi

  if ! validate_schema_instance "$complete_fixture" >/dev/null; then
    printf 'FAIL: complete fixture was rejected by FoundationProofManifest.schema.json.\n' >&2
    return 1
  fi

  printf 'Schema contract passed: incomplete fixture rejected and complete fixture accepted.\n'
}

validate_manifest_contract() {
  local manifest="$1"
  if [[ ! -f "$manifest" || ! -r "$manifest" ]]; then
    printf 'FAIL: manifest input must be a readable file.\n' >&2
    return 64
  fi
  if ! validate_schema_instance "$manifest" >/dev/null 2>&1; then
    printf 'FAIL: manifest was rejected by the structural-plus-semantic contract.\n' >&2
    return 1
  fi
  printf 'Manifest contract passed.\n'
}

case "${1:-}" in
  --schema-contract)
    run_schema_contract
    ;;
  --validate-manifest)
    if [[ $# -ne 2 ]]; then
      usage
      exit 64
    fi
    validate_manifest_contract "$2"
    ;;
  --all)
    run_schema_contract
    "$repo_root/Scripts/run-foundation-proof.sh" harness
    "$repo_root/Scripts/sanitize-proof-report.sh" "$repo_root/Prototypes/FoundationProofs/Shared/TestFixtures"
    "$repo_root/Scripts/scan-secrets.sh" --working-tree --history-if-present
    ;;
  *)
    usage
    exit 64
    ;;
esac
