# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.MatchRescoreTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias AshMdm.Match
  alias AshMdm.Match.Comparisons
  alias AshMdm.Validations.ValidMatchRules

  doctest AshMdm.Match.Comparisons

  @fields ~w(email name region code)

  defp record do
    gen all(
          scalars <-
            fixed_map(
              Map.new(@fields, fn field ->
                {field, one_of([constant(nil), member_of(~w(alpha alpine beta Bet gamma))])}
              end)
            ),
          phones <- one_of([constant(nil), list_of(member_of(~w(1 2 3 4)), max_length: 3)])
        ) do
      Map.put(scalars, "phones", phones)
    end
  end

  defp weight, do: map(integer(1..100), &(&1 / 100))

  defp evidence(name) do
    gen all(
          kind <- member_of(~w(exact fuzzy overlap)),
          fields <- uniq_list_of(member_of(@fields), min_length: 1, max_length: 2),
          min <- one_of([constant(nil), map(integer(50..100), &(&1 / 100))]),
          threshold <- integer(1..2),
          weight <- weight()
        ) do
      base = %{"name" => name, "kind" => kind, "weight" => weight}

      case kind do
        "exact" ->
          Map.put(base, "fields", fields)

        "fuzzy" ->
          base = Map.merge(base, %{"field" => hd(fields), "algorithm" => "jaro"})
          if min, do: Map.put(base, "min", min), else: base

        "overlap" ->
          Map.merge(base, %{"field" => "phones", "measure" => "count", "threshold" => threshold})
      end
    end
  end

  defp guarded(rule) do
    gen all(
          guard <- member_of([nil, "unless_agreed", "when_agreed"]),
          items <- member_of([["e1"], ["e2"], ["e1", "e2"], [["e1", "e2"]]])
        ) do
      if guard, do: Map.put(rule, guard, items), else: rule
    end
  end

  # e1 and e2 are never guarded, so every guard is valid.
  defp rule_set do
    gen all(
          e1 <- evidence("e1"),
          e2 <- evidence("e2"),
          e3 <- bind(evidence("e3"), &guarded/1),
          factor <- weight(),
          field <- member_of(@fields),
          c1 <-
            guarded(%{"name" => "c1", "kind" => "conflict", "field" => field, "factor" => factor}),
          combine <- member_of(~w(weighted_mean independent))
        ) do
      %{rules: [e1, e2, e3, c1], combine: combine}
    end
  end

  defp stored(map), do: map |> Jason.encode!() |> Jason.decode!()

  property "the rules that scored a pair rescore it to exactly its score" do
    check all(set <- rule_set(), a <- record(), b <- record(), max_runs: 400) do
      assert ValidMatchRules.problems(set.rules, set.combine) == []
      {score, explanation} = Match.score(set, a, b)

      assert {:ok, {again, ^explanation}} = Match.rescore(set, explanation)
      assert Decimal.equal?(score, again)

      assert {:ok, {from_json, _}} = Match.rescore(set, stored(explanation))
      assert Decimal.equal?(score, from_json)
    end
  end

  property "other rules rescore a pair to exactly what they would have scored it" do
    check all(
            scorer <- rule_set(),
            other <- rule_set(),
            a <- record(),
            b <- record(),
            max_runs: 400
          ) do
      judged = Match.judge(scorer, a, b)
      {score, explanation} = Match.score(other, a, b)

      assert {:ok, {again, ^explanation}} =
               Match.rescore(other, judged.explanation,
                 scored_by: scorer.rules,
                 comparisons: judged.comparisons
               )

      assert Decimal.equal?(score, again)

      assert {:ok, {from_json, _}} =
               Match.rescore(other, stored(judged.explanation),
                 scored_by: scorer.rules,
                 comparisons: stored(judged.comparisons)
               )

      assert Decimal.equal?(score, from_json)
    end
  end

  describe "a pair is never replayed with a guess" do
    @email %{"name" => "email", "kind" => "exact", "fields" => ["email"], "weight" => 0.9}

    test "a rule the pair was never compared on is named" do
      {_, explanation} = Match.score([@email], %{"email" => "a"}, %{"email" => "a"})

      code = %{"name" => "code", "kind" => "exact", "fields" => ["code"], "weight" => 0.5}
      assert {:error, {:not_replayable, ["code"]}} = Match.rescore([@email, code], explanation)
    end

    test "a rule that kept its name but compares another field is not reused" do
      {_, explanation} = Match.score([@email], %{"email" => "a"}, %{"email" => "a"})
      moved = %{@email | "fields" => ["code"]}

      assert {:error, {:not_replayable, ["email"]}} =
               Match.rescore([moved], explanation, scored_by: [@email])
    end

    test "a standardized rule is not answered from the unstandardized comparisons" do
      rule = Map.put(@email, "standardize", ["unaccent"])
      pair = %{"email" => "a"}

      assert {:error, {:not_replayable, ["email"]}} =
               Match.rescore([rule], %{}, comparisons: Comparisons.compare(pair, pair))
    end

    test "a conflict switched off before `differs` was kept cannot be switched on" do
      conflict = %{"name" => "region", "kind" => "conflict", "field" => "region", "factor" => 0.5}
      guarded = Map.put(conflict, "unless_agreed", ["email"])

      pair = [%{"email" => "a", "region" => "n"}, %{"email" => "a", "region" => "s"}]
      {_, explanation} = apply(Match, :score, [[@email, guarded] | pair])
      assert explanation["region"]["differs"] == true

      before = Map.update!(explanation, "region", &Map.delete(&1, "differs"))

      assert {:ok, _still_off} = Match.rescore([@email, guarded], before)

      assert {:error, {:not_replayable, ["region"]}} =
               Match.rescore([@email, conflict], before)

      assert {:ok, {score, _}} = Match.rescore([@email, conflict], explanation)
      assert Decimal.equal?(score, "0.5")
    end
  end

  describe "comparisons" do
    test "hold no value, and leave out what the host excludes" do
      a = %{"secret" => "hunter2", "region" => "x", "name" => "Marta Okafor", "tags" => ["q"]}
      b = %{"secret" => "hunter3", "region" => "x", "name" => "Marta Okafur", "tags" => ["q"]}

      comparisons = Comparisons.compare(a, b, except: ["region"], similar: ["name"])

      assert Map.keys(comparisons) == ~w(name secret tags)
      assert comparisons["secret"] == %{"same" => false}
      assert %{"same" => false, "similarity" => %Decimal{}} = comparisons["name"]
      refute inspect(comparisons) =~ ~r/hunter|Marta|"q"/
    end

    test "a nested map and a mixed shape are left out" do
      assert Comparisons.compare(
               %{"address" => %{"city" => "x"}, "n" => ["1"]},
               %{"address" => %{"city" => "x"}, "n" => "1"}
             ) == %{}
    end
  end
end
