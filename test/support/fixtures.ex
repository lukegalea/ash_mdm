# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Fixtures do
  @moduledoc """
  The suite's fixture domain and resources: the package's real resource is
  macro-generated on this suite's own base — the same posture a host takes.
  """

  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshMdm.Fixtures.Mapping
    resource AshMdm.Fixtures.Person
    resource AshMdm.Fixtures.GovernedPerson
    resource AshMdm.Fixtures.MisgovernedPerson
    resource AshMdm.Fixtures.MatchRuleSet
    resource AshMdm.Fixtures.TenantMatchRuleSet
    resource AshMdm.Fixtures.MatchCandidate
    resource AshMdm.Fixtures.MatchRuleProposal
    resource AshMdm.Fixtures.AttributeAssertion
    resource AshMdm.Fixtures.SensitiveAttributeAssertion
    resource AshMdm.Fixtures.CompletenessProfile
    resource AshMdm.Fixtures.AttributeGap
    resource AshMdm.Fixtures.Resolver
    resource AshMdm.Fixtures.TenantResolver
  end
end

defmodule AshMdm.Fixtures.Person do
  @moduledoc "A stand-in golden entity for validator/evaluator tests."

  use Ash.Resource,
    domain: AshMdm.Fixtures,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "fixture_people"
    repo(AshMdm.Test.Repo)
  end

  attributes do
    uuid_primary_key :id

    attribute :name, :string, public?: true
    attribute :email, :ci_string, public?: true
    attribute :tier, :string, public?: true
    attribute :joined_on, :date, public?: true

    create_timestamp :inserted_at
    update_timestamp :updated_at
  end

  actions do
    defaults [:read, :destroy]

    create :create do
      accept [:name, :email, :tier, :joined_on]
    end

    update :update do
      accept [:name, :email, :tier, :joined_on]
    end
  end
end

defmodule AshMdm.Fixtures.GovernedPerson do
  @moduledoc """
  A golden entity that names the attributes its mappings govern: `region`
  is set once on create and `email_digest` is derived, so no mapping
  accounts for either.
  """

  use Ash.Resource, domain: AshMdm.Fixtures

  attributes do
    uuid_primary_key :id

    attribute :name, :string, public?: true
    attribute :email, :ci_string, public?: true
    attribute :region, :string, public?: true
    attribute :email_digest, :string, public?: true
  end

  def mdm_mapped_attributes, do: [:name, :email]
end

defmodule AshMdm.Fixtures.MisgovernedPerson do
  @moduledoc "Names an attribute it does not have among those it governs."

  use Ash.Resource, domain: AshMdm.Fixtures

  attributes do
    uuid_primary_key :id

    attribute :name, :string, public?: true
    attribute :email, :ci_string, public?: true
  end

  def mdm_mapped_attributes, do: [:name, :emial]
end

defmodule AshMdm.Fixtures.Mapping do
  @moduledoc """
  The macro-generated Mapping on the suite's own base. Contributing only the
  base is the point: the macro supplies attributes, actions and the
  one-active partial unique index; the host would add its policies here.
  """

  use Ash.Resource,
    domain: AshMdm.Fixtures,
    data_layer: AshPostgres.DataLayer

  use AshMdm.Resources,
      {:mapping, repo: AshMdm.Test.Repo, table: "mdm_mappings", tenant?: false}
end

defmodule AshMdm.Fixtures.AttributeAssertion do
  @moduledoc "The macro-generated AttributeAssertion on the suite's own base."

  use Ash.Resource,
    domain: AshMdm.Fixtures,
    data_layer: AshPostgres.DataLayer

  use AshMdm.Resources,
      {:attribute_assertion, repo: AshMdm.Test.Repo, table: "mdm_attribute_assertions"}
end

defmodule AshMdm.Fixtures.DigestSecret do
  @moduledoc "The key a sensitive fixture's content digest is keyed by."

  def fetch, do: "fixture-digest-secret"
end

defmodule AshMdm.Fixtures.SensitiveAttributeAssertion do
  @moduledoc "The attribute assertion macro with `sensitive_value?: true`."

  use Ash.Resource,
    domain: AshMdm.Fixtures,
    data_layer: AshPostgres.DataLayer

  use AshMdm.Resources,
      {:attribute_assertion,
       repo: AshMdm.Test.Repo,
       table: "mdm_sensitive_attribute_assertions",
       sensitive_value?: true,
       digest_secret: {AshMdm.Fixtures.DigestSecret, :fetch, []}}
end

defmodule AshMdm.Fixtures.CompletenessProfile do
  @moduledoc "The macro-generated CompletenessProfile on the suite's own base."

  use Ash.Resource,
    domain: AshMdm.Fixtures,
    data_layer: AshPostgres.DataLayer

  use AshMdm.Resources,
      {:completeness_profile, repo: AshMdm.Test.Repo, table: "mdm_completeness_profiles"}
end

defmodule AshMdm.Fixtures.AttributeGap do
  @moduledoc "The macro-generated AttributeGap on the suite's own base."

  use Ash.Resource,
    domain: AshMdm.Fixtures,
    data_layer: AshPostgres.DataLayer

  use AshMdm.Resources, {:attribute_gap, repo: AshMdm.Test.Repo, table: "mdm_attribute_gaps"}
end

defmodule AshMdm.Fixtures.MatchRuleSet do
  @moduledoc "The macro-generated MatchRuleSet on the suite's own base."

  use Ash.Resource,
    domain: AshMdm.Fixtures,
    data_layer: AshPostgres.DataLayer

  use AshMdm.Resources, {:match_rule_set, repo: AshMdm.Test.Repo, table: "mdm_match_rule_sets"}

  calculations do
    calculate :rules_text, :string, {AshMdm.Calculations.MatchText, of: :rules}
  end
