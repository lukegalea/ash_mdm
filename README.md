# ash_mdm

<!-- SPDX-FileCopyrightText: 2026 Luke Galea -->
<!-- SPDX-License-Identifier: MIT -->

<!-- moduledoc -->

<!-- package-card:overview:start -->

Master data management on Ash: map customer data onto golden records, match and merge duplicates with rules kept as data, and improve the rules from what people decide.

- **Status:** early. 0.1.0, git only. ash_enterprise runs its master data on it.
- **On the [spectrum](https://github.com/lukegalea/ash_enterprise/blob/main/docs/manifesto/08-models-observe-declarations-decide.md#the-spectrum):** a rule, a decision table or a constraint. Mappings, match rules and survivorship are rules as data. Learned rules are candidates that a person activates.
- **Where it fits:** [the domain map](https://github.com/lukegalea/ash_enterprise/blob/main/docs/DOMAIN-MAP.md).

<!-- package-card:overview:end -->

## The idea in thirty seconds

The package ships **resource macros**, not finished resources. Your app builds each one on its own Ash resource, so your
policies, tenancy and audit apply:

```elixir
defmodule MyApp.Mdm.Mapping do
  use Ash.Resource, domain: MyApp.Mdm, data_layer: AshPostgres.DataLayer

  use AshMdm.Resources, {:mapping, repo: MyApp.Repo, table: "mdm_mappings"}
end
```

A mapping's rules are data. The evaluator folds them over a source record:

```elixir
rules = [%{"path" => "email", "target" => "email", "op" => "trim", "args" => %{}}]

AshMdm.Mapping.Evaluator.run(rules, %{"email" => "  a@b.c "})
#=> {:ok, %{"email" => "a@b.c"}}
```

A new customer schema is then data too: land its records, write a mapping version, validate it, activate it. A new
source adapter or a new golden resource still needs a release.

<!-- moduledoc -->

## Why it refuses

- A mapping can only target a resource listed in `config :ash_mdm, :allowed_targets`. With no list, validation fails.
- Rule operators are a closed set. An unknown operator fails validation.
- A candidate's plain `:update` cannot set `:confirmed` or `:rejected`. Those are a person's actions, which you gate.
- The package declares no policies. Who may activate a version or confirm a match is your app's policy.

## Installation

Not yet on Hex. As git dependencies:

```elixir
def deps do
  [
    {:ash_mdm, github: "lukegalea/ash_mdm"},
    # ash_mdm depends on ash_discrete_business_events, which needs this fork.
    # Declared here, it also wins over packages that ask for the Hex release.
    {:ash_events, github: "lukegalea/ash_events", branch: "main-no-rollback", override: true}
  ]
end
```

It needs Elixir `~> 1.20`, ash `~> 3.39`, ash_postgres `~> 2.14` and PostgreSQL 18.

`ash_discrete_business_events` brings `ash_open_lineage`, which brings `scoped_env` at tag `v0.1.0`. If another package in your app asks for a different tag
(`ash_a2ui` and `ash_agent` do), declare `scoped_env` yourself with `override: true`.

To have the learner invent new match rules, also add `{:ash_induction, github: "lukegalea/ash_induction"}`.
**Read its [licence](https://github.com/lukegalea/ash_induction/blob/main/LICENSES/LicenseRef-Individual-Use-1.0.txt)
first: ash_induction is source-available, not open source.** Individuals may use it for study, evaluation and research,
not in production and not on data about other real people. Organisations may only read it without a separate written licence.

## Works with

<!-- package-card:works-with:start -->

| With | You get | How it arrives | Where they join |
|---|---|---|---|
| `ash_discrete_business_events` | Keyed digests of emails and phone numbers that compare equal across landed events and mappings. | required dependency | [code](lib/ash_mdm/digest.ex) |
| `ash_provenance` | Explanations of where a golden value or a match score came from, naming compared values only by digest. | required dependency | [code](lib/ash_mdm/explain.ex) |
| `ash_induction` | The learner can propose match rules nobody wrote. Source-available licence, not open source. | optional dependency | [code](lib/ash_mdm/induction/proposers.ex) |
| `ash_decisions` | Match scores banded into admit, review or omit by a decision table, as ash_enterprise does. | joined by the host, or by the other package | [code](lib/ash_mdm/match.ex) |
| `ash_bpmn` | A steward review process for review-banded matches, as in ash_enterprise. | joined by the host, or by the other package | [code](lib/ash_mdm/resources.ex) |

<!-- package-card:works-with:end -->

## What it adds

<!-- package-card:surfaces:start -->

| Surface | Kind |
|---|---|
| [`use AshMdm.Resources, {kind, opts}`](lib/ash_mdm/resources.ex) | eight resource macros |
| [`AshMdm.Mapping.Evaluator`, `Validator`](lib/ash_mdm/mapping/evaluator.ex) | run and check a mapping |
| [`AshMdm.Match`](lib/ash_mdm/match.ex) | deterministic and fuzzy match scoring |
| [`AshMdm.Survivorship`](lib/ash_mdm/survivorship.ex) | which value wins a merge |
| [`AshMdm.Learning`](lib/ash_mdm/learning.ex) | match rule proposals from judged pairs |
| [`AshMdm.Completeness`, `AshMdm.Resolution`](lib/ash_mdm/completeness.ex) | what a record lacks, and a plan to get it |
| [`AshMdm.Standardize`](lib/ash_mdm/standardize.ex) | the closed set of standardisers a match rule can name |

<!-- package-card:surfaces:end -->

## See it working

<!-- package-card:journeys:start -->

![A CSV import in ash_enterprise: two columns matched to fields of the person record and one left unmapped, with an AI proposal button and "Validate & activate"](docs/screenshots/mdm-import-mapping.png)

![The review queue in ash_enterprise: a staged record beside the golden one, scored 0.89, with confirm, reject and unsure](docs/screenshots/mdm-steward-queue.png)

![The golden records table in ash_enterprise after an import: four people with their names and emails](docs/screenshots/mdm-golden-lineage.png)

A worked example that CI runs: [`test/match_learning_test.exs`](test/match_learning_test.exs).

<!-- package-card:journeys:end -->

## What it does not do

<!-- package-card:limits:start -->

- It ships no screens and no policies. Your app supplies both.
- Matching is deterministic and fuzzy. There is no probabilistic record linkage.
- The learner only sees pairs people judged, so it knows nothing about pairs merged or left out without review. Audit a sample of those.
- Without `ash_induction` the learner re-weighs and drops rules but invents none.
- It plans how to fill a gap and runs no resolver. Running one is your app's code.
- It needs PostgreSQL 18, and a fork of `ash_events` declared with `override: true` in your app.

<!-- package-card:limits:end -->

## Guides

- [What is in the package](docs/pieces.md): the eight resource macros and the supporting modules.
- [Rules that learn from people](docs/learning.md): how proposals are made and measured.
- [The steward screens in ash_enterprise](docs/screens.md): import, review queue and golden records.
- [Usage rules](usage-rules.md): rules for coding agents and hosts.

## Development

`mix test` needs PostgreSQL 18. CI is in [`.github/workflows/ci.yml`](.github/workflows/ci.yml).

## Licence

MIT: see `LICENSES/` and `REUSE.toml`. The optional `ash_induction` dependency has its own, restricted licence.
