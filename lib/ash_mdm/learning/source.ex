# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Learning.Source do
  @moduledoc """
  What a host tells `AshMdm.Learning`: which pairs people judged, and how it
  bands a score. A `:match_rule_proposal` resource names its source.

  Both callbacks are read by the machinery, not by the person proposing: read
  with `authorize?: false` and return ids and outcomes, never a record's
  values, because the proposal stores what comes back and more people may read
  a proposal than may read the records.
  """

  alias AshMdm.Learning.Replay

  @doc """
  Every pair a person has judged for a golden resource, as
  `t:AshMdm.Learning.Replay.pair/0`.

  Give `:scored_by` whenever the candidate's `rule_set_hash` names a set that
  can still be read: without it an entry is taken to be about the rule that has
  its name today. A merge somebody undid is a `:non_match` with
  `measure?: false`.
  """
  @callback verdicts(golden_resource :: String.t(), scope :: String.t(), tenant :: term()) ::
              [Replay.pair()]

  @doc """
  The band table `tenant` uses for a golden resource now. `:id` is recorded on
  the proposal. Evaluate without recording: a replay decides nothing.
  """
  @callback band(golden_resource :: String.t(), tenant :: term()) ::
              {:ok, %{id: String.t() | nil, band: Replay.band()}} | {:error, term()}

  @doc """
  `AshMdm.Learning.propose/3`'s options for a golden resource, such as `:split`
  and `:costs`. Optional.
  """
  @callback options(golden_resource :: String.t()) :: keyword()

  @doc """
  Given the `:induce` search's snapshot as it walks, with the rule set it
  starts from, so the host can keep the walk and review its candidates (which
  pair a person should decide next). See `AshMdm.Learning.propose/3`'s
  `:on_walk`: the last call holds the finished walk, it covers the tune side
  only, and it comes whether or not anything is proposed. Called by the
  machinery outside any transaction; what it returns is ignored. Optional.
  """
  @callback walk(
              golden_resource :: String.t(),
              scope :: String.t(),
              tenant :: term(),
              rule_set :: map(),
              snapshot :: map()
            ) :: term()

  @optional_callbacks options: 1, walk: 5
end
