# Changelog

## Unreleased

### Security

- Lock ash 3.43.2 and mint 1.12.2 for this repository's own builds, past their published advisories. The
  requirements in `mix.exs` are unchanged: a host takes the fixes in its own lock.

### Added

- `AshMdm.Induction.Separate`: the `:induce` search also tries rules that read
  two fields together, found by `ash_induction`'s separator search over each
  pair's recorded comparisons: one `exact` rule over both fields, a rule that
  counts only when another agreed (or unless it did), and a conflict guarded
  the same way. A missing value is unknown to it, never a difference.
- `AshMdm.Learning.propose/3` takes `on_walk:`, given the `:induce` search's
  snapshot over the whole tune side, so a host can keep the walk and review
  its candidates; `AshMdm.Induction.search/4` reports the finished walk last.
- `:match_candidate` gains `audit_of` (`:admit` or `:omit`): the band a host's
  table gave a pair it drew at random for a person to check instead. The
  machine `:update` accepts it, and `:rescore` refuses an audited pair. A host
  needs a migration: run `mix ash.codegen` after upgrading.
- `AshMdm.Match.rescore/3`: the score of an already judged pair under other
  rules, from its stored explanation and comparisons. It is exactly what
  `score/3` gives for the same rules, with `combine`, conflicts, guards and
  `min`, and refuses to guess: `{:error, {:not_replayable, names}}`.
- `AshMdm.Match.judge/4` and `AshMdm.Match.Comparisons`: a pair's score,
  explanation, rule set hash and how every field compared, for a candidate to
  store. Outcomes only, never a value.
- `AshMdm.Match.Describe`: a rule set, what it adds up to, the change between
  two, one pair's score and the evidence behind a proposal (`proposal/2`), in
  plain translatable sentences; and
  `AshMdm.Calculations.MatchText`, the same as a string calculation.
- `AshMdm.Learning`: proposes a better rule set from judged pairs, choosing by
  cross validation and measuring once on held-out pairs; with
  `AshMdm.Learning.Replay`, the `AshMdm.Learning.Source` behaviour a host
  implements, and the `{:match_rule_proposal, ...}` resource macro.
- `AshMdm.Induction`: the search for match rules nobody wrote, compiled only
  when the host has `ash_induction`, an optional dependency under its own
  licence.
- `:match_candidate` gains `comparisons` and `rule_set_hash`, accepted by both
  create actions, and a `:rescore` action for a pair nobody has decided, which
  takes `comparisons` too for a host that judges the pair's records again.
  **A host runs `mix ash.codegen` for the two nullable columns.**
- A conflict rule its guard switched off records `"differs"` in its
  explanation entry, so the pair can be replayed under rules that count it.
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
