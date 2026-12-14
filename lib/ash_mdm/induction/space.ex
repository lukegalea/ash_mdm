# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(AshInduction.Space) do
  defmodule AshMdm.Induction.Space do
    @moduledoc """
    The match-rule Space of `AshMdm.Induction`: a candidate is a list of rules.

    `valid?/2` is the check activation runs (`AshMdm.Validations.ValidMatchRules`),
    and `evaluate/3` is the judge in the context, which re-scores and bands the
    pair. Complexity is the distance from the rules in force: a new rule has to
    save more than two reviews before it is worth a person reading it, and an
    altered one more than half of one.
    """

    @behaviour AshInduction.Space

    alias AshMdm.Validations.ValidMatchRules

    @added 2.0
    @altered 0.5

    @impl true
    def root(%{rules: rules}), do: rules

    @impl true
    def canonical_key(rules), do: rules |> Enum.sort_by(& &1["name"]) |> :erlang.term_to_binary()

    @impl true
    def valid?(rules, %{combine: combine}) do
      Enum.any?(rules, &(&1["kind"] != "conflict")) and
        ValidMatchRules.problems(rules, combine) == []
    end

    @impl true
    def evaluate(rules, pair, %{judge: judge}), do: {:ok, judge.(rules, pair)}

    @impl true
    def complexity(rules, %{rules: base}) do
      base = Map.new(base, &{&1["name"], &1})
      names = MapSet.new(rules, & &1["name"])

      changed =
        Enum.sum_by(rules, fn rule ->
          case base[rule["name"]] do
            nil -> @added
            ^rule -> 0.0
            _was -> @altered
          end
        end)

      changed + @altered * Enum.count(base, fn {name, _rule} -> name not in names end)
    end
  end

  defmodule AshMdm.Induction.Cost do
    @moduledoc "The cost of `AshMdm.Induction`: what the judge said the pair's band costs."

    @behaviour AshInduction.Scorer

    @impl true
    def score_case(cost, _pair, _context), do: cost
  end
end
