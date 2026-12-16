# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(AshInduction.Proposer) do
  defmodule AshMdm.Induction.Reweigh do
    @moduledoc """
    Proposes other weights, factors and fuzzy minimums for the rules a
    candidate has, the weights `AshMdm.Tuning` earns, and each rule's removal.
    """

    @behaviour AshInduction.Proposer

    alias AshMdm.Tuning

    @scales [0.5, 0.75, 1.5, 2.0]
    @probabilities [0.2, 0.4, 0.55, 0.7, 0.85, 0.95]
    @factors [0.2, 0.4, 0.6, 0.8]
    @minimums [0.8, 0.85, 0.9, 0.95]

    @impl true
    def name, do: :reweigh

    @impl true
    def propose(parents, pairs, %{combine: combine}, rng) do
      candidates =
        Enum.flat_map(parents, fn %{candidate: rules} ->
          tuned = Tuning.propose(rules, pairs, combine: combine).rules

          altered =
            for {rule, index} <- Enum.with_index(rules), other <- alter(rule, combine) do
              List.replace_at(rules, index, other)
            end

          [tuned | altered] ++ Enum.map(rules, &List.delete(rules, &1))
        end)

      {candidates, rng}
    end

    defp alter(%{"kind" => "conflict"} = rule, _combine),
      do: Enum.map(@factors, &Map.put(rule, "factor", &1))

    defp alter(rule, combine) do
      weights =
        if combine == "independent",
          do: @probabilities,
          else: Enum.map(@scales, &Float.round(&1 * (rule["weight"] || 1.0), 4))

      minimums =
        if rule["kind"] == "fuzzy",
          do: Enum.map(@minimums, &Map.put(rule, "min", &1)),
          else: []

      Enum.map(weights, &Map.put(rule, "weight", &1)) ++ minimums
    end
  end

  defmodule AshMdm.Induction.Extend do
    @moduledoc """
    Proposes rules that were not there: evidence where agreement on a field
    goes with a match more often than not knowing would, and a conflict where a
    difference goes with a non-match. Which fields there are comes from the
    pairs' recorded `AshMdm.Match.Comparisons`.

    A field needs 10 pairs on which it agreed, or differed, before anything is
    said about it, as a weight does in `AshMdm.Tuning`.
    """

    @behaviour AshInduction.Proposer

    alias AshMdm.Match.Comparisons

    @least 10
    @minimums [0.85, 0.9, 0.95]
    @factors [0.2, 0.4, 0.6]

    @impl true
    def name, do: :extend

    @impl true
    def propose(parents, pairs, %{combine: combine}, rng) do
      found = found(pairs)

      candidates =
        Enum.flat_map(parents, fn %{candidate: rules} ->
          there = MapSet.new(rules, &compared/1)
          names = MapSet.new(rules, & &1["name"])

          for {rule, probability} <- found,
              compared(rule) not in there,
              rule["name"] not in names,
              sized <- sized(rule, probability, rules, combine),
              do: rules ++ [sized]
        end)

      {candidates, rng}
    end

    defp compared(rule), do: {rule["kind"], rule["fields"] || rule["field"]}

    defp found(pairs) do
      matches = Enum.count(pairs, &(&1.verdict == :match))
      base_rate = matches / length(pairs)

      fields =
        pairs |> Enum.flat_map(&Map.keys(&1[:comparisons] || %{})) |> Enum.uniq() |> Enum.sort()

      for field <- fields,
          rule <- shapes(field),
          verdicts = fired(rule, pairs),
          length(verdicts) >= @least,
          # What the rule speaks for: a conflict for a non-match, the rest for a match.
          speaks_for = if(rule["kind"] == "conflict", do: :non_match, else: :match),
          share = smoothed(Enum.count(verdicts, &(&1 == speaks_for)), length(verdicts)),
          share > if(speaks_for == :match, do: base_rate, else: 1 - base_rate),
          do: {rule, share}
    end

    defp shapes(field) do
      [
        %{"name" => "learned_same_#{field}", "kind" => "exact", "fields" => [field]},
        %{"name" => "learned_shared_#{field}", "kind" => "overlap", "field" => field},
        %{"name" => "learned_different_#{field}", "kind" => "conflict", "field" => field}
      ] ++
        for min <- @minimums do
          %{
            "name" => "learned_similar_#{field}",
            "kind" => "fuzzy",
            "field" => field,
            "algorithm" => "jaro",
            "min" => min
          }
        end
    end

    defp fired(rule, pairs) do
      for pair <- pairs, fired?(Comparisons.judgement(rule, pair[:comparisons])), do: pair.verdict
    end

    defp fired?({:conflict, differs?}), do: differs?
    defp fired?({:detail, value, _detail}), do: Decimal.gt?(value, 0)
    defp fired?(%Decimal{} = value), do: Decimal.equal?(value, 1)
    defp fired?(_missing_or_unknown), do: false

    defp smoothed(count, total), do: (count + 0.5) / (total + 1)

    @doc false
    # The weighted variants of a new rule: `share` is how often what it reads
    # goes with a match. Shared with `AshMdm.Induction.Separate`.
    def sized(%{"kind" => "conflict"} = rule, _share, _rules, _combine),
      do: Enum.map(@factors, &Map.put(rule, "factor", &1))

    def sized(rule, share, _rules, "independent"),
      do: [Map.put(rule, "weight", share |> Float.round(4) |> min(0.9999))]

    # A weight only means something beside the others', so a new rule starts
    # from the average of theirs.
    def sized(rule, _share, rules, _weighted_mean) do
      weights = for r <- rules, r["kind"] != "conflict", do: r["weight"] || 1.0
      average = Enum.sum(weights) / max(length(weights), 1)
      Enum.map([0.5, 1.0, 2.0], &Map.put(rule, "weight", Float.round(&1 * average, 4)))
    end
  end

  defmodule AshMdm.Induction.Guard do
    @moduledoc """
    Proposes guards: an unguarded rule that counts only when another agreed, or
    only when it did not.
    """

    @behaviour AshInduction.Proposer

    alias AshMdm.Match

    @impl true
    def name, do: :guard

    @impl true
    def propose(parents, _pairs, _context, rng) do
      candidates =
        Enum.flat_map(parents, fn %{candidate: rules} ->
          named = for rule <- rules, guard <- Match.guards(), item <- rule[guard] || [], do: item
          named = named |> List.flatten() |> MapSet.new()
          free = Enum.reject(rules, fn rule -> Enum.any?(Match.guards(), &rule[&1]) end)

          for {rule, index} <- Enum.with_index(rules),
              rule in free,
              # Guards are one level deep: a rule another guard reads stays free.
              rule["name"] not in named,
              other <- free,
              other["kind"] != "conflict",
              other["name"] != rule["name"],
              guard <- Match.guards(),
              do: List.replace_at(rules, index, Map.put(rule, guard, [other["name"]]))
        end)

      {candidates, rng}
    end
  end
end
