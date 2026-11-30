# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.OriginRef do
  @moduledoc """
  The keys of an attribute assertion's `origin_ref` that this package reads.

  `origin_ref` is a map the host writes, saying what exactly made a statement.
  It stays a map, and a host may keep other keys in it, but the keys below
  mean the same thing in every host, and `AshMdm.Explain.statement/4` turns
  them into provenance:

  | Key | Holds | In an explanation |
  |---|---|---|
  | `"source_record_id"` | the id of the landed source row the value was mapped from | the statement `had_primary_source` that row |
  | `"source_object_id"` | the id of the source system's own object, when no landed row is kept | the statement `had_primary_source` that object |
  | `"staged_record_id"` | the id of the staged row that was matched to the golden | the statement `was_derived_from` that row |
  | `"projector"` | the name of the projector or job that wrote the statement | the statement `was_attributed_to` that name |
  | `"correlation_id"` | the correlation id of the write, so the host can join its audit events | nothing: the host reads it |
  | `"held"` | `true` on the statement a host materializes from the value a golden already held | a `:not_recorded` gap: where the held value came from was not recorded |
  | `"source"` | the source name, as in the `source` column | nothing |

  An id is a non-empty string. A key with any other value, and every key not
  listed here, is read by nothing and never copied into an explanation.
  """

  @primary_sources %{
    "source_record_id" => {:had_primary_source, :source_record},
    "source_object_id" => {:had_primary_source, :source_object},
    "staged_record_id" => {:was_derived_from, :staged_record}
  }

  @keys Map.keys(@primary_sources) ++ ["projector", "correlation_id", "held", "source"]

  @doc "The keys this package reads."
  @spec keys() :: [String.t()]
  def keys, do: Enum.sort(@keys)

  @doc """
  The records an `origin_ref` names, as `{relation, type, id}`, in key order.
  `type` is the key's type name (`:source_record`, `:source_object`,
  `:staged_record`), which a caller maps to its own address type token.
  """
  @spec antecedents(term()) :: [{atom(), atom(), String.t()}]
  def antecedents(origin_ref) when is_map(origin_ref) do
    @primary_sources
    |> Enum.sort()
    |> Enum.flat_map(fn {key, {relation, type}} ->
      case id(Map.get(origin_ref, key)) do
        nil -> []
        id -> [{relation, type, id}]
      end
    end)
  end

  def antecedents(_origin_ref), do: []

  @doc "The projector or job named by an `origin_ref`, or `nil`."
  @spec projector(term()) :: String.t() | nil
  def projector(%{"projector" => name}), do: id(name)
  def projector(_origin_ref), do: nil

  @doc "Whether an `origin_ref` marks a materialized held value."
  @spec held?(term()) :: boolean()
  def held?(%{"held" => true}), do: true
  def held?(_origin_ref), do: false

  defp id(value) when is_binary(value) do
    if String.trim(value) == "" or not String.valid?(value), do: nil, else: value
  end

  defp id(_value), do: nil
end
