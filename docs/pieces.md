<!--
SPDX-FileCopyrightText: 2026 Luke Galea
SPDX-License-Identifier: MIT
-->

# What is in the package

| Piece | Resource | One line |
|---|---|---|
| Mappings | `{:mapping, …}` | Versioned schema mappings (ingress + egress); draft → validate → activate; activation supersedes and nothing is overwritten |
| Match rule sets | `{:match_rule_set, …}` | Deterministic matching as data — exact, fuzzy, overlap and conflict rules, guards on what else agreed, a weighted mean or independent evidence (`combine`), survivorship declared per attribute, unknown strategies refused at activation |
| Match candidates | `{:match_candidate, …}` | (staged, golden) or (golden, golden) pairs, one canonical row per pair, with score and per-rule explanation, banded `admit/review/omit` by the host's own band table |
| Match rule proposals | `{:match_rule_proposal, …}` | Better match rules learned from the pairs people judged, replayed over those pairs and measured on ones they were not learned from. A person activates or declines each one |
| Completeness profiles | `{:completeness_profile, …}` | Versioned, per purpose: what each attribute of a golden needs and why, with total accounting at activation |
| Resolvers | `{:resolver, …}` | Versioned declarations of how an attribute can be produced: a closed kind (`human`, `inference`, `judgment`, `evidence`, `enrichment`), what it produces and requires, a cost rank, and a reference the host runs. `AshMdm.Resolution.plan/3` turns gaps into planned, needs-input or no-route, and runs nothing |
| Attribute gaps | `{:attribute_gap, …}` | A rebuildable row per golden and requirement holding inputs only; `gap_kind` says at read time whether it is missing, expired, stale or from an origin the purpose doesn't accept |
| Attribute assertions | `{:attribute_assertion, …}` | Append-only statements of a golden's attribute values, each with its origin; `AshMdm.Assertions` folds them into values and per-attribute provenance |

Supporting modules: `AshMdm.Mapping.Evaluator` (the rule fold),
`AshMdm.Mapping.Validator` (the activate gate: total accounting with
egress-aware path/target semantics, decode totality + injectivity — a
declared `default` covers what a decode table lacks — required
paths, cast compatibility), `AshMdm.Mapping.ContentHash` (SHA-256 over the
canonical JSON of a mapping's rules, or a rule set's rules, survivorship and
non-default `combine`), `AshMdm.Digest` (the keyed digest behind the `digest`
mapping operator, for hosts that digest outside a mapping; it delegates to
`ash_discrete_business_events`' implementation of the same contract),
`AshMdm.Mapping.Diff` (what changed between two mapping versions, by target
and field rule, as plain change maps a host can render or store),
`AshMdm.Changes` (content hash, version chain, run
validation, activation), `AshMdm.Validations.ValidSurvivorship` (declared
survivorship must name real strategies), `AshMdm.Survivorship` (the
survivorship fold), `AshMdm.Match` (the match scorer, live and
replayed), `AshMdm.Match.Describe` (match rules in plain sentences),
`AshMdm.Match.Comparisons` (how every field compared, kept for rules not yet
written), `AshMdm.Learning` (which proposes better rules), `AshMdm.Tuning`
(weights, or probabilities under `independent`, proposed from judged pairs),
`AshMdm.Tuning.Split` (a deterministic tune/held-out split of judged pairs,
and the held-out-only measure of a proposal),
`AshMdm.Resolution` (the pure resolver planner),
`AshMdm.Explain` (a golden value's and a match score's provenance on the
[`ash_provenance`](https://github.com/lukegalea/ash_provenance) contract:
PROV-DM steps and typed gaps, with compared values named only by keyed
digests), `AshMdm.OriginRef` (the `origin_ref` keys every host reads the same
way).
