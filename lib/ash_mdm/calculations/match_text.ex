# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Calculations.MatchText do
  @moduledoc """
  `AshMdm.Match.Describe` as a string calculation, one sentence per line, for
  a screen that shows attributes.

      # On a :match_rule_set
      calculate :rules_text, :string, {AshMdm.Calculations.MatchText, of: :rules}

      # On a :match_candidate
      calculate :why, :string,
        {AshMdm.Calculations.MatchText, of: :pair, rule_set: MyApp.Mdm.MatchRuleSet}

      # On a :match_rule_proposal
      calculate :changes_text, :string,
        {AshMdm.Calculations.MatchText, of: :changes, rule_set: MyApp.Mdm.MatchRuleSet}

      calculate :evidence_text, :string, {AshMdm.Calculations.MatchText, of: :evidence}

  Options:

    * `:of`: `:rules`, `:pair`, `:changes` or `:evidence`.
    * `:rule_set`: the host's `:match_rule_set`, for `:pair` and `:changes`. A pair is
      described by the set its `rule_set_hash` names, and where it names none
      by the active set of its golden resource. Rule sets are read without
      authorization: what they say about a record a person may read is how it
      was matched, and never a value.
    * `:words`: a module with any of `labels/0` and `translate/3`, passed to
      `AshMdm.Match.Describe` as its options of those names.
  """

  use Ash.Resource.Calculation

  require Ash.Query

  alias AshMdm.Match.Describe

  @loads %{
    rules: [:rules, :combine],
    pair: [:explanation, :rule_set_hash, :golden_resource],
    changes: [:base_rule_set_id, :rule_set_id],
    evidence: [:replay]
  }

  @impl true
  def init(opts) do
    cond do
      opts[:of] not in Map.keys(@loads) ->
        {:error, "of: must be :rules, :pair, :changes or :evidence"}

      opts[:of] in [:pair, :changes] and is_nil(opts[:rule_set]) ->
        {:error, "rule_set: is required"}

      true ->
        {:ok, opts}
    end
  end

  @impl true
  def load(_query, opts, _context), do: Map.fetch!(@loads, opts[:of])

  @impl true
  def calculate(records, opts, context) do
    words = words(opts[:words])
    describe(opts[:of], records, opts[:rule_set], context.tenant, words)
  end

  defp describe(:rules, records, _rule_set, _tenant, words),
    do: Enum.map(records, &(&1 |> Describe.rules(words) |> Describe.text()))

  defp describe(:evidence, records, _rule_set, _tenant, words),
    do: Enum.map(records, &(&1 |> Describe.proposal(words) |> Describe.text()))

  defp describe(:changes, records, rule_set, tenant, words) do
    ids = Enum.flat_map(records, &[&1.base_rule_set_id, &1.rule_set_id])

    sets =
      rule_set
      |> Ash.Query.filter(id in ^ids)
      |> Ash.read!(tenant: tenant, authorize?: false)
      |> Map.new(&{&1.id, &1})

    Enum.map(records, fn proposal ->
      with %{} = before <- sets[proposal.base_rule_set_id],
           %{} = now <- sets[proposal.rule_set_id],
           do: before |> Describe.changes(now, words) |> Describe.text()
    end)
  end

  defp describe(:pair, records, rule_set, tenant, words) do
    hashes = records |> Enum.map(& &1.rule_set_hash) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    resources = records |> Enum.map(& &1.golden_resource) |> Enum.uniq()

    sets =
      rule_set
      |> Ash.Query.filter(
        golden_resource in ^resources and (content_hash in ^hashes or status == :active)
      )
      |> Ash.read!(tenant: tenant, authorize?: false)

    by_hash = Map.new(sets, &{{&1.golden_resource, &1.content_hash}, &1.rules})
    active = for %{status: :active} = set <- sets, into: %{}, do: {set.golden_resource, set.rules}

    Enum.map(records, fn pair ->
      rules =
        by_hash[{pair.golden_resource, pair.rule_set_hash}] || active[pair.golden_resource] || []

      rules |> Describe.pair(pair.explanation, words) |> Describe.text()
    end)
  end

  defp words(nil), do: []

  defp words(module) do
    Code.ensure_loaded!(module)

    if(function_exported?(module, :labels, 0), do: [labels: module.labels()], else: []) ++
      if function_exported?(module, :translate, 3), do: [translate: &module.translate/3], else: []
  end
end
