# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.InfoKindTest do
  @moduledoc "Which `AshMdm.Resources` macro built a resource."

  use ExUnit.Case, async: true

  alias AshMdm.Fixtures
  alias AshMdm.Info

  doctest AshMdm.Info

  @macro_kinds [
    mapping: Fixtures.Mapping,
    match_rule_set: Fixtures.MatchRuleSet,
    match_candidate: Fixtures.MatchCandidate,
    match_rule_proposal: Fixtures.MatchRuleProposal,
    attribute_assertion: Fixtures.AttributeAssertion,
    completeness_profile: Fixtures.CompletenessProfile,
    resolver: Fixtures.Resolver,
    attribute_gap: Fixtures.AttributeGap
  ]

  for {kind, module} <- @macro_kinds do
    test "#{kind} round-trips" do
      assert Info.kind(unquote(module)) == unquote(kind)
      assert unquote(module).__ash_mdm_kind__() == unquote(kind)
    end
  end

  test "tuple options do not leak into the kind" do
    assert Info.kind(Fixtures.SensitiveAttributeAssertion) == :attribute_assertion
    assert Info.kind(Fixtures.TenantMatchRuleSet) == :match_rule_set
    assert Info.kind(Fixtures.TenantResolver) == :resolver
  end

  test "every macro kind the package defines is covered here" do
    source = File.read!("lib/ash_mdm/resources.ex")

    defined =
      ~r/defmacro __using__\(\{:(\w+),/
      |> Regex.scan(source, capture: :all_but_first)
      |> List.flatten()
      |> Enum.sort()

    assert defined == @macro_kinds |> Keyword.keys() |> Enum.map(&to_string/1) |> Enum.sort()
  end

  test "a resource not built by a macro answers nil" do
    assert Info.kind(Fixtures.Person) == nil
  end

  test "a module that is not a resource answers nil" do
    assert Info.kind(Enum) == nil
  end

  test "a module that is not compiled answers nil" do
    assert Info.kind(AshMdm.Fixtures.NoSuchModule) == nil
  end

  test "anything that is not a module answers nil" do
    assert Info.kind(nil) == nil
    assert Info.kind("AshMdm.Fixtures.Mapping") == nil
    assert Info.kind(%{}) == nil
  end
end
