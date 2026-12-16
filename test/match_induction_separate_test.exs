# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.MatchInductionSeparateTest do
  use ExUnit.Case, async: true

  alias AshMdm.Induction.Separate
  alias AshMdm.Validations.ValidMatchRules

  @rules [%{"name" => "email", "kind" => "exact", "fields" => ["email"], "weight" => 0.9}]

  defp pair(id, verdict, comparisons), do: %{id: id, verdict: verdict, comparisons: comparisons}

  defp same, do: %{"same" => true}
  defp differs, do: %{"same" => false, "similarity" => "0.31"}

  defp propose(pairs, rules \\ @rules, combine \\ "independent") do
    {candidates, :rng} = Separate.propose([%{candidate: rules}], pairs, %{combine: combine}, :rng)
    Enum.map(candidates, &(&1 -- rules))
  end

  # Matches share street and postcode; non-matches share one of them, never both.
  defp street_and_zip do
    matches = for n <- 1..30, do: pair("m#{n}", :match, %{"street" => same(), "zip" => same()})

    others =
      for n <- 1..30 do
        if rem(n, 2) == 0,
          do: pair("n#{n}", :non_match, %{"street" => same(), "zip" => differs()}),
          else: pair("n#{n}", :non_match, %{"street" => differs(), "zip" => same()})
      end

    matches ++ others
  end

  test "two fields that tell matches apart only together become one rule over both" do
    added = propose(street_and_zip())

    assert Enum.any?(added, fn
             [%{"kind" => "exact", "fields" => ["street", "zip"], "weight" => w}] -> w > 0.9
             _ -> false
           end)
  end

  test "a difference that goes with two people becomes a conflict" do
    pairs =
      for(n <- 1..20, do: pair("m#{n}", :match, %{"region" => same()})) ++
        for n <- 1..20, do: pair("n#{n}", :non_match, %{"region" => differs()})

    added = propose(pairs)

    assert [%{"name" => "learned_different_region", "kind" => "conflict", "field" => "region"}] in Enum.map(
             added,
             fn rules -> Enum.map(rules, &Map.delete(&1, "factor")) end
           )
  end

  test "a missing value is never read as a difference" do
    pairs =
      for(n <- 1..20, do: pair("m#{n}", :match, %{"region" => same()})) ++
        for n <- 1..20, do: pair("n#{n}", :non_match, %{"region" => %{"missing" => true}})

    refute Enum.any?(List.flatten(propose(pairs)), &(&1["kind"] == "conflict"))
  end

  test "a difference that means two people unless another field agreed is a guarded conflict" do
    # Different regions mean two people, unless their email agreed: then they moved.
    pairs =
      for(n <- 1..20, do: pair("m#{n}", :match, %{"region" => differs(), "email" => same()})) ++
        for(n <- 1..20, do: pair("k#{n}", :match, %{"region" => same(), "email" => differs()})) ++
        for n <- 1..20,
            do: pair("n#{n}", :non_match, %{"region" => differs(), "email" => differs()})

    added = propose(pairs)

    assert Enum.any?(added, fn
             [%{"kind" => "conflict", "field" => "region", "unless_agreed" => ["email"]}] -> true
             _ -> false
           end),
           inspect(added, pretty: true)
  end

  test "an unless guard is only proposed over a rule the set has" do
    pairs =
      for(n <- 1..20, do: pair("m#{n}", :match, %{"region" => differs(), "phone" => same()})) ++
        for n <- 1..20,
            do: pair("n#{n}", :non_match, %{"region" => differs(), "phone" => differs()})

    refute Enum.any?(List.flatten(propose(pairs)), &Map.has_key?(&1, "unless_agreed"))
  end

  test "what fewer than ten pairs say is not proposed" do
    assert propose(Enum.take(street_and_zip(), 9) ++ Enum.take(street_and_zip(), -9)) == []
  end

  test "every candidate is one activation accepts, under either way of combining" do
    for combine <- ["independent", "weighted_mean"],
        rules = if(combine == "independent", do: @rules, else: [%{hd(@rules) | "weight" => 2.0}]),
        added <- propose(street_and_zip(), rules, combine) do
      assert ValidMatchRules.problems(rules ++ added, combine) == [], inspect(added)
    end
  end

  test "is deterministic" do
    assert propose(street_and_zip()) == propose(Enum.reverse(street_and_zip()))
  end
end
