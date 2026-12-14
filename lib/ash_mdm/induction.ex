# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(AshInduction.Search) do
  defmodule AshMdm.Induction do
    @moduledoc """
    Searches for match rules nobody wrote, with the `ash_induction` kernel.

    Compiled only when `ash_induction` is a dependency of the host. It is an
    optional dependency of this package **with its own licence, which is not
    this package's**: read it before adding it.

    A candidate is a list of match rules, the same data a person would write,
    and it is judged by `AshMdm.Match.rescore/3` and the host's band table, so
    a rule that wins the search has already done on recorded pairs what it
    would do live. `AshMdm.Induction.Space` is the space; `Reweigh`, `Extend`
    and `Guard` under it propose the edits.

    `AshMdm.Learning` is the caller: it decides whether what the search found
    holds on pairs the search did not see.
    """

    alias AshInduction.Search
    alias AshMdm.Induction.{Cost, Extend, Guard, Reweigh, Space}

    @defaults [max_generations: 4, max_evaluations: 600, proposer_cap: 80, seed: 0]

    @doc """
    The rules with the lowest cost on `pairs`, counting what they add, starting
    from `rule_set`; its own rules when nothing beats them. Deterministic.

    `judge` is `(rules, pair -> cost)`. `opts` are `AshInduction.Search.run/5`'s.
    """
    @spec search(map(), [map()], ([map()], map() -> number()), keyword()) :: [map()]
    def search(rule_set, pairs, judge, opts \\ [])
    def search(%{rules: rules}, [], _judge, _opts), do: rules

    def search(rule_set, pairs, judge, opts) do
      context = %{rules: rule_set.rules, combine: rule_set.combine, judge: judge}

      opts = @defaults |> Keyword.merge(opts) |> Keyword.put(:context, context)

      case Search.run(Space, [Reweigh, Extend, Guard], Cost, pairs, opts) do
        {:ok, %{candidates: [best | _]}} -> best.candidate
        {:ok, %{candidates: []}} -> rule_set.rules
        {:error, reason} -> raise "match rule search failed: #{inspect(reason)}"
      end
    end
  end
end
