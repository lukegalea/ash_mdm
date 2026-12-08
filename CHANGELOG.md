# Changelog

## Unreleased

### Added

- `AshMdm.Info.kind/1`: which `AshMdm.Resources` macro built a resource,
  returned as the kind atom (`:mapping`, `:match_rule_set`,
  `:match_candidate`, `:attribute_assertion`, `:completeness_profile`,
  `:resolver` or `:attribute_gap`), or `nil` for a resource not built by a
  macro, a module that is not a resource or not compiled, and anything that is
  not a module. Each macro defines `__ash_mdm_kind__/0` on the resource it
  builds. (#36)
- `AshMdm.Tuning.Split`: a deterministic tune/held-out split of judged pairs
  by pair id (`side/2`, `split/2`; `:seed` and `:held_out_percent` options,
  defaulting to `"ash_mdm.tuning.split.v1"` and 30), `describe/1` for the
  parameters a host records beside a proposal, and `measure/2`, which scores
  the before and after rule versions on held-out pairs only and reports
  `:insufficient` evidence, with no measures and no lift, below
  `:minimum_held_out` (default 10). (#29)
- `AshMdm.Match.agreed?/1` and `AshMdm.Match.agreement/1`: the reading of
  `AshMdm.Match.score/3`'s explanation. `agreed?/1` says whether one entry
  is a rule that agreed — its comparison reached 1, or a fuzzy rule's `min`,
  no guard switched it off, and it is not a conflict — including a
  comparison stored as JSON on the pair. `agreement/1` reads a whole pair's
  explanation as `%{"agreed" => boolean, "agreeing" => [rule name],
  "disagreeing" => [rule name]}`.
- `decode` rules may declare an explicit `default`: a value the table lacks,
  and a value the record does not state (nil, or an absent nested path),
  decodes to it instead of refusing the row, so a source that grows a new
  value between mapping versions degrades deterministically. The validator
  counts a declared default as covering the observed values the table lacks.
- `AshMdm.Mapping.Evaluator.cast_types/0`: the types a `cast` rule may name,
  as the mapping's JSON stores them, with the Ash type each names.

### Fixed

- A `cast` rule naming `"utc_datetime"` crashed the fold: it mapped to
  `Ash.Type.UTCDateTime`, a module that does not exist (the type is
  `Ash.Type.UtcDatetime`). It casts now.
- The validator refused a cast whose rule named the target's type as the
  evaluator documents it (`"string"` against an `Ash.Type.String`
  attribute, and every other documented name), because it compared the
  name with the attribute's module. Both readings go through
  `cast_types/0`, so a cast rule validates and runs.
