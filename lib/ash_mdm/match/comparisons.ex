# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Match.Comparisons do
  @moduledoc """
  How every field of two records compared, recorded when a pair is scored.

  `AshMdm.Match.score/3`'s explanation holds only what the rules of that day
  compared. A rule nobody had written yet cannot be tried on a pair whose
  records have since changed, unless how its field compared was kept. This is
  that record: one entry per field, the outcome only, **never a value**.

      iex> AshMdm.Match.Comparisons.compare(
      ...>   %{"email" => "a@x.org", "region" => "north", "phones" => ["1", "2"], "site" => nil},
      ...>   %{"email" => "A@x.org ", "region" => "south", "phones" => ["2"], "site" => "x.org"},
      ...>   similar: []
      ...> )
      %{
        "email" => %{"same" => true},
        "region" => %{"same" => false},
        "phones" => %{"shared" => 1, "union" => 2},
        "site" => %{"missing" => true}
      }

  Values are compared as `AshMdm.Match.compared_value/2` gives them with no
  standardizer: trimmed and lowercased. So a rule with a `standardize` list is
  not answerable from here. A field either map names with no value is
  `"missing"`; one neither map names was never compared. A field holding a map, or a list on one side and a
  single value on the other, is left out.

  ## Similarity

  A field that differs also keeps its Jaro `"similarity"`, so a fuzzy rule can
  be tried later. It means nothing for a digest or a code, and a similarity is
  a little more than an outcome, so a host names the fields it wants it for
  with `:similar`, a list of field names or `:all` (the default). Values
  longer than 256 characters get none.

  ## Options

    * `:similar`: see above.
    * `:except`: field names to leave out altogether, such as a partition key
      every compared pair shares, or an attribute no rule may ever read.
      **A field left out here can never be learned from.**
  """

  alias AshMdm.Match

  @longest_similar 256

  @doc "Compares every field of two plain maps. See the module doc."
  @spec compare(map(), map(), keyword()) :: map()
  def compare(a, b, opts \\ []) when is_map(a) and is_map(b) do
    similar = Keyword.get(opts, :similar, :all)
    except = Keyword.get(opts, :except, [])

    for field <- Enum.uniq(Map.keys(a) ++ Map.keys(b)),
        is_binary(field),
        field not in except,
        entry = entry(a[field], b[field], similar == :all or field in similar),
        into: %{},
        do: {field, entry}
  end

  defp entry(a, b, similar?) do
    case {shape(a), shape(b)} do
      {:other, _} -> nil
      {_, :other} -> nil
      {:absent, _} -> %{"missing" => true}
      {_, :absent} -> %{"missing" => true}
      {{:one, a}, {:one, b}} -> one(a, b, similar?)
      {{:many, a}, {:many, b}} -> many(a, b)
      _mixed -> nil
    end
  end

  defp shape(nil), do: :absent

  defp shape(values) when is_list(values) do
    if Enum.any?(values, &(is_map(&1) and not is_struct(&1))) or Enum.any?(values, &is_list/1) do
      :other
    else
      case values |> Enum.map(&Match.compared_value(&1, %{})) |> Enum.reject(&is_nil/1) do
        [] -> :absent
        items -> {:many, MapSet.new(items)}
      end
    end
  end

  defp shape(value) when is_map(value) and not is_struct(value), do: :other
  defp shape(value) when is_tuple(value) or is_function(value), do: :other

  defp shape(value) do
    if String.Chars.impl_for(value) do
      case Match.compared_value(value, %{}) do
        nil -> :absent
        compared -> {:one, compared}
      end
    else
      :other
    end
  end

  defp one(same, same, _similar?), do: %{"same" => true}

  defp one(a, b, true) do
    if String.length(a) <= @longest_similar and String.length(b) <= @longest_similar,
      do: %{"same" => false, "similarity" => a |> String.jaro_distance(b) |> Decimal.from_float()},
      else: %{"same" => false}
  end

  defp one(_a, _b, false), do: %{"same" => false}

  defp many(a, b) do
    shared = a |> MapSet.intersection(b) |> MapSet.size()
    %{"shared" => shared, "union" => MapSet.size(a) + MapSet.size(b) - shared}
  end

  @doc false
  # What `rule` would have found on the pair, as `AshMdm.Match` judges it, or
  # `:unknown` when the record cannot say.
  def judgement(rule, comparisons) when is_map(comparisons) do
    if rule["standardize"] in [nil, []], do: judge(rule, comparisons), else: :unknown
  end

  def judgement(_rule, _none), do: :unknown

  defp judge(%{"kind" => "exact", "fields" => [_ | _] = fields}, comparisons) do
    entries = Enum.map(fields, &comparisons[&1])

    cond do
      Enum.any?(entries, &match?(%{"same" => false}, &1)) -> Decimal.new(0)
      Enum.any?(entries, &(not answers_same?(&1))) -> :unknown
      Enum.any?(entries, &match?(%{"missing" => true}, &1)) -> :missing
      true -> Decimal.new(1)
    end
  end

  defp judge(%{"kind" => "conflict", "field" => field}, comparisons) do
    case comparisons[field] do
      %{"missing" => true} -> :missing
      %{"same" => same?} -> {:conflict, not same?}
      _ -> :unknown
    end
  end

  defp judge(%{"kind" => "fuzzy", "field" => field, "algorithm" => "jaro"} = rule, comparisons) do
    case comparisons[field] do
      %{"missing" => true} -> :missing
      %{"same" => true} -> Match.fuzzy_judgement(rule, Decimal.new(1))
      %{"similarity" => similarity} -> Match.fuzzy_judgement(rule, decimal(similarity))
      _ -> :unknown
    end
  end

  defp judge(%{"kind" => "overlap", "field" => field} = rule, comparisons) do
    case comparisons[field] do
      %{"missing" => true} -> :missing
      %{"shared" => shared, "union" => union} -> Match.overlap_judgement(rule, shared, union)
      _ -> :unknown
    end
  end

  defp judge(_rule, _comparisons), do: :unknown

  defp answers_same?(%{"missing" => true}), do: true
  defp answers_same?(%{"same" => _}), do: true
  defp answers_same?(_), do: false

  # A Decimal in memory, a string once it has been stored as JSON.
  defp decimal(%Decimal{} = value), do: value
  defp decimal(value) when is_binary(value), do: Decimal.new(value)
  defp decimal(value) when is_integer(value), do: Decimal.new(value)
  defp decimal(value) when is_float(value), do: Decimal.from_float(value)
end
