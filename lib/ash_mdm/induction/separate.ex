# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(AshInduction.Bongard) do
  defmodule AshMdm.Induction.Separate do
    @moduledoc """
    Proposes rules that read two comparisons together, found by a separator
    search (`AshInduction.Bongard`) over the pairs' recorded
    `AshMdm.Match.Comparisons`.

    `AshMdm.Induction.Extend` looks at one field at a time. A difference that
    only shows when two fields are read together, such as two people who share
    a street or a postcode but rarely both, is out of its reach. This proposer
    asks the separator search for one or two facts that hold on the matches and
    not on the non-matches, and the other way round.

    ## Facts

    Each field's comparison is one fact about the pair:

      * `"same"`: the values were the same;
      * `"close"`: they differed, with a Jaro similarity of at least 0.9;
      * `"shared"`: two lists shared an item, `"apart"` when they shared none;
      * `"differs"`: anything else that differed.

    A value missing on either side is no fact. The search reads it as unknown,
    never as a difference, as `AshRules` reads a fact declared `missing:
    :unknown`.

    ## What becomes a rule

    | Found on the matches | Proposed |
    |---|---|
    | same `a` | an `exact` rule on `a` |
    | close `a` | a `fuzzy` rule on `a`, `min` 0.9 |
    | shared `a` | an `overlap` rule on `a` |
    | same `a` and same `b` | one `exact` rule over `a` and `b` |
    | any other two, on `a` and `b` | the rule for `a`, counting only when the rule for `b` agreed (`when_agreed`) |
    | one on `a`, and not same `b` | the rule for `a`, unless the rule for `b` agreed (`unless_agreed`) |

    | Found on the non-matches | Proposed |
    |---|---|
    | differs `a` | a `conflict` on `a` |
    | differs `a`, and one on `b` | the conflict, only when the rule for `b` agreed |
    | differs `a`, and not same `b` | the conflict, unless the rule for `b` agreed |

    The rule for `b` is the candidate's own when it has one; otherwise it is
    added beside the guarded rule. An `unless_agreed` guard is proposed only
    over a rule the candidate already has: adding a rule only to say it must
    not agree would change the score for nothing. Whatever the search finds on
    fewer than 10 pairs is not proposed, as a weight in `AshMdm.Tuning` is not.

    These are proposals only. `AshMdm.Induction` judges every candidate by
    rescoring the pairs, so a translation that reads a little differently from
    the fact it came from costs a candidate, never a wrong answer.
    """

    @behaviour AshInduction.Proposer

    alias AshInduction.Bongard
    alias AshMdm.Induction.Extend

    @least 10
    @close "0.9"
    @factors [0.2, 0.4, 0.6]
    # A rule that misses some matches costs little; one that fires on the
    # other side is what makes a wrong merge.
    @search [max_predicates: 2, top_k: 12, fn_weight: 0.25, fp_weight: 1.0, unknown_weight: 0.25]

    @impl true
    def name, do: :separate

    @impl true
    def propose(parents, pairs, %{combine: combine}, rng) do
      facts = facts(pairs)

      found =
        for side <- [:match, :non_match],
            separator <- separators(side, pairs, facts),
            separator.ingroup_in >= @least,
            do: {side, separator}

      candidates =
        Enum.flat_map(parents, fn %{candidate: rules} ->
          for {side, separator} <- found,
              added <- rules_for(side, separator, rules, facts, pairs, combine),
              fresh?(added, rules),
              do: rules ++ added
        end)

      {Enum.uniq(candidates), rng}
    end

    # --- facts ----------------------------------------------------------------------

    @doc false
    # `{pair id, field, fact}` for every field a pair's comparisons decide.
    def facts(pairs) do
      for pair <- pairs,
          {field, entry} <- Enum.sort(pair[:comparisons] || %{}),
          fact = fact(entry),
          do: {pair.id, field, fact}
    end

    defp fact(%{"missing" => true}), do: nil
    defp fact(%{"same" => true}), do: "same"

    defp fact(%{"same" => false, "similarity" => similarity}),
      do: if(Decimal.compare(decimal(similarity), @close) != :lt, do: "close", else: "differs")

    defp fact(%{"same" => false}), do: "differs"
    defp fact(%{"shared" => shared}) when is_integer(shared) and shared > 0, do: "shared"
    defp fact(%{"shared" => _none}), do: "apart"
    defp fact(_unknown), do: nil

    defp decimal(%Decimal{} = value), do: value
    defp decimal(value) when is_binary(value), do: Decimal.new(value)
    defp decimal(value) when is_integer(value), do: Decimal.new(value)
    defp decimal(value) when is_float(value), do: Decimal.from_float(value)

    defp separators(side, pairs, facts) do
      {ingroup, outgroup} =
        pairs
        |> Enum.split_with(&(&1.verdict == side))
        |> then(fn {ingroup, outgroup} ->
          {Enum.map(ingroup, & &1.id), Enum.map(outgroup, & &1.id)}
        end)

      schema =
        facts |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> Map.new(&{&1, %{missing: :unknown}})

      with [_ | _] <- ingroup,
           [_ | _] <- outgroup,
           true <- map_size(schema) > 0,
           {:ok, %{separators: separators}} <-
             Bongard.separate(ingroup, outgroup, facts, schema, @search) do
        separators
      else
        _nothing_to_separate -> []
      end
    end

    # --- rules ----------------------------------------------------------------------

    # Clause order matters to the search, not to a rule. What holds comes
    # first, and on the non-matches the difference comes first of all.
    defp rules_for(side, separator, rules, facts, pairs, combine) do
      predicates =
        Enum.sort_by(separator.predicates, fn {op, field, fact} ->
          {op, not (side == :non_match and fact == "differs"), field}
        end)

      share = share(side, separator)

      case {side, predicates} do
        {:match, [{:has, a, fact}]} ->
          evidence(a, fact) |> List.wrap() |> sized(share, rules, combine)

        {:match, [{:has, a, "same"}, {:has, b, "same"}]} ->
          sized([exact([a, b])], share, rules, combine)

        {:match, [{:has, a, fact_a}, {:has, b, fact_b}]} ->
          when_agreed(evidence(a, fact_a), {b, fact_b}, rules, facts, pairs, share, combine)

        {:match, [{:has, a, fact}, {:neg, b, "same"}]} ->
          unless_agreed(evidence(a, fact), b, rules, share, combine)

        {:non_match, [{:has, a, "differs"}]} ->
          [[conflict(a)]] |> factored()

        {:non_match, [{:has, a, "differs"}, {:has, b, fact}]} when b != a ->
          when_agreed(conflict(a), {b, fact}, rules, facts, pairs, share, combine)

        {:non_match, [{:has, a, "differs"}, {:neg, b, "same"}]} ->
          unless_agreed(conflict(a), b, rules, share, combine)

        _other ->
          []
      end
    end

    defp evidence(field, "same"), do: exact([field])

    defp evidence(field, "close") do
      %{
        "name" => "learned_similar_#{field}",
        "kind" => "fuzzy",
        "field" => field,
        "algorithm" => "jaro",
        "min" => 0.9
      }
    end

    defp evidence(field, "shared"),
      do: %{"name" => "learned_shared_#{field}", "kind" => "overlap", "field" => field}

    defp evidence(_field, _differs_or_apart), do: nil

    defp exact(fields),
      do: %{
        "name" => "learned_same_#{Enum.join(fields, "_and_")}",
        "kind" => "exact",
        "fields" => fields
      }

    defp conflict(field),
      do: %{"name" => "learned_different_#{field}", "kind" => "conflict", "field" => field}

    defp when_agreed(nil, _other, _rules, _facts, _pairs, _share, _combine), do: []

    defp when_agreed(rule, {b, fact}, rules, facts, pairs, share, combine) do
      case existing(b, fact, rules) do
        %{"name" => name} ->
          guarded(rule, "when_agreed", name, share, rules, combine)

        nil ->
          case evidence(b, fact) do
            nil ->
              []

            target ->
              [target] =
                sized([target], fact_share(b, fact, facts, pairs), rules, combine) |> middle()

              for added <- guarded(rule, "when_agreed", target["name"], share, rules, combine),
                  do: [target | added]
          end
      end
    end

    defp unless_agreed(nil, _b, _rules, _share, _combine), do: []

    defp unless_agreed(rule, b, rules, share, combine) do
      case existing(b, "same", rules) do
        %{"name" => name} -> guarded(rule, "unless_agreed", name, share, rules, combine)
        nil -> []
      end
    end

    defp guarded(rule, guard, target, share, rules, combine) do
      named = %{rule | "name" => "#{rule["name"]}_#{guard}_#{target}"} |> Map.put(guard, [target])

      if named["kind"] == "conflict",
        do: factored([[named]]),
        else: sized([named], share, rules, combine)
    end

    # The rule in `rules` that already reads `fact` on `field`, unguarded, as a
    # guard may name it.
    defp existing(field, fact, rules) do
      wanted = evidence(field, fact)

      Enum.find(rules, fn rule ->
        wanted != nil and rule["kind"] == wanted["kind"] and
          Enum.all?(AshMdm.Match.guards(), &(not Map.has_key?(rule, &1))) and
          List.wrap(rule["fields"] || rule["field"]) ==
            List.wrap(wanted["fields"] || wanted["field"]) and
          (rule["kind"] != "fuzzy" or (rule["min"] || 1.0) <= 0.9)
      end)
    end

    # Weighted variants of a candidate's one guarded or new rule.
    defp sized(rules_to_add, share, rules, combine) do
      case rules_to_add do
        [rule] -> Enum.map(Extend.sized(rule, share, rules, combine), &[&1])
        [] -> []
      end
    end

    defp middle(variants), do: Enum.at(variants, div(length(variants), 2))

    defp factored([[rule]]), do: Enum.map(@factors, &[Map.put(rule, "factor", &1)])

    # How often what the separator found goes with the side it was found on.
    defp share(_side, separator),
      do: (separator.ingroup_in + 0.5) / (separator.ingroup_in + separator.outgroup_in + 1)

    defp fact_share(field, fact, facts, pairs) do
      verdicts = Map.new(pairs, &{&1.id, &1.verdict})
      held = for {id, ^field, ^fact} <- facts, do: verdicts[id]
      (Enum.count(held, &(&1 == :match)) + 0.5) / (length(held) + 1)
    end

    # A candidate that only repeats a rule the set has, by name or by what it
    # compares, is not a new candidate.
    defp fresh?(added, rules) do
      names = MapSet.new(rules, & &1["name"])
      compared = MapSet.new(rules, &compared/1)

      Enum.all?(added, fn rule ->
        rule["name"] not in names and
          (Enum.any?(AshMdm.Match.guards(), &Map.has_key?(rule, &1)) or
             compared(rule) not in compared)
      end)
    end

    defp compared(rule),
      do: {rule["kind"], rule["fields"] || rule["field"], Map.take(rule, AshMdm.Match.guards())}
  end
end
