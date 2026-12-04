# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.MatchGoldenTest do
  @moduledoc """
  Rule sets that never chose how their evidence combines score exactly as
  they did before `combine` existed: the same score, to the last digit and
  exponent, and the same explanation, over every rule set of the suite's
  fixtures and a fixed set of pairs (`AshMdm.MatchGoldenCorpus`).
  """

  use ExUnit.Case, async: true

  alias AshMdm.{Match, MatchGoldenCorpus}

  @golden MatchGoldenCorpus.path() |> File.read!() |> Jason.decode!()

  test "the corpus covers every fixture rule set over every pair" do
    assert length(@golden) ==
             length(MatchGoldenCorpus.rule_sets()) * length(MatchGoldenCorpus.pairs())
  end

  for {label, score} <- [
        {"score/3 with a list of rules", quote(do: &Match.score/3)},
        {"score/4 with no combine", quote(do: &Match.score(&1, &2, &3, []))},
        {"score/4 with combine: nil", quote(do: &Match.score(&1, &2, &3, combine: nil))},
        {"score/4 with the weighted mean named",
         quote(do: &Match.score(&1, &2, &3, combine: "weighted_mean"))},
        {"score/3 with a rule set that keeps the default",
         quote(do: &Match.score(%{rules: &1, combine: "weighted_mean"}, &2, &3))}
      ] do
    test "#{label} reproduces the recorded scores and explanations" do
      assert MatchGoldenCorpus.scored(unquote(score)) == @golden
    end
  end
end