end

defmodule AshMdm.Fixtures.TenantMatchRuleSet do
  @moduledoc "The macro-generated MatchRuleSet on a global-tenancy base."

  use Ash.Resource,
    domain: AshMdm.Fixtures,
    data_layer: AshPostgres.DataLayer

  use AshMdm.Resources,
      {:match_rule_set,
       repo: AshMdm.Test.Repo, table: "mdm_tenant_match_rule_sets", tenant?: true}

  multitenancy do
    strategy :attribute
    attribute :organization_id
    global? true
  end

  attributes do
    attribute :organization_id, :uuid do
      allow_nil? false
      public? true
    end
  end
end

defmodule AshMdm.Fixtures.MatchCandidate do
  @moduledoc "The macro-generated MatchCandidate on the suite's own base."

  use Ash.Resource,
    domain: AshMdm.Fixtures,
    data_layer: AshPostgres.DataLayer

  use AshMdm.Resources, {:match_candidate, []}

  calculations do
    calculate :why,
              :string,
              {AshMdm.Calculations.MatchText, of: :pair, rule_set: AshMdm.Fixtures.MatchRuleSet}
  end

  actions do
    update :decide do
      accept [:status]
    end
  end

  # The :match_candidate macro emits no postgres block; the host supplies it.
  postgres do
    table "mdm_match_candidates"
    repo(AshMdm.Test.Repo)

    identity_wheres_to_sql(one_golden_pair: "other_golden_id IS NOT NULL")

    check_constraints do
      check_constraint(:other_golden_id, "exactly_one_pairing",
        check: "(staged_record_id IS NULL) <> (other_golden_id IS NULL)",
        message: "exactly one of staged_record_id and other_golden_id must be set"
      )
    end
  end
end

defmodule AshMdm.Fixtures.LearningSource do
  @moduledoc "The suite's `AshMdm.Learning.Source`: decided candidates, and a fixed band table."

  @behaviour AshMdm.Learning.Source

  require Ash.Query

  alias AshMdm.Fixtures.{MatchCandidate, MatchRuleSet}

  @impl true
  def verdicts(golden_resource, _scope, _tenant) do
    rules = MatchRuleSet |> Ash.read!() |> Map.new(&{&1.content_hash, &1.rules})

    MatchCandidate
    |> Ash.Query.filter(golden_resource == ^golden_resource and status in [:confirmed, :rejected])
    |> Ash.read!()
    |> Enum.map(fn candidate ->
      %{
        id: candidate.id,
        explanation: candidate.explanation,
        comparisons: candidate.comparisons,
        scored_by: rules[candidate.rule_set_hash],
        verdict: if(candidate.status == :confirmed, do: :match, else: :non_match)
      }
    end)
  end

  @impl true
  def band(_golden_resource, _tenant),
    do: {:ok, %{id: nil, band: {fn score, _explanation, _pair -> score end, &decide/1}}}

  @impl true
  def options(_golden_resource), do: [induction: [max_generations: 2, max_evaluations: 120]]

  # The proposal runs in the caller's process, so a test receives the walk.
  @impl true
  def walk(golden_resource, scope, _tenant, rule_set, snapshot),
    do: send(self(), {:walked, golden_resource, scope, rule_set.id, snapshot})

  defp decide(score) do
    cond do
      Decimal.compare(score, "0.9") != :lt -> {:ok, :admit}
      Decimal.compare(score, "0.5") != :lt -> {:ok, :review}
      true -> {:ok, :omit}
    end
  end
end

defmodule AshMdm.Fixtures.MatchRuleProposal do
  @moduledoc "The macro-generated MatchRuleProposal on the suite's own base."

  use Ash.Resource,
    domain: AshMdm.Fixtures,
    data_layer: AshPostgres.DataLayer

  use AshMdm.Resources,
      {:match_rule_proposal,
       repo: AshMdm.Test.Repo,
       table: "mdm_match_rule_proposals",
       rule_set: AshMdm.Fixtures.MatchRuleSet,
       source: AshMdm.Fixtures.LearningSource}

  calculations do
    calculate :changes_text,
              :string,
              {AshMdm.Calculations.MatchText,
               of: :changes, rule_set: AshMdm.Fixtures.MatchRuleSet}

    calculate :evidence_text, :string, {AshMdm.Calculations.MatchText, of: :evidence}
  end
end

defmodule AshMdm.Fixtures.Resolver do
  @moduledoc "The macro-generated Resolver on the suite's own base."

  use Ash.Resource,
    domain: AshMdm.Fixtures,
    data_layer: AshPostgres.DataLayer

  use AshMdm.Resources, {:resolver, repo: AshMdm.Test.Repo, table: "mdm_resolvers"}
end

defmodule AshMdm.Fixtures.TenantResolver do
  @moduledoc "The macro-generated Resolver on a base with attribute multitenancy."

  use Ash.Resource,
    domain: AshMdm.Fixtures,
    data_layer: AshPostgres.DataLayer

  use AshMdm.Resources,
      {:resolver, repo: AshMdm.Test.Repo, table: "mdm_tenant_resolvers", tenant?: true}

  multitenancy do
    strategy :attribute
    attribute :organization_id
  end

  attributes do
    attribute :organization_id, :uuid do
      allow_nil? false
      public? true
    end
  end
end
