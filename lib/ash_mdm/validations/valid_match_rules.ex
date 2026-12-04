# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Validations.ValidMatchRules do
  @moduledoc """
  Activation gate for a MatchRuleSet's rules and its `combine`. Scoring is a
  fold over data, so a typo doesn't crash: an unknown kind scores 0 forever,
  a bad weight quietly becomes 1.0, and a guard naming a rule that does not
  exist never agrees. All of them are refused here, as unknown survivorship
  strategies are.
  """

  use Ash.Resource.Validation

  alias AshMdm.{Match, Standardize}

  @kinds ~w(exact fuzzy overlap conflict)
  @measures ~w(count jaccard)
  @algorithms [nil, "levenshtein", "jaro"]

  @impl true
  def validate(changeset, _opts, _context) do
    rules = Ash.Changeset.get_attribute(changeset, :rules) || []

    combine =
      if Ash.Resource.Info.attribute(changeset.resource, :combine),
        do: Ash.Changeset.get_attribute(changeset, :combine)

    case problems(rules, combine) do
      [] -> :ok
      found -> {:error, field: :rules, message: "invalid match rules: #{Enum.join(found, "; ")}"}
    end
  end

  @doc """
  What is wrong with `rules` scored under `combine` (`nil` is the default
  weighted mean), as sentences; `[]` when nothing is. The same check
  `:activate` runs, for a host that wants to show it on a draft.
  """
  @spec problems([term()], String.t() | nil) :: [String.t()]
  def problems(rules, combine \\ nil) when is_list(rules) do
    named = rules |> Enum.filter(&is_map/1) |> Map.new(&{&1["name"], &1})

    combine_problem(combine) ++
      Enum.flat_map(rules, &rule_problems(&1, combine, named)) ++ duplicate_names(rules)
  end

  defp combine_problem(nil), do: []

  defp combine_problem(combine) do
    if combine in Match.combines(),
      do: [],
      else: ["unknown combine #{inspect(combine)}, expected one of #{inspect(Match.combines())}"]
  end

  defp rule_problems(rule, combine, named) when is_map(rule) do
    name = rule["name"]

    [
      if(not (is_binary(name) and name != ""), do: "a rule has no name"),
      if(rule["kind"] not in @kinds, do: "unknown kind #{inspect(rule["kind"])}"),
      kind_problem(rule),
      weight_problem(rule, combine),
      standardize_problem(rule["standardize"]),
      locale_problem(rule)
    ]
    |> Enum.concat(guard_problems(rule, named))
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&"#{inspect(name)}: #{&1}")
  end

  defp rule_problems(rule, _combine, _named), do: ["not a rule: #{inspect(rule)}"]

  defp kind_problem(%{"kind" => "exact"} = rule) do
    case rule["fields"] do
      [_ | _] = fields -> if(not Enum.all?(fields, &present?/1), do: "a blank field")
      _ -> "exact needs fields"
    end
    |> or_misplaced(rule, ~w(min factor))
  end

  defp kind_problem(%{"kind" => "fuzzy"} = rule) do
    cond do
      not present?(rule["field"]) ->
        "fuzzy needs a field"

      rule["algorithm"] not in @algorithms ->
        "unknown algorithm #{inspect(rule["algorithm"])}"

      bad_min?(Map.fetch(rule, "min")) ->
        "min must be above 0 and at most 1, got #{inspect(rule["min"])}"

      true ->
        nil
    end
    |> or_misplaced(rule, ~w(factor))
  end

  defp kind_problem(%{"kind" => "overlap"} = rule) do
    measure = rule["measure"]

    cond do
      not present?(rule["field"]) -> "overlap needs a field"
      measure not in [nil | @measures] -> "overlap measure must be count or jaccard"
      bad_threshold?(measure || "count", rule["threshold"]) -> bad_threshold_message(rule)
      true -> nil
    end
    |> or_misplaced(rule, ~w(min factor))
  end

  defp kind_problem(%{"kind" => "conflict"} = rule) do
    cond do
      not present?(rule["field"]) ->
        "conflict needs a field"

      Map.has_key?(rule, "weight") ->
        "a conflict rule has a factor, not a weight"

      bad_factor?(rule["factor"]) ->
        "factor must be above 0 and at most 1, got #{inspect(rule["factor"])}"

      true ->
        nil
    end
    |> or_misplaced(rule, ~w(min))
  end

  defp kind_problem(_rule), do: nil

  # An option another kind owns would be ignored without a word.
  defp or_misplaced(nil, rule, keys) do
    case Enum.filter(keys, &Map.has_key?(rule, &1)) do
      [] -> nil
      found -> "#{Enum.join(found, " and ")} does not apply to #{rule["kind"]}"
    end
  end

  defp or_misplaced(problem, _rule, _keys), do: problem

  defp bad_threshold?("count", nil), do: false
  defp bad_threshold?("count", t), do: not (is_integer(t) and t >= 1)
  defp bad_threshold?("jaccard", t), do: not (is_number(t) and t > 0 and t <= 1)

  defp bad_threshold_message(%{"measure" => "jaccard"} = rule),
    do: "jaccard threshold must be above 0 and at most 1, got #{inspect(rule["threshold"])}"

  defp bad_threshold_message(rule),
    do: "count threshold must be a whole number of 1 or more, got #{inspect(rule["threshold"])}"

  defp bad_min?(:error), do: false
  defp bad_min?({:ok, min}), do: not (is_number(min) and min > 0 and min <= 1)

  defp bad_factor?(f), do: not (is_number(f) and f > 0 and f <= 1)

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp weight_problem(%{"kind" => "conflict"}, _combine), do: nil

  # Under `independent` a weight is a probability, and a rule without one
  # would score as certain.
  defp weight_problem(rule, "independent") do
    case Map.fetch(rule, "weight") do
      {:ok, w} when is_number(w) and w > 0 and w <= 1 -> nil
      {:ok, w} -> "under independent, weight must be above 0 and at most 1, got #{inspect(w)}"
      :error -> "under independent, every evidence rule needs a weight"
    end
  end

  defp weight_problem(rule, _weighted_mean) do
    case Map.fetch(rule, "weight") do
      {:ok, w} when not (is_number(w) and w > 0) -> "bad weight #{inspect(w)}"
      _ -> nil
    end
  end

  defp standardize_problem(nil), do: nil

  defp standardize_problem(names) when is_list(names) do
    cond do
      (unknown = names -- Standardize.standardizers()) != [] ->
        "unknown standardizers #{inspect(unknown)}"

      # A standardizer after `tokens` would read a sorted word list as text.
      "tokens" in names and List.last(names) != "tokens" ->
        "tokens must be the last standardizer"

      true ->
        nil
    end
  end

  defp standardize_problem(other), do: "standardize must be a list, got #{inspect(other)}"

  # Scoring falls back to plain words for a locale it has no list for; a rule
  # set that names one was written expecting stop words and stems, so it is
  # refused rather than quietly matching on less.
  defp locale_problem(%{"locale" => locale} = rule) do
    cond do
      not (is_list(rule["standardize"]) and "tokens" in rule["standardize"]) ->
        "locale applies only with the tokens standardizer"

      locale not in Standardize.locales() ->
        "unknown locale #{inspect(locale)}, expected one of #{inspect(Standardize.locales())}; " <>
          "leave it out to compare plain words"

      true ->
        nil
    end
  end

  defp locale_problem(_rule), do: nil

  # A guard names unguarded evidence rules, other than its own: one level,
  # so whether a rule counts never depends on the order rules are scored in.
  defp guard_problems(rule, named) do
    for guard <- Match.guards(), Map.has_key?(rule, guard) do
      case rule[guard] do
        [_ | _] = items ->
          Enum.flat_map(items, &item_problems(&1, guard, rule, named))

        other ->
          ["#{guard} must be a non-empty list of rule names or groups, got #{inspect(other)}"]
      end
    end
    |> List.flatten()
  end

  defp item_problems(name, guard, rule, named) when is_binary(name),
    do: name_problems(name, guard, rule, named)

  defp item_problems([_ | _] = group, guard, rule, named) do
    if Enum.all?(group, &is_binary/1),
      do: Enum.flat_map(group, &name_problems(&1, guard, rule, named)),
      else: ["#{guard} group #{inspect(group)} must list rule names"]
  end

  defp item_problems(other, guard, _rule, _named),
    do: ["#{guard} item #{inspect(other)} is neither a rule name nor a group"]

  defp name_problems(name, guard, rule, named) do
    target = Map.get(named, name)

    cond do
      name == rule["name"] ->
        ["#{guard} names the rule itself"]

      is_nil(target) ->
        ["#{guard} names unknown rule #{inspect(name)}"]

      target["kind"] not in Match.evidence_kinds() ->
        ["#{guard} names #{inspect(name)}, a #{target["kind"]} rule, which never agrees"]

      Enum.any?(Match.guards(), &Map.has_key?(target, &1)) ->
        [
          "#{guard} names #{inspect(name)}, which has a guard of its own; guards are one level deep"
        ]

      true ->
        []
    end
  end

  # The explanation is keyed by name, so a second rule would overwrite the
  # first one's contribution.
  defp duplicate_names(rules) do
    rules
    |> Enum.filter(&is_map/1)
    |> Enum.frequencies_by(& &1["name"])
    |> Enum.filter(fn {_name, count} -> count > 1 end)
    |> Enum.map(fn {name, _count} -> "duplicate rule name #{inspect(name)}" end)
  end
end
