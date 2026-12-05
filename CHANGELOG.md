# Changelog

## Unreleased

### Added

- `AshMdm.Tuning.Split`: a deterministic tune/held-out split of judged pairs
  by pair id (`side/2`, `split/2`; `:seed` and `:held_out_percent` options,
  defaulting to `"ash_mdm.tuning.split.v1"` and 30), `describe/1` for the
  parameters a host records beside a proposal, and `measure/2`, which scores
  the before and after rule versions on held-out pairs only and reports
  `:insufficient` evidence, with no measures and no lift, below
  `:minimum_held_out` (default 10). (#29)
