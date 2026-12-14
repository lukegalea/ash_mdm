# ash_mdm

**Master data management for Ash: mappings as versioned data, deterministic
matching, and a steward's queue — with no deploy between "new customer
schema" and "running pipeline".**

`ash_mdm` ships **resource macros**, not concrete resources: a host
instantiates them on its own platform base — host policies, tenancy and
audit govern natively, and the package never assumes an actor model.

```elixir
use AshEnterprise.Platform.Resource, domain: MyApp.Mdm, ownership: :organization_owned

use AshMdm.Resources, {:mapping, repo: MyApp.Repo, table: "mdm_mappings", tenant?: true}
```

## What's in the box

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

## Rules that learn from people

```text
pair scored ──▶ a person decides ──▶ AshMdm.Learning ──▶ proposal ──▶ a person activates
     ▲            (verdicts)         (nightly, say)     (in English)          │
     └───────────────── new pairs, and waiting ones re-scored ◀───────────────┘
```

The learner re-weighs rules, drops ones whose agreement means nothing, and
searches for evidence, conflicts and guards nobody wrote. It files a proposal
only when the change does better on pairs it did not learn from by moving the
*right* pairs, then measures it once on pairs set aside from the start. A
proposal reads like this:

```text
New: A different region cuts the score to 40% of what it was.
New: The same region is 97.9% evidence on its own.
New: A different name cuts the score to 60% of what it was. Only when there is also the same email.
```

**No learned rule activates itself.** The sentences are computed from the rules
(`AshMdm.Match.Describe`), so what a person approves is what runs.

Two limits. People only judge pairs that were shown to them, so a proposal
knows nothing about pairs the rules already merge or leave out: audit a random
sample of those. And inventing rules needs the optional `ash_induction`
dependency, **which has its own licence and is not MIT**; without it the
learner re-weighs and drops.

## The no-deploy guarantee

Onboarding a new customer schema is **data**: land their source records,
author a mapping version, validate it, activate it. The only things that
require a release are a new third-party *adapter* (code) or a new canonical
*entity* (migration) — mappings are data, and the evaluator reads them at
runtime.

## Fail-closed by construction

- Mapping **targets** resolve against a host allowlist
  (`config :ash_mdm, :allowed_targets`) — a mapping row can only point at
  declared golden resources.
- Rule **operators** come from a closed vocabulary; unknown ops refuse
  validation.
- **Activation** retires the predecessor and is audited like every other
  write. Person-gating the activation (and the steward's confirm/reject) is
  host policy — the package declares no policies of its own.
- The machine `:update` on candidates cannot write person states
  (`:confirmed`/`:rejected` ride their own gated actions).

## The steward UI

The host ships a full import → resolve → review flow at `/app/mdm/*`.

![The import wizard's mapping step: the CSV's columns mapped onto the golden
Person record by the AI proposal, with the active mappings listed as
data.](docs/screenshots/mdm-import-mapping.png)

Mapping a new customer schema is a draft the machine proposes and a person
activates — never a release. Total accounting is the activation gate: every
golden attribute is mapped, or explicitly unmapped with a because. A golden
resource that exports `mdm_mapped_attributes/0` narrows that to the
attributes its mappings govern.

![The steward queue's side-by-side diff: the staged record's values against
the golden's, with the survivorship winner highlighted — the golden's own
values beat a fold.](docs/screenshots/mdm-steward-queue.png)

Low-confidence matches wait here as person-gated decisions: **confirm**
merges the staged record into the golden, **reject** keeps it a record of
its own, and **unsure** records the verdict and leaves the candidate open
for a senior steward.

![The golden record surface after the import and the steward's confirm:
the imported people are goldens of their own, and the confirmed match
folded into its survivor.](docs/screenshots/mdm-golden-lineage.png)

Merge lineage is data (`merged`/`master_id` plus the `SourceIdentity`
XREF), so "where did this golden come from" is one query. Review-banded
matches run the enterprise host's `mdm.steward_review` BPMN process
(forkable per tenant), and banding itself is a DMN decision table; the
import's land/stage/match stages are host code today. These are the
host's screens — the package ships the engine, not the UI.

<!-- moduledoc -->

## Status

`0.1.x` — the MDM-0..6 build ([ADR 0050](https://github.com/lukegalea/ash_enterprise)
in the enterprise host). Deterministic + fuzzy scoring banded by the host's
DMN table; probabilistic linkage stays an escape hatch (see the host plan's
Splink note).

## License

MIT — see `LICENSES/` and `REUSE.toml`.
