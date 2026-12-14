# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Info do
  @moduledoc """
  Introspection for resources built with `AshMdm.Resources`.

  Each `use AshMdm.Resources, {kind, opts}` macro defines `__ash_mdm_kind__/0`
  on the resource it builds. `kind/1` reads it, so a tool does not have to keep
  its own list of which modules came from which macro.
  """

  @doc """
  The kind of the `AshMdm.Resources` macro that built `resource`: one of
  `:mapping`, `:match_rule_set`, `:match_candidate`, `:match_rule_proposal`,
  `:attribute_assertion`, `:completeness_profile`, `:resolver` or `:attribute_gap`.

  Returns only the kind atom, never the macro's options. Returns `nil` for a
  resource not built by one of these macros, a module that is not a resource,
  a module that is not compiled, and anything that is not a module. It never
  raises.

      iex> AshMdm.Info.kind(String)
      nil

      iex> AshMdm.Info.kind(:not_a_compiled_module)
      nil
  """
  @spec kind(term()) :: atom() | nil
  def kind(resource) when is_atom(resource) and not is_nil(resource) do
    if Code.ensure_loaded?(resource) and function_exported?(resource, :__ash_mdm_kind__, 0) do
      resource.__ash_mdm_kind__()
    end
  end

  def kind(_other), do: nil
end
