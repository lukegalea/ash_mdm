# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.MatchDescribeTest do
  use ExUnit.Case, async: true

  alias AshMdm.Match
  alias AshMdm.Match.Describe

  doctest AshMdm.Match.Describe

  @people %{
    combine: "weighted_mean",
    rules: [
      %{"name" => "email_exact", "kind" => "exact", "fields" => ["email"], "weight" => 3.5},
      %{
        "name" => "name_and_domain",
        "kind" => "exact",
        "fields" => ["name", "email_domain"],
        "weight" => 1.0
      },
      %{
        "name" => "name_similar",
        "kind" => "fuzzy",
        "field" => "name",
        "algorithm" => "jaro",
        "weight" => 4.5
      },
      %{"name" => "shared_context", "kind" => "exact", "fields" => ["meeting"], "weight" => 1.0}
    ]
  }

  @independent %{
    combine: "independent",
    rules: [
      %{"name" => "email", "kind" => "exact", "fields" => ["email"], "weight" => 0.85},
      %{"name" => "phones", "kind" => "overlap", "field" => "phones", "weight" => 0.7},
      %{
        "name" => "address",
        "kind" => "exact",
        "fields" => ["address"],
        "weight" => 0.3,
        "unless_agreed" => ["email"]
      },
      %{
        "name" => "region_conflict",
        "kind" => "conflict",
        "field" => "region",
        "factor" => 0.4,
        "unless_agreed" => [["email", "phones"]]
      }
    ]
  }

  defp band(score, _explanation) do
    cond do
      Decimal.compare(score, "0.9") != :lt -> :admit
      Decimal.compare(score, "0.5") != :lt -> :review
      true -> :omit
    end
  end

  test "a weighted set says each rule's share" do
    assert Describe.rules(@people, labels: %{"meeting" => "meeting or conversation"}) == [
             "The same email counts for 35% of the score.",
             "The same name and email domain counts for 10% of the score.",
             "A similar name counts for 45% of the score.",
             "The same meeting or conversation counts for 10% of the score.",
             "Evidence missing on either record counts as no agreement."
           ]
  end

  test "an independent set says each rule's strength, conflicts and guards" do
    assert Describe.rules(@independent) == [
             "The same email is 85% evidence on its own.",
             "A shared phones is 70% evidence on its own.",
             "The same address is 30% evidence on its own. Not when there is also the same email.",
             "A different region cuts the score to 40% of what it was. " <>
               "Not when there is also the same email and a shared phones together.",
             "Pieces of evidence add up, and evidence missing on either record changes nothing."
           ]
  end

  test "consequences say what the weights hide" do
    assert Describe.consequences(@people, &band/2) == [
             "Enough to admit a pair: the same email, name and email domain; " <>
               "the same email, name and meeting.",
             "On its own, none of these is a match: email, name, email domain, meeting.",
             "A pair is never admitted without the same email: it reaches 65% at most.",
             "A pair is never admitted without the same name: it reaches 45% at most."
           ]
  end

  test "consequences of an independent set, with what a conflict does" do
    assert Describe.consequences(@independent, &band/2) == [
             "Enough to admit a pair: the same email and phones.",
             "On its own, each of these sends a pair to a person: email, phones.",
             "On its own, none of these is a match: address.",
             "A pair is never admitted without the same email: it reaches 79% at most.",
             "A pair is never admitted without the same phones: it reaches 85% at most."
           ]

    # The same conflict with no guard would bite.
    rules = Enum.map(@independent.rules, &Map.delete(&1, "unless_agreed"))

    assert "With everything else agreeing, a different region makes the pair not a match." in Describe.consequences(
             %{@independent | rules: rules},
             &band/2
           )
  end

  # The sentences are about real scoring, so every claim is checked against it.
  test "every admitting pattern it names is admitted, and no smaller one is" do
    for set <- [@people, @independent] do
      fields =
        set.rules
        |> Enum.reject(&(&1["kind"] == "conflict"))
        |> Enum.flat_map(&List.wrap(&1["fields"] || &1["field"]))
        |> Enum.uniq()

      ["Enough to admit a pair: " <> named | _] = Describe.consequences(set, &band/2)

      patterns =
        named
        |> String.trim_trailing(".")
        |> String.split("; ")
        |> Enum.map(fn "the same " <> listed ->
          listed |> String.split([", ", " and "]) |> Enum.map(&String.replace(&1, " ", "_"))
        end)

      admitted? = fn pattern ->
        record = Map.new(pattern, &{&1, if(&1 == "phones", do: ["1"], else: "x")})
        {score, explanation} = Match.score(set, record, record)
        band(score, explanation) == :admit
      end

      for pattern <- patterns do
        assert pattern -- fields == []
        assert admitted?.(pattern)
        for field <- pattern, do: refute(admitted?.(List.delete(pattern, field)))
      end
    end
  end

  test "with too many fields to try them all, it claims nothing it does not know" do
    sentences = Describe.consequences(@people, &band/2, max_fields: 2)
    refute Enum.any?(sentences, &(&1 =~ "never admitted" or &1 =~ "No agreement"))
  end

  test "changes say what is new, gone, stronger and weaker" do
    [email, phones, address, conflict] = @independent.rules

    now = %{
      @independent
      | rules: [
          %{email | "weight" => 0.9},
          %{phones | "weight" => 0.4},
          %{conflict | "factor" => 0.2},
          %{
            "name" => "similar_name",
            "kind" => "fuzzy",
            "field" => "name",
            "min" => 0.9,
            "weight" => 0.55
          }
        ]
    }

    assert Describe.changes(@independent, now) == [
             "The same email counts for more: 85% before, 90% now.",
             "A shared phones counts for less: 70% before, 40% now.",
             "A different region counts for more: 40% before, 20% now.",
             "New: A name at least 90% alike is 55% evidence on its own.",
             "Removed: the same address no longer counts."
           ]

    assert address["name"] == "address"
    assert Describe.changes(now, now) == ["Nothing changes."]
  end

  test "a pair says what agreed, what lowered it and what was not counted" do
    a = %{"email" => "a@x", "phones" => nil, "address" => "1 elm", "region" => "n"}
    b = %{"email" => "a@x", "phones" => ["2"], "address" => "1 elm", "region" => "s"}
    {_, explanation} = Match.score(@independent, a, b)
    stored = explanation |> Jason.encode!() |> Jason.decode!()

    assert Describe.pair(@independent, stored) == [
             "Agreed: the same email.",
             "Lowered the score: a different region (to 40%).",
             "Nothing to compare: a shared phones.",
             "Not counted, because of other evidence: the same address."
           ]

    assert Describe.pair(@independent, nil) == ["No rule found anything to compare."]

    assert Describe.pair([], %{"gone" => %{"w" => 1.0, "c" => "1"}}) ==
             ["Agreed: the rule gone."]
  end

  test "a host translates by key, phrases first" do
    french = %{
      same: "le même %{fields}",
      probability: "%{evidence} est une preuve à %{share}.",
      independent_note: "Les preuves s'additionnent."
    }

    translate = fn key, bindings, _english ->
      Enum.reduce(bindings, Map.fetch!(french, key), fn {name, value}, text ->
        String.replace(text, "%{#{name}}", value)
      end)
    end

    set = %{@independent | rules: [hd(@independent.rules)]}

    assert Describe.rules(set, labels: %{"email" => "courriel"}, translate: translate) == [
             "Le même courriel est une preuve à 85%.",
             "Les preuves s'additionnent."
           ]
  end

  test "two rules that look for the same thing are said once" do
    rules = [
      %{"name" => "address", "kind" => "exact", "fields" => ["address"], "weight" => 0.3},
      %{"name" => "name", "kind" => "exact", "fields" => ["name"], "weight" => 0.5},
      %{
        "name" => "address_named",
        "kind" => "exact",
        "fields" => ["address"],
        "weight" => 0.5,
        "when_agreed" => ["name"]
      }
    ]

    set = %{rules: rules, combine: "independent"}

    {_score, both} =
      Match.score(set, %{"address" => "a", "name" => "n"}, %{"address" => "a", "name" => "n"})

    {_score, one} =
      Match.score(set, %{"address" => "a", "name" => "n"}, %{"address" => "a", "name" => "m"})

    assert Describe.pair(set, both) == ["Agreed: the same address, the same name."]

    assert Describe.pair(set, one) == [
             "Agreed: the same address.",
             "Did not agree: the same name."
           ]
  end

  describe "what a proposal rests on" do
    @stats %{"agree" => 6, "disagree" => 1, "review" => 3}
    @replay %{
      "split" => %{"tune" => 25},
      "held_out" => %{
        "evidence" => "sufficient",
        "replayed" => 10,
        "minimum" => 10,
        "before" => @stats,
        "after" => %{"agree" => 9, "disagree" => 0, "review" => 1}
      },
      "changed" => 5,
      "toward_admit" => 2,
      "toward_omit" => 3,
      "flips" => 0
    }

    test "both versions on the pairs it did not learn from, and what it changes" do
      assert Describe.proposal(%{replay: @replay}) == [
               "Learned from pairs people decided: 25.",
               "Tested on decided pairs it did not learn from: 10.",
               "Today's rules decide 6 of those as people did, decide 1 against them and leave 3 to a person.",
               "The proposed rules decide 9 as people did, decide 0 against them and leave 1 to a person.",
               "Decided pairs that move toward a match: 2. Away from one: 3.",
               "It would undo no decision people made."
             ]
    end

    test "too few held-out pairs claim nothing" do
      replay =
        Map.merge(@replay, %{
          "held_out" => %{"evidence" => "insufficient", "replayed" => 4, "minimum" => 10},
          "changed" => 0,
          "flips" => 1
        })

      assert Describe.proposal(%{replay: replay}) == [
               "Learned from pairs people decided: 25.",
               "Too few decided pairs to test it on (4, and 10 are needed), so no improvement is claimed.",
               "No decided pair moves.",
               "Decisions people made that it would undo: 1."
             ]
    end
  end
end
