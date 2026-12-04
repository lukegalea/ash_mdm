# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.MatchGoldenCorpus do
  @moduledoc """
  The rule sets of the suite's existing fixtures, each scored over a fixed set
  of pairs. `test/support/match_golden.json` holds what the weighted mean
  scored for every one of them before rule sets could choose how evidence
  combines; `AshMdm.MatchGoldenTest` holds the scorer to it.

  Regenerate the JSON only for a change that is meant to move existing scores:

      MIX_ENV=test mix run -e 'AshMdm.MatchGoldenCorpus.write!()'
  """

  @path Path.expand("match_golden.json", __DIR__)

  def path, do: @path

  def rule_sets do
    [
      {"match_test/default",
       [
         %{"name" => "email_exact", "kind" => "exact", "fields" => ["email"], "weight" => 1.0},
         %{
           "name" => "name_fuzzy",
           "kind" => "fuzzy",
           "field" => "name",
           "algorithm" => "levenshtein",
           "weight" => 0.5
         }
       ]},
      {"match_test/weighted",
       [
         %{"name" => "a", "kind" => "exact", "fields" => ["email"], "weight" => 3.0},
         %{"name" => "b", "kind" => "exact", "fields" => ["name"], "weight" => 1.0}
       ]},
      {"match_test/composite",
       [%{"name" => "both", "kind" => "exact", "fields" => ["a", "b"], "weight" => 1.0}]},
      {"match_test/levenshtein",
       [%{"name" => "n", "kind" => "fuzzy", "field" => "name", "weight" => 1.0}]},
      {"match_test/standardized",
       [
         %{
           "name" => "name_fuzzy",
           "kind" => "fuzzy",
           "field" => "name",
           "standardize" => ["unaccent", "legal_suffix"]
         },
         %{
           "name" => "lei_exact",
           "kind" => "exact",
           "fields" => ["lei"],
           "standardize" => ["lei"]
         },
         %{"name" => "mystery", "kind" => "telepathy", "field" => "name"}
       ]},
      {"match_test/overlap",
       [
         %{
           "name" => "o",
           "kind" => "overlap",
           "field" => "meetings",
           "measure" => "count",
           "threshold" => 2,
           "weight" => 1.0
         },
         %{
           "name" => "j",
           "kind" => "overlap",
           "field" => "meetings",
           "measure" => "jaccard",
           "threshold" => 0.5
         },
         %{"name" => "email_exact", "kind" => "exact", "fields" => ["email"], "weight" => 1.0}
       ]},
      {"explain_match_test/default",
       [
         %{"name" => "email_exact", "kind" => "exact", "fields" => ["email"], "weight" => 1.0},
         %{
           "name" => "name_fuzzy",
           "kind" => "fuzzy",
           "field" => "name",
           "algorithm" => "jaro",
           "weight" => 0.5,
           "standardize" => ["legal_suffix"]
         }
       ]},
      {"tuning_test/mixed",
       [
         %{"name" => "email", "kind" => "exact", "fields" => ["email"], "weight" => 1.0},
         %{"name" => "name", "kind" => "fuzzy", "field" => "name", "weight" => 1.0},
         %{"name" => "kept", "kind" => "exact", "fields" => ["x"], "weight" => 2.0},
         %{"name" => "worthless", "kind" => "exact", "fields" => ["a"], "weight" => 5.0},
         %{"name" => "strong", "kind" => "exact", "fields" => ["b"], "weight" => 0.5}
       ]},
      {"standardize_test/rules",
       [
         %{"name" => "n", "kind" => "fuzzy", "field" => "name"},
         %{"name" => "l", "kind" => "exact", "fields" => ["lei"], "standardize" => ["lei"]},
         %{"name" => "e", "kind" => "exact", "fields" => ["email"]}
       ]},
      {"match_rule_activation_test/rules",
       [
         %{"name" => "e", "kind" => "exact", "fields" => ["email"], "weight" => 1.0},
         %{"name" => "f", "kind" => "fuzzy", "field" => "name", "algorithm" => "jaro"}
       ]}
    ]
  end

  def pairs do
    [
      {"identical", %{"email" => "a@x.io", "name" => "Ann", "a" => "x", "b" => "z"},
       %{"email" => "a@x.io", "name" => "Ann", "a" => "x", "b" => "z"}},
      {"different", %{"email" => "a@x.io", "name" => "Ann", "a" => "x", "b" => "1"},
       %{"email" => "b@y.io", "name" => "Bob", "a" => "y", "b" => "2"}},
      {"one side missing", %{"name" => "Ann"}, %{"email" => "a@x.io", "name" => "Ann"}},
      {"blank is missing", %{"email" => "   ", "name" => " ", "a" => "x", "b" => " "},
       %{"email" => "a@x.io", "name" => "Ann", "a" => "x", "b" => "z"}},
      {"graded name", %{"email" => "A@X.IO ", "name" => "Jonathon"},
       %{"email" => "a@x.io", "name" => "Jonathon Smith"}},
      {"far name", %{"name" => "Jonathon", "x" => "1"}, %{"name" => "Xylophone", "x" => "1"}},
      {"standardized names",
       %{"name" => "  Société Acme Ltd. ", "lei" => "5493001kjtiigc8y1r12", "email" => "e@x"},
       %{"name" => "societe acme", "lei" => "5493001KJTIIGC8Y1R12", "email" => "e@y"}},
      {"invalid lei", %{"name" => "ACME Ltd", "lei" => "not-an-lei"},
       %{"name" => "acme", "lei" => "5493001KJTIIGC8Y1R12"}},
      {"jaro close", %{"name" => "Martha", "email" => "m@x.io"},
       %{"name" => "Marhta", "email" => "m@x.io"}},
      {"meetings shared",
       %{"meetings" => ["m1", "m2", "m3"], "email" => "a@b.c", "a" => "k", "b" => "k"},
       %{"meetings" => ["m2", "m3", "m9"], "email" => "a@b.c", "a" => "k", "b" => "j"}},
      {"meetings normalised", %{"meetings" => [" A ", "a", "B", ""]},
       %{"meetings" => ["a", "b"]}},
      {"meetings one shared", %{"meetings" => ["m1", "m2"], "email" => "q@r.s"},
       %{"meetings" => ["m2", "m9"]}},
      {"meetings empty", %{"meetings" => [], "name" => "Zoë"},
       %{"meetings" => ["x"], "name" => "Zoe"}},
      {"nothing", %{}, %{}}
    ]
  end

  @doc "Every (rule set, pair) scored by `AshMdm.Match.score/3`, as JSON-ready maps."
  def scored(score \\ &AshMdm.Match.score/3) do
    for {set, rules} <- rule_sets(), {pair, staged, golden} <- pairs() do
      {score, explanation} = score.(rules, staged, golden)

      %{
        "rule_set" => set,
        "pair" => pair,
        "score" => Decimal.to_string(score, :raw),
        "explanation" => explanation |> Jason.encode!() |> Jason.decode!()
      }
    end
  end

  def write! do
    File.write!(@path, Jason.encode_to_iodata!(scored(), pretty: true))
  end
end
