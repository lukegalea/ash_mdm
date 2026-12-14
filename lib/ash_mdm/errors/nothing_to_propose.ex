# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Errors.NothingToPropose do
  @moduledoc """
  There is no better set of match rules to propose, and `reason` says why: one
  of `t:AshMdm.Learning.refusal/0`, or for a scheduled proposal

    * `:already_open`: a proposal for these rules is waiting for a person;
    * `:nothing_new`: too few verdicts since the last one.

  An answer, not a fault: a host's schedule expects it on most nights
  (`nothing_to_propose?/1`).
  """

  use Splode.Error, fields: [:reason], class: :invalid

  @quiet [:no_verdicts, :no_change, :no_improvement, :declined, :already_open, :nothing_new]

  def message(%{reason: :no_verdicts}),
    do: "no judged pair can be replayed under the active rules"

  def message(%{reason: :no_change}), do: "the verdicts would not change any rule"
  def message(%{reason: :declined}), do: "the same change was already declined"
  def message(%{reason: :already_open}), do: "a proposal for these rules is already waiting"
  def message(%{reason: :nothing_new}), do: "too few verdicts since the last proposal"

  def message(%{reason: :no_improvement}),
    do: "no change does better than the active rules on pairs it did not learn from"

  def message(%{reason: reason}), do: "could not replay the verdicts: #{inspect(reason)}"

  @doc "Whether an error from `:propose` only means there is nothing to file tonight."
  @spec nothing_to_propose?(term()) :: boolean()
  def nothing_to_propose?(%Ash.Error.Invalid{errors: errors}),
    do: errors != [] and Enum.all?(errors, &match?(%__MODULE__{reason: r} when r in @quiet, &1))

  def nothing_to_propose?(_error), do: false
end
