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
